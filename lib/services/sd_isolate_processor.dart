import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../core/constants.dart';
import '../ffi/sd_ffi_bindings.dart';
import 'image_generation_preset.dart';

/// CPU threads generation may use: leave cores for UI/input so the
/// phone stays usable while an image generates. At most 4, and at
/// least 2 cores stay free on bigger devices.
int generationThreadCount(int cores) {
  if (cores <= 2) return 1;
  final capped = cores - 2;
  return capped > 4 ? 4 : capped;
}

/// Rate limiter for native progress/log updates reaching the UI:
/// at most one per [interval], unless forced (final step, errors).
class UiUpdateThrottle {
  UiUpdateThrottle({this.interval = const Duration(milliseconds: 250)});

  final Duration interval;
  DateTime? _lastAllowed;

  bool allow(DateTime now, {bool force = false}) {
    if (force || _lastAllowed == null) {
      _lastAllowed = now;
      return true;
    }
    if (now.difference(_lastAllowed!) >= interval) {
      _lastAllowed = now;
      return true;
    }
    return false;
  }
}

class ProgressUpdate {
  final int step;
  final int totalSteps;
  final double time;
  ProgressUpdate(this.step, this.totalSteps, this.time);
}

class LogMessage {
  final int level;
  final String message;
  LogMessage(this.level, this.message);
}

class GenerationResult {
  final Uint8List? rgbBytes;
  final int width;
  final int height;
  final String? error;
  GenerationResult(
      {this.rgbBytes, this.width = 0, this.height = 0, this.error});
}

/// Isolate-based Stable Diffusion processor.
/// Pattern adapted from Local-Diffusion (https://github.com/rmatif/Local-Diffusion)
class SdIsolateProcessor {
  final String modelPath;
  final int nThreads;
  final bool flashAttn;
  final bool vaeTiling;
  final String? taesdPath;
  final String? vaePath;
  final String? clipLPath;
  final Backend backend;
  final QuantizationType quantizationType;
  final bool offloadParamsToCpu;
  final bool enableMmap;
  final bool keepVaeOnCpu;
  final double maxVram;
  final bool freeParamsImmediately;

  /// True = decode-only context (TAESD fast decode, no VAE encoder);
  /// false = full-VAE encode-capable context (img2img/refine works).
  final bool vaeDecodeOnly;

  /// What the native library actually gave us, reported by the
  /// generation isolate after init. A library without the
  /// vae-decode-only export loads decode-only whatever was asked,
  /// and face-fix must stay off for such a context.
  bool encodeCapable = false;
  bool cancelAvailable = false;
  int _activeJobId = 0;

  Isolate? _isolate;
  SendPort? _sendPort;
  final _receivePort = ReceivePort();
  final _initCompleter = Completer<void>();
  final _modelLoadedCompleter = Completer<bool>();
  final _disposedCompleter = Completer<void>();
  bool _disposed = false;

  Future<bool> get modelLoaded => _modelLoadedCompleter.future;

  final _progressController = StreamController<ProgressUpdate>.broadcast();
  final _logController = StreamController<LogMessage>.broadcast();

  Stream<ProgressUpdate> get progressStream => _progressController.stream;
  Stream<LogMessage> get logStream => _logController.stream;

  SdIsolateProcessor({
    required this.modelPath,
    this.nThreads = 0,
    this.flashAttn = false,
    this.vaeTiling = false,
    this.taesdPath,
    this.vaePath,
    this.clipLPath,
    this.backend = Backend.cpu,
    this.quantizationType = QuantizationType.f16,
    this.offloadParamsToCpu = false,
    this.enableMmap = false,
    this.keepVaeOnCpu = false,
    this.maxVram = 0.0,
    this.freeParamsImmediately = false,
    this.vaeDecodeOnly = true,
  }) {
    _spawnIsolate();
  }

