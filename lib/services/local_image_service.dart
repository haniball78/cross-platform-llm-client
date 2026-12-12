import 'dart:async';
import 'dart:io' show File, Platform;
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:image/image.dart' as img;
import 'package:sd_flutter_android/sd_flutter_android.dart';
import '../core/constants.dart';
import '../core/ui.dart';
import '../ffi/sd_ffi_bindings.dart';
import 'app_log_service.dart';
import 'face_detector_mlkit.dart';
import 'face_fix.dart';
import 'hive_service.dart';
import 'image_generation_preset.dart';
import 'model_load_gate.dart';
import 'sd_isolate_processor.dart';

class LocalImageService extends GetxService {
  final HiveService _hive = Get.find<HiveService>();

  final isModelLoaded = false.obs;
  final isLoadingModel = false.obs;

  /// Name of the model currently being loaded (empty when idle), so the
  /// Models screen can show progress on the right card.
  final loadingModelName = ''.obs;
  final isGenerating = false.obs;
  final progress = 0.0.obs;
  final loadedModelName = ''.obs;
  final gpuVendor = 'unknown'.obs;
  final isUsingGpu = false.obs;
  final latestLog = ''.obs;
  final currentBackend = Backend.cpu.obs;
  final currentQuantization = QuantizationType.f16.obs;

  SdIsolateProcessor? _processor;

  String? get lastModelPath =>
      _hive.getSetting<String>(AppConstants.keyImageModelPath);
  String? get lastModelName =>
      _hive.getSetting<String>(AppConstants.keyImageModelName);

  /// Face-fix user settings, read fresh each generation so a toggle
  /// flip applies to the very next image. Defaults make existing
  /// users get face fix ON without touching Settings; a model
  /// preset never overwrites these keys.
  FaceFixSettings get faceFixSettings => FaceFixSettings(
        enabled: _hive.getSetting<bool>(AppConstants.keyImageFaceFixEnabled,
                defaultValue: AppConstants.defaultImageFaceFixEnabled) ??
            AppConstants.defaultImageFaceFixEnabled,
        strength: _hive.getSetting<double>(
                AppConstants.keyImageFaceFixStrength,
                defaultValue: AppConstants.defaultImageFaceFixStrength) ??
            AppConstants.defaultImageFaceFixStrength,
        margin: _hive.getSetting<double>(AppConstants.keyImageFaceFixMargin,
                defaultValue: AppConstants.defaultImageFaceFixMargin) ??
            AppConstants.defaultImageFaceFixMargin,
      ).normalized;

  ImageGenerationPreset get _savedGenerationSettings => ImageGenerationPreset(
        width: _hive.getSetting<int>(AppConstants.keyImageGenWidth,
                defaultValue: AppConstants.defaultImageGenWidth) ??
            AppConstants.defaultImageGenWidth,
        height: _hive.getSetting<int>(AppConstants.keyImageGenHeight,
                defaultValue: AppConstants.defaultImageGenHeight) ??
            AppConstants.defaultImageGenHeight,
        steps: _hive.getSetting<int>(AppConstants.keyImageSteps,
                defaultValue: AppConstants.defaultImageSteps) ??
            AppConstants.defaultImageSteps,
        cfgScale: _hive.getSetting<double>(AppConstants.keyImageGenCfg,
                defaultValue: AppConstants.defaultImageGenCfg) ??
            AppConstants.defaultImageGenCfg,
        sampleMethod: parseImageSampleMethod(
            _hive.getSetting<String>(AppConstants.keyImageSampleMethod)),
        schedule: parseImageSchedule(
            _hive.getSetting<String>(AppConstants.keyImageSchedule)),
        negativePrompt: _hive.getSetting<String>(
                AppConstants.keyImageNegativePrompt,
                defaultValue: AppConstants.defaultImageNegativePrompt) ??
            AppConstants.defaultImageNegativePrompt,
      ).normalized;

