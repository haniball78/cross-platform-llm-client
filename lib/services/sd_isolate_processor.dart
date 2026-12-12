import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../core/constants.dart';
import '../ffi/sd_ffi_bindings.dart';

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
        },
      );

      _receivePort.listen((message) {
        if (message is SendPort) {
          _sendPort = message;
          _initCompleter.complete();
          return;
        }
        if (message is Map) {
          switch (message['type']) {
            case 'progress':
              _progressController.add(ProgressUpdate(
                message['step'],
                message['steps'],
                (message['time'] as num).toDouble(),
              ));
              break;
            case 'log':
              _logController.add(LogMessage(
                message['level'],
                message['message'],
              ));
              break;
            case 'result':
              _handleResult(message);
              break;
            case 'modelLoaded':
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
  }) {
    return {
      'command': 'generate',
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
    ));

    return _activeCompleter!.future;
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
      await _disposedCompleter.future
          .timeout(const Duration(seconds: 10), onTimeout: () {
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
        mainSendPort.send({'type': 'modelLoaded'});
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
    if (initRgba != null &&
        initWidth > 0 &&
        initHeight > 0 &&
        initRgba.length == initWidth * initHeight * 4) {
      initPtr = calloc<Uint8>(initRgba.length);
      initPtr.asTypedList(initRgba.length).setAll(0, initRgba);
      if (mask != null &&
          maskWidth > 0 &&
          maskHeight > 0 &&
          mask.length == maskWidth * maskHeight) {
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
        print('[Isolate] ERROR: null result or zero size');
        mainSendPort.send({
          'type': 'result',
          'error': 'Image generation failed (null result)',
        });
        return;
      }

      print('[Isolate] Copying $outSize bytes from native buffer...');
      // Copy native bytes into Dart-managed Uint8List
      final rgbBytes = Uint8List.fromList(
        resultPtr.asTypedList(outSize),
      );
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