  Future<void> _spawnIsolate() async {
    try {
      _isolate = await Isolate.spawn(
        _isolateEntryPoint,
        {
          'port': _receivePort.sendPort,
          'modelPath': modelPath,
          'nThreads': nThreads,
          'flashAttn': flashAttn,
          'vaeTiling': vaeTiling,
          'taesdPath': taesdPath,
          'vaePath': vaePath,
          'clipLPath': clipLPath,
          'backend': backend.index,
          'quantizationType': quantizationType.nativeValue,
          'offloadParamsToCpu': offloadParamsToCpu,
          'enableMmap': enableMmap,
          'keepVaeOnCpu': keepVaeOnCpu,
          'maxVram': maxVram,
          'freeParamsImmediately': freeParamsImmediately,
          'vaeDecodeOnly': vaeDecodeOnly,
        },
      );

      final progressThrottle = UiUpdateThrottle();
      final logThrottle = UiUpdateThrottle();
      _receivePort.listen((message) {
        if (message is SendPort) {
          _sendPort = message;
          _initCompleter.complete();
          return;
        }
        if (message is Map) {
          switch (message['type']) {
            case 'progress':
              // Native progress/log lines must not rebuild the UI
              // per line while generation saturates the device.
              final step = message['step'] as int;
              final steps = message['steps'] as int;
              if (progressThrottle.allow(DateTime.now(),
                  force: step >= steps)) {
                _progressController.add(ProgressUpdate(
                  step,
                  steps,
                  (message['time'] as num).toDouble(),
                ));
              }
              break;
            case 'log':
              final level = message['level'] as int;
              if (logThrottle.allow(DateTime.now(), force: level >= 2)) {
                _logController.add(LogMessage(
                  level,
                  message['message'],
                ));
              }
              break;
            case 'result':
              _handleResult(message);
              break;
            case 'modelLoaded':
              encodeCapable = message['encodeCapable'] == true;
              cancelAvailable = message['cancelAvailable'] == true;
              if (!_modelLoadedCompleter.isCompleted) {
                _modelLoadedCompleter.complete(true);
              }
              break;
            case 'error':
              _handleError(message['message']);
              break;
            case 'disposed':
              if (!_disposedCompleter.isCompleted) _disposedCompleter.complete();
              break;
          }
        }
      });
    } catch (e) {
      print('[SdIsolateProcessor] Isolate.spawn failed: $e');
      if (!_initCompleter.isCompleted) _initCompleter.complete();
      if (!_modelLoadedCompleter.isCompleted) {
        _modelLoadedCompleter.complete(false);
      }
      final completer = _activeCompleter;
      if (completer != null && !completer.isCompleted) {
        completer.complete(GenerationResult(error: 'Isolate.spawn failed: $e'));
      }
    }
  }

  void _handleResult(Map message) {
    final completer = _activeCompleter;
    if (completer == null || completer.isCompleted) {
      print('[MainIsolate] _handleResult: completer already completed or null');
      return;
    }

    final error = message['error'] as String?;
    if (error != null) {
      print('[MainIsolate] _handleResult: completing with error: $error');
      completer.complete(GenerationResult(error: error));
      return;
    }

    final bytes = message['bytes'] as Uint8List?;
    final width = (message['width'] as num?)?.toInt() ?? 0;
    final height = (message['height'] as num?)?.toInt() ?? 0;
    print(
        '[MainIsolate] _handleResult: completing with image ${width}x$height, ${bytes?.length} bytes');
    completer.complete(GenerationResult(
      rgbBytes: bytes,
      width: width,
      height: height,
    ));
  }