  /// Settings the next generation will actually use: the loaded
  /// model's preset, replaced by the user's edits only while those
  /// edits belong to this same model. The SDXL size guard is applied
  /// last and cannot be overridden by either.
  ImageGenerationPreset effectiveGenerationSettings() {
    return resolveImageGenerationSettings(
      loadedModelName: loadedModelName.value,
      presetModelName:
          _hive.getSetting<String>(AppConstants.keyImageGenPresetModel),
      saved: _savedGenerationSettings,
    );
  }

  Future<void> _applyPresetForLoadedModel(String modelName) async {
    final preset = imageGenerationPresetForModel(modelName);
    await Future.wait([
      _hive.setSetting(AppConstants.keyImageSteps, preset.steps),
      _hive.setSetting(AppConstants.keyImageGenWidth, preset.width),
      _hive.setSetting(AppConstants.keyImageGenHeight, preset.height),
      _hive.setSetting(AppConstants.keyImageGenSize,
          preset.width == preset.height ? preset.width : 0),
      _hive.setSetting(AppConstants.keyImageGenCfg, preset.cfgScale),
      _hive.setSetting(
          AppConstants.keyImageNegativePrompt, preset.negativePrompt),
      _hive.setSetting(AppConstants.keyImageSampleMethod,
          imageSampleMethodKey(preset.sampleMethod)),
      _hive.setSetting(
          AppConstants.keyImageSchedule, imageScheduleKey(preset.schedule)),
      _hive.setSetting(AppConstants.keyImageGenPresetModel, modelName),
    ]);
    print('[LocalImageService] Applied generation preset for '
        '$modelName: ${preset.sizeLabel}, steps=${preset.steps}, '
        'cfg=${preset.cfgScale}, sampler=${preset.sampleMethod.name}, '
        'schedule=${preset.schedule.name}');
  }

  /// Pick the best GPU backend for a detected vendor.
  /// Returns null if no GPU backend is suitable.
  List<Backend> _backendPreference(String vendor) {
    switch (vendor) {
      case 'adreno':
        // Adreno: OpenCL is best — Vulkan is blacklisted due to GGML shader compiler crashes
        return [Backend.opencl, Backend.cpu];
      case 'mali':
      // Mali: Vulkan is generally more stable and faster than OpenCL
      case 'xclipse':
        return [Backend.vulkan, Backend.cpu];
      case 'powervr':
      case 'imagination':
        // PowerVR / Imagination: try Vulkan
        return [Backend.vulkan, Backend.cpu];
      case 'nvidia':
        // NVIDIA Tegra: Vulkan preferred, OpenCL fallback
        return [Backend.vulkan, Backend.opencl, Backend.cpu];
      case 'intel':
        return [Backend.vulkan, Backend.opencl, Backend.cpu];
      case 'amd':
        return [Backend.vulkan, Backend.opencl, Backend.cpu];
      default:
        return [Backend.vulkan, Backend.opencl, Backend.cpu];
    }
  }

  List<Backend> _availableBackendsFor(String vendor, bool useGpu) {
    if (!useGpu) return [Backend.cpu];
    final available = <Backend>[];
    for (final backend in _backendPreference(vendor)) {
      if (backend == Backend.cpu || backend.isAvailable) {
        available.add(backend);
      }
    }
    if (!available.contains(Backend.cpu)) available.add(Backend.cpu);
    return available;
  }

  Future<bool> _tryLoadWithBackend({
    required Backend backend,
    required String modelPath,
    required String? taesdPath,
    required double maxVramGb,
    required QuantizationType quantization,
    required bool freeParamsImmediately,
  }) async {
    final isGpuBackend = backend != Backend.cpu;
    print(
        '[LocalImageService] Creating SdIsolateProcessor (backend=${backend.displayName}, quant=${quantization.displayName}, freeParamsImmediately=$freeParamsImmediately)...');
    _processor = SdIsolateProcessor(
      modelPath: modelPath,
      nThreads: 0,
      flashAttn: !isGpuBackend,
      vaeTiling: true,
      taesdPath: taesdPath,
      backend: backend,
      quantizationType: quantization,
      offloadParamsToCpu: isGpuBackend,
      enableMmap: true,
      keepVaeOnCpu: isGpuBackend,
      maxVram: maxVramGb,
      freeParamsImmediately: freeParamsImmediately,
    );

    _processor!.logStream.listen((log) {
      latestLog.value = log.message;
    });

    final modelLoaded = await _processor!.modelLoaded
        .timeout(const Duration(seconds: 120), onTimeout: () => false);
    if (!modelLoaded) {
      await _processor?.dispose();
      _processor = null;
    }
    return modelLoaded;
  }