  void _handleError(String error) {
    // Always log: a swallowed init error hid the 2026-12-12 breakage
    // (missing sd_ffi_generate_img2img) behind a bare "Backend failed".
    print('[SdIsolateProcessor] ERROR from generation isolate: $error');
    // A backend that fails to initialise never sends its SendPort; complete
    // init anyway so generate()/dispose() can't wait on it forever.
    if (!_initCompleter.isCompleted) _initCompleter.complete();
    if (!_modelLoadedCompleter.isCompleted) {
      _modelLoadedCompleter.complete(false);
    }
    final completer = _activeCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete(GenerationResult(error: error));
    }
  }

  Completer<GenerationResult>? _activeCompleter;

  /// The exact message sent to the generation isolate. Kept as a
  /// named builder so tests can prove the negative prompt, CFG,
  /// sampler, schedule, dimensions, and steps all cross over.
  static Map<String, dynamic> buildGenerateMessage({
    required String prompt,
    String negativePrompt = AppConstants.defaultImageNegativePrompt,
    int width = AppConstants.defaultImageGenWidth,
    int height = AppConstants.defaultImageGenHeight,
    int steps = AppConstants.defaultImageSteps,
    int seed = -1,
    double cfgScale = AppConstants.defaultImageGenCfg,
    SampleMethod sampleMethod = SampleMethod.dpmpp2m,
    Schedule schedule = Schedule.karras,
    bool vaeTiling = false,
    // img2img/inpaint (face-fix refine). All null/0 = plain txt2img,
    // byte-identical to the message before img2img existed.
    Uint8List? initRgba,
    int initWidth = 0,
    int initHeight = 0,
    Uint8List? mask,
    int maskWidth = 0,
    int maskHeight = 0,
    double strength = 0.0,
    int jobId = 0,
  }) {
    return {
      'command': 'generate',
      'jobId': jobId,
      'prompt': prompt,
      'negativePrompt': negativePrompt,
      'width': width,
      'height': height,
      'steps': steps,
      'seed': seed,
      'cfgScale': cfgScale,
      'sampleMethod': sampleMethod.index,
      'schedule': schedule.index,
      'vaeTiling': vaeTiling,
      'initRgba': initRgba,
      'initWidth': initWidth,
      'initHeight': initHeight,
      'mask': mask,
      'maskWidth': maskWidth,
      'maskHeight': maskHeight,
      'strength': strength,
    };
  }

  Future<GenerationResult> generate({
    required String prompt,
    String negativePrompt = AppConstants.defaultImageNegativePrompt,
    int width = AppConstants.defaultImageGenWidth,
    int height = AppConstants.defaultImageGenHeight,
    int steps = AppConstants.defaultImageSteps,
    int seed = -1,
    double cfgScale = AppConstants.defaultImageGenCfg,
    SampleMethod sampleMethod = SampleMethod.dpmpp2m,
    Schedule schedule = Schedule.karras,
    bool vaeTiling = false,
    Uint8List? initRgba,
    int initWidth = 0,
    int initHeight = 0,
    Uint8List? mask,
    int maskWidth = 0,
    int maskHeight = 0,
    double strength = 0.0,
    int jobId = 0,
  }) async {
    if (_disposed) {
      return GenerationResult(error: 'Processor is disposed');
    }
    await _initCompleter.future;

    final modelLoaded = await _modelLoadedCompleter.future;
    if (!modelLoaded) {
      return GenerationResult(error: 'Model failed to load');
    }

    if (_activeCompleter != null && !_activeCompleter!.isCompleted) {
      return GenerationResult(error: 'Generation already in progress');
    }

    _activeCompleter = Completer<GenerationResult>();
    _activeJobId = jobId;

    _sendPort!.send(buildGenerateMessage(
      prompt: prompt,
      negativePrompt: negativePrompt,
      width: width,
      height: height,
      steps: steps,
      seed: seed,
      cfgScale: cfgScale,
      sampleMethod: sampleMethod,
      schedule: schedule,
      vaeTiling: vaeTiling,
      initRgba: initRgba,
      initWidth: initWidth,
      initHeight: initHeight,
      mask: mask,
      maskWidth: maskWidth,
      maskHeight: maskHeight,
      strength: strength,
      jobId: jobId,
    ));

    return _activeCompleter!.future;
  }

  /// Ask native code to stop the active job. The generation isolate
  /// is blocked in the synchronous FFI call, so this goes straight
  /// to the native atomic from the main isolate (same process).
  /// Returns false when the library has no cancel export.
  bool cancelActiveGeneration([int? jobId]) {
    final target = jobId ?? _activeJobId;
    if (target == 0) return false;
    // Remember the target even if generate() has not been called
    // yet (cancel during reload/memory check): the native wrapper
    // preserves a cancel requested for the job beginGeneration
    // later starts, so the job stops instead of running.
    _activeJobId = target;
    // Every backend library, not just this processor's: each .so
    // has its own cancel flag and a reload can move generation to
    // a different library than the one recorded here.
    return SdFfiBindings.requestCancelAllBackends(target) > 0;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;

    // Anyone still waiting on an image would otherwise wait forever.
    final pending = _activeCompleter;
    if (pending != null && !pending.isCompleted) {
      pending.complete(GenerationResult(error: 'Model was unloaded'));
    }

    // Don't block on an isolate that never finished starting up.
    await _initCompleter.future
        .timeout(const Duration(seconds: 2), onTimeout: () {});
    final sendPort = _sendPort;
    if (sendPort != null) {
      sendPort.send({'command': 'dispose'});
      // Wait for the native context to be freed. If the isolate is stuck in
      // a native call it can't answer, so give up eventually and kill it.
      await _disposedCompleter.future.timeout(const Duration(seconds: 10),
          onTimeout: () {
        print('[SdIsolateProcessor] Isolate did not confirm dispose; killing');
      });
    }

    _receivePort.close();
    _progressController.close();
    _logController.close();
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
  }

  // =========================================================================
  // Isolate entry point
  // =========================================================================

  static void _isolateEntryPoint(Map<String, dynamic> args) {
    final mainSendPort = args['port'] as SendPort;
    final backendIndex = args['backend'] as int? ?? 0;
    final backend = Backend.values[backendIndex];

    // Initialize FFI inside the isolate with selected backend
    try {
      SdFfiBindings.initialize(backend);
    } catch (e) {
      mainSendPort.send({
        'type': 'error',
        'message': 'Failed to load ${backend.displayName}: $e',
      });
      return;
    }

    // Setup callbacks that post back to main isolate
    final isolateReceivePort = ReceivePort();
    mainSendPort.send(isolateReceivePort.sendPort);

    SdFfiBindings.setupCallbacks(mainSendPort);

    Pointer<Void>? ctx;

    isolateReceivePort.listen((message) {
      if (message is! Map) return;

      switch (message['command']) {
        case 'generate':
          _runGeneration(mainSendPort, ctx, message);
          break;
        case 'dispose':
          final currentCtx = ctx;
          if (currentCtx != null && currentCtx.address != 0) {
            SdFfiBindings.freeCtx(currentCtx);
            ctx = null;
          }
          SdFfiBindings.clearCallbacks();
          isolateReceivePort.close();
          mainSendPort.send({'type': 'disposed'});
          break;
      }
    });

    // Initialize model
    final modelPath = args['modelPath'] as String;
    final nThreads = args['nThreads'] as int;
    final flashAttn = args['flashAttn'] as bool;
    final vaeTiling = args['vaeTiling'] as bool;
    final taesdPath = args['taesdPath'] as String?;
    final vaePath = args['vaePath'] as String?;
    final clipLPath = args['clipLPath'] as String?;
    final wtype = args['quantizationType'] as int? ?? 1; // default FP16
    final offloadParamsToCpu = args['offloadParamsToCpu'] as bool? ?? false;
    final enableMmap = args['enableMmap'] as bool? ?? false;
    final keepVaeOnCpu = args['keepVaeOnCpu'] as bool? ?? false;
    final maxVram = (args['maxVram'] as num?)?.toDouble() ?? 0.0;
    final freeParamsImmediately =
        args['freeParamsImmediately'] as bool? ?? false;
    final vaeDecodeOnly = args['vaeDecodeOnly'] as bool? ?? true;

    final pathPtr = modelPath.toNativeUtf8();
    final taesdPtr = (taesdPath != null && taesdPath.isNotEmpty)
        ? taesdPath.toNativeUtf8()
        : nullptr;
    final vaePtr = (vaePath != null && vaePath.isNotEmpty)
        ? vaePath.toNativeUtf8()
        : nullptr;
    final clipLPtr = (clipLPath != null && clipLPath.isNotEmpty)
        ? clipLPath.toNativeUtf8()
        : nullptr;
    // Encode-capable only when we asked for it, the library can do
    // it, and no decoder-only TAESD replaces the full VAE.
    final setter = SdFfiBindings.setVaeDecodeOnly;
    if (setter != null) {
      setter(vaeDecodeOnly);
    }
    final encodeCapable = !vaeDecodeOnly &&
        setter != null &&
        (taesdPath == null || taesdPath.isEmpty);
    try {
      final newCtx = SdFfiBindings.initEx(
        pathPtr,
        nThreads,
        flashAttn,
        vaeTiling,
        taesdPtr,
        vaePtr,
        clipLPtr,
        wtype,
        backendIndex,
        offloadParamsToCpu,
        enableMmap,
        keepVaeOnCpu,
        maxVram,
        freeParamsImmediately,
      );
      if (newCtx.address == 0) {
        ctx = null;
        mainSendPort.send({
          'type': 'error',
          'message': 'Failed to initialize model context',
        });
      } else {
        ctx = newCtx;
        mainSendPort.send({
          'type': 'modelLoaded',
          'encodeCapable': encodeCapable,
          'cancelAvailable': SdFfiBindings.hasCancel,
        });
      }
    } catch (e) {
      ctx = null;
      mainSendPort.send({
        'type': 'error',
        'message': 'Failed to initialize ${backend.displayName}: $e',
      });
    } finally {
      calloc.free(pathPtr);
      if (taesdPtr != nullptr) calloc.free(taesdPtr);
      if (vaePtr != nullptr) calloc.free(vaePtr);
      if (clipLPtr != nullptr) calloc.free(clipLPtr);
    }
  }

  static void _runGeneration(
    SendPort mainSendPort,
    Pointer<Void>? ctx,
    Map message,
  ) {
    if (ctx == null || ctx.address == 0) {
      print('[Isolate] ERROR: Model not initialized');
      mainSendPort.send({
        'type': 'error',
        'message': 'Model not initialized',
      });
      return;
    }

    final prompt = message['prompt'] as String;
    final negativePrompt = message['negativePrompt'] as String;
    final width = message['width'] as int;
    final height = message['height'] as int;
    final steps = message['steps'] as int;
    final seed = message['seed'] as int;
    final cfgScale = (message['cfgScale'] as num).toDouble();
    final sampleMethod = message['sampleMethod'] as int;
    final schedule = message['schedule'] as int;
    final vaeTiling = message['vaeTiling'] as bool;
    final jobId = (message['jobId'] as num?)?.toInt() ?? 0;

    print(
        '[Isolate] _runGeneration started: prompt="$prompt", ${width}x$height, steps=$steps, seed=$seed');

    final promptPtr = prompt.toNativeUtf8();
    final negPtr = negativePrompt.toNativeUtf8();
    final outSizePtr = calloc<IntPtr>(1);

    // img2img inputs (face-fix refine). Buffers are copied into
    // native memory, kept alive across the synchronous FFI call
    // (sd.cpp copies them into tensors and retains neither), and
    // freed exactly once in the finally below.
    final initRgba = message['initRgba'] as Uint8List?;
    final initWidth = (message['initWidth'] as num?)?.toInt() ?? 0;
    final initHeight = (message['initHeight'] as num?)?.toInt() ?? 0;
    final mask = message['mask'] as Uint8List?;
    final maskWidth = (message['maskWidth'] as num?)?.toInt() ?? 0;
    final maskHeight = (message['maskHeight'] as num?)?.toInt() ?? 0;
    final strength = (message['strength'] as num?)?.toDouble() ?? 0.0;
    Pointer<Uint8>? initPtr;
    Pointer<Uint8>? maskPtr;
    // An img2img request with malformed buffers must FAIL, never
    // silently degrade to txt2img (which would paste an unrelated
    // crop over the face) or drop the mask.
    final initValid = initRgba == null ||
        (initWidth == width &&
            initHeight == height &&
            initRgba.length == initWidth * initHeight * 4);
    final maskValid = mask == null ||
        (maskWidth == width &&
            maskHeight == height &&
            mask.length == maskWidth * maskHeight);
    if (!initValid || !maskValid) {
      mainSendPort.send({
        'type': 'result',
        'error': 'Invalid img2img buffers: init '
            '${initWidth}x$initHeight/${initRgba?.length} mask '
            '${maskWidth}x$maskHeight/${mask?.length} for ${width}x$height',
      });
      calloc.free(promptPtr);
      calloc.free(negPtr);
      calloc.free(outSizePtr);
      return;
    }
    if (initRgba != null) {
      initPtr = calloc<Uint8>(initRgba.length);
      initPtr.asTypedList(initRgba.length).setAll(0, initRgba);
      if (mask != null) {
        maskPtr = calloc<Uint8>(mask.length);
        maskPtr.asTypedList(mask.length).setAll(0, mask);
      }
    }

    // img2img requested but the loaded native library lacks the
    // symbol: fail THIS refine request only (face-fix falls back to
    // the original image); never substitute a plain txt2img, which
    // would paste an unrelated crop over the face.
    if (initPtr != null && !SdFfiBindings.hasImg2Img) {
      print('[Isolate] img2img unavailable on this backend — '
          'refine skipped, original image kept');
      mainSendPort.send({
        'type': 'result',
        'error': 'img2img unavailable on this backend '
            '(sd_ffi_generate_img2img missing)',
      });
      calloc.free(promptPtr);
      calloc.free(negPtr);
      calloc.free(outSizePtr);
      calloc.free(initPtr);
      if (maskPtr != null) calloc.free(maskPtr);
      return;
    }

    try {
      sdClearLastNativeError();
      SdFfiBindings.beginGeneration?.call(jobId);
      print('[Isolate] Calling FFI generate()...');
      final resultPtr = initPtr != null
          ? SdFfiBindings.generateImg2Img!(
              ctx,
              promptPtr,
              negPtr,
              width,
              height,
              steps,
              seed,
              cfgScale,
              sampleMethod,
              schedule,
              vaeTiling,
              initPtr,
              initWidth,
              initHeight,
              maskPtr ?? nullptr,
              maskPtr != null ? maskWidth : 0,
              maskPtr != null ? maskHeight : 0,
              strength,
              outSizePtr,
            )
          : SdFfiBindings.generate(
              ctx,
              promptPtr,
              negPtr,
              width,
              height,
              steps,
              seed,
              cfgScale,
              sampleMethod,
              schedule,
              vaeTiling,
              outSizePtr,
            );
      print(
          '[Isolate] FFI generate() returned, resultPtr=${resultPtr.address}');

      final outSize = outSizePtr.value;
      print('[Isolate] outSize=$outSize');

      if (resultPtr.address == 0 || outSize == 0) {
        final cancelled = SdFfiBindings.cancelRequested?.call(jobId) ?? false;
        final nativeError = sdLastNativeError;
        print('[Isolate] ERROR: null result or zero size '
            'cancelled=$cancelled nativeError=$nativeError');
        mainSendPort.send({
          'type': 'result',
          'error': cancelled
              ? 'Image generation cancelled'
              : 'Image generation failed (null result)'
                  '${nativeError == null ? '' : ': $nativeError'}',
        });
        return;
      }

      // Native may pad the output width up to a multiple of 64
      // (336x512 requested -> 384x512 returned, 2026-12-13). Accept
      // and crop that instead of throwing a finished generation
      // away; only a size that is not a padded version of the
      // requested image is an error.
      final rawBytes = Uint8List.fromList(resultPtr.asTypedList(outSize));
      final rgbBytes = cropPaddedRgb(rawBytes, width: width, height: height);
      if (rgbBytes == null) {
        print('[Isolate] ERROR: result size $outSize is not a padded '
            '${width}x$height image');
        calloc.free(resultPtr);
        mainSendPort.send({
          'type': 'result',
          'error': 'Image generation failed (bad result size $outSize '
              'for ${width}x$height)',
        });
        return;
      }
      if (rgbBytes.length != outSize) {
        print('[Isolate] Cropped padded native result $outSize -> '
            '${rgbBytes.length} bytes for ${width}x$height');
      }
      print('[Isolate] Copied ${rgbBytes.length} bytes');

      // Free native buffer
      calloc.free(resultPtr);

      print('[Isolate] Sending result to main isolate');
      mainSendPort.send({
        'type': 'result',
        'bytes': rgbBytes,
        'width': width,
        'height': height,
      });
      print('[Isolate] Result sent');
    } catch (e, stack) {
      print('[Isolate] EXCEPTION: $e');
      print('[Isolate] STACK: $stack');
      mainSendPort.send({
        'type': 'result',
        'error': 'Generation exception: $e',
      });
    } finally {
      calloc.free(promptPtr);
      calloc.free(negPtr);
      calloc.free(outSizePtr);
      if (initPtr != null) calloc.free(initPtr);
      if (maskPtr != null) calloc.free(maskPtr);
      print('[Isolate] _runGeneration finished');
    }
  }
}