  @override
  void onInit() {
    super.onInit();
    ever<bool>(isLoadingModel, (loading) {
      if (!loading) loadingModelName.value = '';
    });
    // Restore saved backend / quantization preferences
    final savedBackendIndex = _hive.getSetting<int>(
        AppConstants.keyImageGenBackend,
        defaultValue: Backend.cpu.index);
    final savedQuantIndex = _hive.getSetting<int>(
        AppConstants.keyImageGenQuantization,
        defaultValue: QuantizationType.f16.index);
    if (savedBackendIndex != null &&
        savedBackendIndex >= 0 &&
        savedBackendIndex < Backend.values.length) {
      currentBackend.value = Backend.values[savedBackendIndex];
    }
    if (savedQuantIndex != null &&
        savedQuantIndex >= 0 &&
        savedQuantIndex < QuantizationType.values.length) {
      currentQuantization.value = QuantizationType.values[savedQuantIndex];
    }
  }

  Future<String> loadModel(String modelPath,
      {String? modelName, String? taesdPath}) async {
    if (isLoadingModel.value) return 'ERROR: Model is already loading.';
    if (_nativeJobRunning) {
      return 'ERROR: An image is still generating. Wait for it to finish, '
          'then load the model.';
    }

    try {
      if (isModelLoaded.value) {
        await unloadModel();
      }

      loadingModelName.value = modelName ?? modelPath.split('/').last;
      isLoadingModel.value = true;
      progress.value = 0.0;

      print('[LocalImageService] loadModel called with path: $modelPath');
      if (taesdPath != null) {
        print('[LocalImageService] TAESD path: $taesdPath');
      }

      int modelSizeMb = 0;
      int modelFileBytes = 0;
      try {
        final file = File(modelPath);
        final exists = await file.exists();
        print('[LocalImageService] File exists: $exists');
        if (exists) {
          final length = await file.length();
          modelFileBytes = length;
          modelSizeMb = (length / (1024 * 1024)).round();
          print('[LocalImageService] File size: $length bytes');
        }
      } catch (e) {
        print('[LocalImageService] File check error: $e');
      }

      if (Platform.isIOS) {
        final isCoreML = modelPath.toLowerCase().endsWith('.mlmodelc') ||
            modelPath.toLowerCase().endsWith('.mlpackage') ||
            modelPath.toLowerCase().endsWith('.coreml');

        if (isCoreML) {
          print('[LocalImageService] Using Apple CoreML backend...');
          const coreMlChannel = MethodChannel('coreml_stable_diffusion');
          final result = await coreMlChannel
              .invokeMethod('initModel', {'path': modelPath});

          if (result is String && result.contains('loaded successfully')) {
            currentBackend.value = Backend.metal; // Show NPU on iOS UI
            isUsingGpu.value = true;
            isModelLoaded.value = true;
            isLoadingModel.value = false;
            loadedModelName.value = modelName ?? modelPath.split('/').last;
            await _hive.setSetting(AppConstants.keyImageModelPath, modelPath);
            await _hive.setSetting(
                AppConstants.keyImageModelName, loadedModelName.value);
            await _applyPresetForLoadedModel(loadedModelName.value);
            return 'Image model loaded successfully.';
          } else {
            isModelLoaded.value = false;
            isLoadingModel.value = false;
            return 'Failed to load CoreML model.';
          }
        } else {
          print('[LocalImageService] Using standard Metal C++ backend...');
          final modelLoaded =
              await SdFlutterAndroid.initModel(modelPath, useGpu: true);
          if (!modelLoaded) {
            isModelLoaded.value = false;
            isLoadingModel.value = false;
            Get.find<AppLogService>().error(
              'Image model load failed on iOS',
              details: 'path=$modelPath',
            );
            return 'Failed to load model on iOS backend.';
          }

          currentBackend.value = Backend.vulkan; // Standard GPU rendering
          isUsingGpu.value = true;
          isModelLoaded.value = true;
          isLoadingModel.value = false;
          loadedModelName.value = modelName ?? modelPath.split('/').last;
          await _hive.setSetting(AppConstants.keyImageModelPath, modelPath);
          await _hive.setSetting(
              AppConstants.keyImageModelName, loadedModelName.value);
          await _applyPresetForLoadedModel(loadedModelName.value);
          return 'Image model loaded successfully.';
        }
      }

      String vendor = 'unknown';
      bool useGpu = true;
      if (Platform.isAndroid) {
        try {
          vendor = await SdFlutterAndroid.detectGpuVendor();
          gpuVendor.value = vendor;
          print('[LocalImageService] GPU vendor detected: $vendor');
        } catch (e) {
          print('[LocalImageService] GPU detection failed: $e');
        }
      }

      final forceCpu = _hive.getSetting<bool>(AppConstants.keyImageGenForceCpu,
              defaultValue: AppConstants.defaultImageGenForceCpu) ??
          AppConstants.defaultImageGenForceCpu;
      if (forceCpu) {
        useGpu = false;
        print('[LocalImageService] User override - forcing CPU');
      }

      // SDXL guard: SDXL GGUF is heavy enough to close the app on a
      // phone (device-proven 2026-12-12, RealVisXL Lightning). For
      // every user, SDXL loads CPU-only (no Vulkan graph copy of a
      // multi-GB model) and generation is capped at 384px below.
      final isSdxl = AppConstants.isSdxlImageModel(
          '${modelName ?? ''} $modelPath');
      if (isSdxl && useGpu) {
        useGpu = false;
        print('[LocalImageService] SDXL model — forcing CPU backend '
            'and capped generation size for phone stability');
      }

      // Weight type: a GGUF file is already quantized — forcing the
      // saved preference (FP16 by default) converted every tensor at
      // load and expanded a 2.6 GB SDXL model to ~6.8 GB in RAM,
      // LMK-killing this app and most others (2026-12-12). GGUF
      // always loads with its native tensor types; the saved
      // preference still applies to safetensors and is left untouched.
      final quantization =
          effectiveImageQuantization(modelPath, currentQuantization.value);
      if (quantization != currentQuantization.value) {
        print('[LocalImageService] GGUF model — loading with native '
            'tensor types instead of saved '
            '${currentQuantization.value.displayName} to avoid '
            'expanding weights in RAM');
      }

      // Pre-load memory gate (every image model, catalog or imported):
      // refuse before any native allocation if the estimated resident
      // bytes cannot fit in measured available RAM. The text model
      // was already unloaded by the caller, so this measures the real
      // headroom. Swap is never counted as capacity.
      if (Platform.isAndroid && modelFileBytes > 0) {
        var availableBytes = 0;
        try {
          availableBytes =
              await SdFlutterAndroid.getAvailableMemory() * 1024 * 1024;
        } catch (e) {
          print('[LocalImageService] Available memory check failed: $e');
        }
        final gate = evaluateLoadGate(
          estimatedBytes: estimateImageLoadBytes(
            fileBytes: modelFileBytes,
            // FP32 on an FP16 safetensors file doubles the weights;
            // every other combination stays at or below file size.
            expansionFactor:
                quantization == QuantizationType.f32 ? 2.0 : 1.0,
            isSdxl: isSdxl,
          ),
          availableBytes: availableBytes,
        );
        print('[LocalImageService] Load gate: estimated '
            '${gate.estimatedLabel}, available ${gate.availableLabel}, '
            'allowed=${gate.allowed}');
        if (!gate.allowed) {
          isModelLoaded.value = false;
          isLoadingModel.value = false;
          Get.find<AppLogService>().error(
            'Image model load refused by memory gate',
            details: 'model=${modelName ?? modelPath.split('/').last}, '
                'estimated=${gate.estimatedLabel}, '
                'available=${gate.availableLabel}',
          );
          return 'Not enough free memory for this model: it needs about '
              '${gate.estimatedLabel} and only ${gate.availableLabel} '
              'is free. Close other apps and try again, or choose a '
              'smaller model. Nothing was loaded.';
        }
      }

      final gpuGuardMb = _hive.getSetting<int>(
              AppConstants.keyImageGenGpuGuardMb,
              defaultValue: AppConstants.defaultImageGenGpuGuardMb) ??
          AppConstants.defaultImageGenGpuGuardMb;
      if (useGpu && gpuGuardMb > 0 && modelSizeMb >= gpuGuardMb) {
        useGpu = false;
        print(
            '[LocalImageService] Model ${modelSizeMb}MB exceeds GPU safety ${gpuGuardMb}MB; using CPU for mobile stability');
      }

      final requestedBackend = currentBackend.value;
      if (!useGpu && requestedBackend != Backend.cpu) {
        print(
            '[LocalImageService] Ignoring saved GPU backend ${requestedBackend.displayName} for this model/device');
      }
      final candidateBackends = requestedBackend == Backend.cpu || !useGpu
          ? _availableBackendsFor(vendor, useGpu)
          : <Backend>[requestedBackend, Backend.cpu];
      print(
          '[LocalImageService] Backend candidates for $vendor: ${candidateBackends.map((b) => b.displayName).join(' -> ')}');

      int totalRamMb = 4096;
      if (Platform.isAndroid) {
        try {
          totalRamMb = await SdFlutterAndroid.getDeviceMemory();
          print('[LocalImageService] Device RAM: ${totalRamMb}MB');
        } catch (e) {
          print('[LocalImageService] Memory detection failed: $e');
        }
      }
      final maxVramGb = candidateBackends.first == Backend.cpu
          ? 0.0
          : (totalRamMb / 1024 * 0.22).clamp(0.75, 1.75);
      print(
          '[LocalImageService] Max graph VRAM limit: ${maxVramGb.toStringAsFixed(2)}GB');

      for (final backend in candidateBackends) {
        print('[LocalImageService] Trying backend: ${backend.displayName}');
        final modelLoaded = await _tryLoadWithBackend(
          backend: backend,
          modelPath: modelPath,
          taesdPath: taesdPath,
          maxVramGb: backend == Backend.cpu ? 0.0 : maxVramGb,
          quantization: quantization,
          // SDXL/CPU: free each component's params after its stage so
          // peak memory does not linger. Proven SD 1.5 loads keep
          // their current behaviour.
          freeParamsImmediately: isSdxl,
        );
        if (!modelLoaded) {
          print(
              '[LocalImageService] Backend failed: ${backend.displayName}; trying fallback');
          continue;
        }

        currentBackend.value = backend;
        isUsingGpu.value = backend != Backend.cpu;
        isModelLoaded.value = true;
        isLoadingModel.value = false;
        loadedModelName.value = modelName ?? modelPath.split('/').last;
        await _hive.setSetting(AppConstants.keyImageModelPath, modelPath);
        await _hive.setSetting(
            AppConstants.keyImageModelName, loadedModelName.value);
        await _applyPresetForLoadedModel(loadedModelName.value);
        await _hive.setSetting(
            AppConstants.keyImageGenBackend, currentBackend.value.index);
        await _hive.setSetting(AppConstants.keyImageGenQuantization,
            currentQuantization.value.index);
        return isSdxl
            ? 'SDXL image model loaded on CPU at reduced size with '
                'its native quantized weights. Warning: SDXL is very '
                'heavy on a phone — close other apps first, and '
                'expect generation to be slow.'
            : 'Image model loaded successfully.';
      }

      isModelLoaded.value = false;
      isLoadingModel.value = false;
      Get.find<AppLogService>().error(
        'Image model load failed',
        details:
            'All backend candidates failed. model=${modelName ?? modelPath.split('/').last}, vendor=$vendor, sizeMb=$modelSizeMb',
      );
      return 'Could not load this model. Try CyberRealistic, Realistic Vision, or AbsoluteReality - these work reliably on most devices.\n\nTechnical detail: All backend candidates failed.';
    } catch (e) {
      isModelLoaded.value = false;
      isLoadingModel.value = false;
      Get.find<AppLogService>().error('Image model load exception',
          details: 'model=${modelName ?? modelPath.split('/').last}, error=$e');
      return 'Could not load this model. Try CyberRealistic, Realistic Vision, or AbsoluteReality - these work reliably on most devices.\n\nTechnical detail: $e';
    }
  }

  Future<void> unloadModel() async {
    // Tearing down the isolate while sd.cpp is mid-render leaks the native
    // context (GBs) and can crash, so wait until the job has finished.
    if (_nativeJobRunning) {
      showToast(
        'Image still generating',
        'Wait for the current image to finish, then unload the model.',
        tone: ToastTone.warning,
      );
      return;
    }
    print('[LocalImageService] Unloading model...');
    isModelLoaded.value = false;
    loadedModelName.value = '';
    latestLog.value = '';
    if (Platform.isIOS) {
      if (currentBackend.value == Backend.metal) {
        const coreMlChannel = MethodChannel('coreml_stable_diffusion');
        await coreMlChannel.invokeMethod('unloadModel');
      } else {
        await SdFlutterAndroid.unloadModel();
      }
    } else {
      if (_processor != null) {
        await _processor!.dispose();
        _processor = null;
      }
    }
    await _hive.setSetting(AppConstants.keyImageModelPath, '');
    await _hive.setSetting(AppConstants.keyImageModelName, '');
    print('[LocalImageService] Model unloaded.');
  }

  /// Change the inference backend (CPU / Vulkan / etc).
  /// The new backend takes effect on the next [loadModel] call.
  void setBackend(Backend backend) {
    currentBackend.value = backend;
    _hive.setSetting(AppConstants.keyImageGenBackend, backend.index);
  }

  /// Change the model quantization type.
  /// The new quantization takes effect on the next [loadModel] call.
  void setQuantization(QuantizationType type) {
    currentQuantization.value = type;
    _hive.setSetting(AppConstants.keyImageGenQuantization, type.index);
  }

  // stable-diffusion.cpp can't abort a running job, so a cancelled job keeps
  // rendering natively. Track it so its progress is ignored and a new request
  // gets a clear message instead of a generic failure.
  bool _nativeJobRunning = false;
  bool _faceFixRunning = false;
  int _jobId = 0;

  /// Why the last [generateImage] call returned null, when known.
  String? lastFailureReason;

  void cancelGeneration() {
    _jobId++;
    if (isGenerating.value) {
      print('[LocalImageService] Generation cancelled by user');
      isGenerating.value = false;
    }
  }

  Future<Uint8List?> generateImage({
    required String prompt,
    void Function(int step, int totalSteps)? onProgress,
  }) async {
    lastFailureReason = null;
    if (_nativeJobRunning) {
      lastFailureReason = 'The previous image is still finishing in the '
          'background. Try again in a few seconds.';
      return null;
    }
    final jobId = ++_jobId;
    _nativeJobRunning = true;
    try {
      final bytes = await _generateImage(
        prompt: prompt,
        onProgress: (step, total) {
          if (jobId == _jobId) onProgress?.call(step, total);
        },
      );
      return jobId == _jobId ? bytes : null;
    } finally {
      _nativeJobRunning = false;
    }
  }

  Future<Uint8List?> _generateImage({
    required String prompt,
    void Function(int step, int totalSteps)? onProgress,
  }) async {
    if (!isModelLoaded.value) return null;
    if (!Platform.isIOS && _processor == null) return null;
    if (isGenerating.value) return null;

    isGenerating.value = true;
    StreamSubscription? progressSub;
    StreamSubscription? logSub;

    try {
      final generation = effectiveGenerationSettings();
      final effectiveSteps = generation.steps;

      int availableRamMb = 0;
      if (Platform.isAndroid) {
        try {
          availableRamMb = await SdFlutterAndroid.getAvailableMemory();
        } catch (e) {
          print('[LocalImageService] Available memory check failed: $e');
        }
      }

      // The iOS plugin wrapper still hardcodes 512x512 and accepts
      // only prompt+steps; Android receives the full preset below.
      final imageWidth = Platform.isIOS ? 512 : generation.width;
      final imageHeight = Platform.isIOS ? 512 : generation.height;

      print(
          '[LocalImageService] generateImage start: prompt="$prompt", backend=${currentBackend.value.displayName}, size=${imageWidth}x$imageHeight, steps=$effectiveSteps, cfg=${generation.cfgScale}, sampler=${generation.sampleMethod.name}, schedule=${generation.schedule.name}, negativeChars=${generation.negativePrompt.length}, availableRam=${availableRamMb}MB');

      GenerationResult? result;

      if (Platform.isIOS) {
        if (currentBackend.value == Backend.metal) {
          // CoreML Route
          const coreMlChannel = MethodChannel('coreml_stable_diffusion');
          coreMlChannel.setMethodCallHandler((call) async {
            if (call.method == 'onProgress') {
              final args = call.arguments as Map;
              onProgress?.call((args['step'] as num).toInt(),
                  (args['total'] as num).toInt());
            }
          });

          final bytes =
              await coreMlChannel.invokeMethod<Uint8List>('generateImage', {
            'prompt': prompt,
            'steps': effectiveSteps,
          });

          coreMlChannel.setMethodCallHandler(null);

          if (bytes != null) {
            isGenerating.value = false;
            return bytes; // CoreML returns PNG directly
          } else {
            result = GenerationResult(
                rgbBytes: null,
                width: imageWidth,
                height: imageHeight,
                error: 'Failed to generate on CoreML');
          }
        } else {
          // Standard C++ Metal Route
          final bytes = await SdFlutterAndroid.generateImage(
            prompt,
            steps: effectiveSteps,
            onProgress: onProgress,
          );
          result = GenerationResult(
            rgbBytes: bytes,
            width: imageWidth,
            height: imageHeight,
            error: bytes == null ? 'Failed to generate on iOS' : null,
          );
        }
      } else {
        // Subscribe to progress and log streams. During the face-fix
        // pass the refine steps are not forwarded: the chat progress
        // UI is step/total for the base image and would jump
        // backwards; latestLog carries the face-fix status instead.
        progressSub = _processor!.progressStream.listen((update) {
          print(
              '[LocalImageService] Progress: step ${update.step}/${update.totalSteps}');
          if (!_faceFixRunning) {
            onProgress?.call(update.step, update.totalSteps);
          }
        });
        logSub = _processor!.logStream.listen((log) {
          print('[LocalImageService] Log [L${log.level}]: ${log.message}');
          latestLog.value = log.message;
        });

        result = await _processor!.generate(
          prompt: prompt,
          negativePrompt: generation.negativePrompt,
          width: imageWidth,
          height: imageHeight,
          steps: effectiveSteps,
          cfgScale: generation.cfgScale,
          sampleMethod: generation.sampleMethod,
          schedule: generation.schedule,
        );
        // Subscriptions stay alive through the face-fix pass below
        // (its log lines land in latestLog); cancelled after encode.
      }

      print(
          '[LocalImageService] Generation result: error=${result.error}, bytes=${result.rgbBytes?.length}, ${result.width}x${result.height}');

      if (result.error != null || result.rgbBytes == null) {
        await progressSub?.cancel();
        await logSub?.cancel();
        print('[LocalImageService] Generation failed: ${result.error}');
        Get.find<AppLogService>().error(
          'Local image generation failed',
          details:
              'backend=${currentBackend.value.displayName}, model=${loadedModelName.value}, error=${result.error ?? "empty image bytes"}',
        );
        isGenerating.value = false;
        return null;
      }

      // Convert raw RGB to PNG
      // TODO: switch to ui.decodeImageFromPixels for GPU-accelerated decode
      print(
          '[LocalImageService] Encoding ${result.width}x${result.height} RGB to PNG...');

      Uint8List pngBytes;
      if (Platform.isIOS) {
        // iOS wrapper already returns RGB data. Wait, actually `SdIosWrapper.mm` returns raw RGB bytes.
        // We still need to encode it to PNG.
        final image = img.Image.fromBytes(
          width: 512, // iOS wrapper hardcodes 512x512 currently
          height: 512,
          bytes: result.rgbBytes!.buffer,
          numChannels: 3,
        );
        pngBytes = Uint8List.fromList(img.encodePng(image));
      } else {
        var image = img.Image.fromBytes(
          width: result.width,
          height: result.height,
          bytes: result.rgbBytes!.buffer,
          numChannels: 3,
        );
        // Face-fix second pass (Android FFI path only; the iOS
        // wrappers cannot img2img). runFaceFix returns the original
        // image on any failure, so generation cannot break here.
        image = await _runFaceFixPass(
          image,
          generation: generation,
          onProgress: onProgress,
        );
        pngBytes = Uint8List.fromList(img.encodePng(image));
      }

      await progressSub?.cancel();
      await logSub?.cancel();
      print('[LocalImageService] PNG encoded: ${pngBytes.length} bytes');

      isGenerating.value = false;
      return pngBytes;
    } catch (e, stack) {
      await progressSub?.cancel();
      await logSub?.cancel();
      isGenerating.value = false;
      print('[LocalImageService] Native Generation Error: $e');
      print('[LocalImageService] Stack: $stack');
      Get.find<AppLogService>().error('Local image generation exception',
          details:
              'backend=${currentBackend.value.displayName}, model=${loadedModelName.value}, error=$e');
      return null;
    }
  }

  /// ADetailer-style face refinement over the just-generated image.
  /// Uses the loaded model's own preset steps/CFG/sampler/schedule
  /// (so LCM/Lightning models refine at their low CFG too) and the
  /// user's negative prompt; only the refine prompt is face-specific.
  /// The memory gate re-checks available RAM before refining: the
  /// model is already resident, so the estimate is refine
  /// activations only, but a phone that just survived generation
  /// must not be tipped into LMK by a second pass.
  Future<img.Image> _runFaceFixPass(
    img.Image image, {
    required ImageGenerationPreset generation,
    void Function(int step, int totalSteps)? onProgress,
  }) async {
    final settings = faceFixSettings;
    if (!settings.enabled) {
      print('[LocalImageService] Face fix off — skipping');
      return image;
    }
    final jobId = _jobId;
    _faceFixRunning = true;
    try {
      // Hold the chat progress UI at its finishing state while the
      // face pass runs; latestLog carries the detailed status.
      onProgress?.call(generation.steps, generation.steps);
      return await runFaceFix(
        original: image,
        settings: settings,
        detector: MlKitFaceDetector(),
        negativePrompt: generation.negativePrompt,
        isSdxl: AppConstants.isSdxlImageModel(loadedModelName.value),
        isCancelled: () => jobId != _jobId,
        log: (message) {
          print('[LocalImageService] $message');
          latestLog.value = message;
        },
        memoryGateAllows: () async {
          if (!Platform.isAndroid) return true;
          var availableBytes = 0;
          try {
            availableBytes =
                await SdFlutterAndroid.getAvailableMemory() * 1024 * 1024;
          } catch (e) {
            print('[LocalImageService] Face-fix memory check failed: $e');
          }
          final gate = evaluateLoadGate(
            estimatedBytes: 500 * 1024 * 1024,
            availableBytes: availableBytes,
          );
          print('[LocalImageService] Face-fix memory gate: estimated '
              '${gate.estimatedLabel}, available ${gate.availableLabel}, '
              'allowed=${gate.allowed}');
          return gate.allowed;
        },
        refine: (request) async {
          final result = await _processor!.generate(
            prompt: request.prompt,
            negativePrompt: request.negativePrompt,
            width: request.width,
            height: request.height,
            steps: generation.steps,
            cfgScale: generation.cfgScale,
            sampleMethod: generation.sampleMethod,
            schedule: generation.schedule,
            initRgba: request.initRgba,
            initWidth: request.width,
            initHeight: request.height,
            mask: request.mask,
            maskWidth: request.width,
            maskHeight: request.height,
            strength: request.strength,
          );
          if (result.error != null || result.rgbBytes == null) {
            print('[LocalImageService] Face refine failed: ${result.error}');
            return null;
          }
          return img.Image.fromBytes(
            width: result.width,
            height: result.height,
            bytes: result.rgbBytes!.buffer,
            numChannels: 3,
          );
        },
      );
    } finally {
      _faceFixRunning = false;
    }
  }
}
