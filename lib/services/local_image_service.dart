import 'dart:async';
import 'dart:io' show File, Platform;
import 'package:flutter/foundation.dart' show compute;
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

/// RGB -> PNG off the main isolate: encoding on the UI isolate
/// hitches the phone right when generation finishes.
Uint8List encodeRgbPng(Map<String, Object> args) {
  final image = img.Image.fromBytes(
    width: args['width'] as int,
    height: args['height'] as int,
    bytes: (args['rgb'] as Uint8List).buffer,
    numChannels: 3,
  );
  return Uint8List.fromList(img.encodePng(image));
}

/// Persist/return the finished base image BEFORE any refinement
/// runs, then refine. A refine crash or failure can then never lose
/// the base image: it is already in chat (device-proven loss
/// 2026-12-13, face-refine SIGSEGV took the completed base with it).
Future<T> persistBaseBeforeRefine<T>({
  required T base,
  required FutureOr<void> Function(T base)? onBaseImage,
  required Future<T> Function() refine,
}) async {
  await onBaseImage?.call(base);
  return refine();
}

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

  /// Honest note when a generation fell back to CPU (shown in log/UI).
  final backendFallbackNote = ''.obs;

  // Retained load configuration so generation-time recovery (CPU
  // fallback after a GPU allocation failure, encode-capable reload
  // when face fix is toggled on after load) can reload the same
  // model without asking the user to load it again.
  String? _loadedModelPath;
  String? _loadedTaesdPath;
  QuantizationType _loadedQuantization = QuantizationType.f16;
  double _loadedMaxVramGb = 0.0;
  bool _loadedIsSdxl = false;
  bool _encodeCapable = false;

  /// Whether the resident context can img2img (full VAE encoder).
  bool get encodeCapable => _encodeCapable;

  String? get lastModelPath =>
      _hive.getSetting<String>(AppConstants.keyImageModelPath);
  String? get lastModelName =>
      _hive.getSetting<String>(AppConstants.keyImageModelName);

  /// Image-improvement toggles, read fresh so a flip applies to
  /// the next load/generation. Before the migration marker exists
  /// the defaults apply (light ON, heavy OFF) whatever was stored
  /// before — an existing user whose face fix was ON gets it OFF
  /// until they turn it back on (2026-12-13 user decision).
  ImageImprovementToggles get improvementToggles =>
      ImageImprovementToggles.fromStored(
        migrated: _hive.getSetting<bool>(
                AppConstants.keyImageImprovementsMigrated) ??
            false,
        negativePrompt: _hive
            .getSetting<bool>(AppConstants.keyImageImproveNegativePrompt),
        presetQuality: _hive
            .getSetting<bool>(AppConstants.keyImageImprovePresetQuality),
        faceFix:
            _hive.getSetting<bool>(AppConstants.keyImageFaceFixEnabled),
        largeDimensions: _hive
            .getSetting<bool>(AppConstants.keyImageImproveLargeDimensions),
        moreSteps:
            _hive.getSetting<bool>(AppConstants.keyImageImproveMoreSteps),
      );

  /// Face-fix user settings, read fresh each generation so a toggle
  /// flip applies to the very next image. Face fix is a heavy
  /// improvement: OFF by default, and its ON state is also what
  /// makes a load encode-capable (full VAE instead of TAESD).
  FaceFixSettings get faceFixSettings => FaceFixSettings(
        enabled: improvementToggles.faceFix,
        strength: _hive.getSetting<double>(AppConstants.keyImageFaceFixStrength,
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
  ImageGenerationPreset effectiveGenerationSettings({Backend? backend}) {
    return resolveImageGenerationSettings(
      loadedModelName: loadedModelName.value,
      presetModelName:
          _hive.getSetting<String>(AppConstants.keyImageGenPresetModel),
      saved: _savedGenerationSettings,
      backend: backend ?? currentBackend.value,
      toggles: improvementToggles,
      userSettings: decodeImageUserSettings(
        _hive.getSetting<String>(AppConstants.keyImageGenUserSettings),
      ),
    );
  }

  /// Apply what this load must use: the user's saved adjustments
  /// for [modelName] if they exist, else its recommended preset.
  /// A load never reverts a manual edit to the preset (2026-12-13:
  /// 28 steps set on Pony silently became the preset's 12 on the
  /// next load).
  Future<void> _applySettingsForLoadedModel(String modelName) async {
    final userSettings = decodeImageUserSettings(
      _hive.getSetting<String>(AppConstants.keyImageGenUserSettings),
    );
    // Migration: before per-model user settings existed, a manual
    // edit lived only in the saved keys against the preset model.
    // If those saved values differ from that model's preset, they
    // were the user's edit — adopt them instead of losing them.
    if (!userSettings.containsKey(modelName) &&
        _hive.getSetting<String>(AppConstants.keyImageGenPresetModel) ==
            modelName) {
      final saved = _savedGenerationSettings;
      // A preset-applied default (full or toggle-shaped) is not a
      // manual edit: adopting it would freeze yesterday's heavy
      // values as a "user edit" and defeat heavy-OFF defaults.
      if (!isPresetAppliedImageSettings(
        saved: saved,
        modelName: modelName,
        toggles: improvementToggles,
      )) {
        userSettings[modelName] = saved;
        await _hive.setSetting(
          AppConstants.keyImageGenUserSettings,
          encodeImageUserSettings(userSettings),
        );
        print('[LocalImageService] Adopted existing manual settings '
            'for $modelName: ${saved.sizeLabel}, steps=${saved.steps}');
      }
    }
    final preset = resolveImageSettingsForLoad(
      modelName: modelName,
      userSettings: userSettings,
      toggles: improvementToggles,
    );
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
    print('[LocalImageService] Applied generation settings for '
        '$modelName (${userSettings.containsKey(modelName) ? 'user' : 'preset'}): '
        '${preset.sizeLabel}, steps=${preset.steps}, '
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
    required bool vaeDecodeOnly,
  }) async {
    final isGpuBackend = backend != Backend.cpu;
    print(
        '[LocalImageService] Creating SdIsolateProcessor (backend=${backend.displayName}, quant=${quantization.displayName}, vaeDecodeOnly=$vaeDecodeOnly)...');
    _processor = SdIsolateProcessor(
      modelPath: modelPath,
      // Capped, never all cores: generation must leave the phone
      // usable (2026-12-13 lag regression).
      nThreads: generationThreadCount(Platform.numberOfProcessors),
      // Flash attention CPU-only, as before 2026-12-13: enabling
      // it on OpenCL (f3d0b0a, to avoid the 512x768 attention
      // matrix allocation) coincided with severe phone-wide
      // stutter during GPU generation that never happened on GPU
      // before. OpenCL generation is capped at 512px longest side
      // and an allocation failure falls back to CPU generation
      // honestly, so the matrix stays bounded without flash
      // kernels saturating the GPU.
      flashAttn: backend == Backend.cpu,
      vaeTiling: true,
      taesdPath: taesdPath,
      backend: backend,
      quantizationType: quantization,
      offloadParamsToCpu: isGpuBackend,
      enableMmap: true,
      keepVaeOnCpu: isGpuBackend,
      maxVram: maxVramGb,
      // Never free params after each stage: sd.cpp frees the
      // conditioner/diffusion/VAE parameter buffers after their
      // stage and never reloads them, so the context becomes
      // single-use — the face-refine second pass and every later
      // generation would run on freed weights. It also did not
      // explain Pony's slow first conditioning (2026-12-13). The
      // pre-load memory gate is the memory protection instead.
      freeParamsImmediately: false,
      vaeDecodeOnly: vaeDecodeOnly,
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
            await _applySettingsForLoadedModel(loadedModelName.value);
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
          await _applySettingsForLoadedModel(loadedModelName.value);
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

      // SDXL generation stays capped at 384px for memory safety,
      // but SDXL no longer vetoes the user's GPU choice by itself:
      // flash attention on OpenCL, native quantized weights, load
      // candidates [GPU, CPU], and the generation-time CPU retry on
      // allocation failure make an explicit GPU attempt fall back
      // honestly instead of silently staying on CPU (2026-12-13).
      final isSdxl =
          AppConstants.isSdxlImageModel('${modelName ?? ''} $modelPath');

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
            expansionFactor: quantization == QuantizationType.f32 ? 2.0 : 1.0,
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
      // The user's GPU Safety guard may veto GPU for this model,
      // but never silently: the reason is shown in Settings and in
      // the load result.
      final backendDecision = resolveImageBackendUse(
        forceCpu: forceCpu,
        modelSizeMb: modelSizeMb,
        gpuGuardMb: gpuGuardMb,
      );
      useGpu = backendDecision.useGpu;
      final backendVetoReason = backendDecision.reason;
      if (backendVetoReason != null) {
        print('[LocalImageService] $backendVetoReason');
      }

      // The requested backend is the user's saved preference, not
      // whatever the previous load actually landed on — a CPU
      // fallback must not erase a GPU choice.
      final savedBackendIndex = _hive.getSetting<int>(
          AppConstants.keyImageGenBackend,
          defaultValue: Backend.cpu.index);
      final requestedBackend = savedBackendIndex != null &&
              savedBackendIndex >= 0 &&
              savedBackendIndex < Backend.values.length
          ? Backend.values[savedBackendIndex]
          : Backend.cpu;
      if (!useGpu && requestedBackend != Backend.cpu) {
        print(
            '[LocalImageService] GPU preference ${requestedBackend.displayName} not used for this load: '
            '${backendVetoReason ?? 'CPU selected'}');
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

      // Face fix needs an img2img-capable context: full VAE with
      // its encoder, no decoder-only TAESD replacing it, and
      // vae_decode_only=false. That was the 2026-12-13 SIGSEGV:
      // TAESD decode-only context + img2img encode = null encoder.
      // When face fix is off, keep the TAESD fast-decode path.
      // If the encode-capable load fails everywhere (e.g. a GGUF
      // whose VAE encoder tensors were stripped), fall back to the
      // decode-only load so txt2img never regresses; face fix then
      // stays off for that context and says so.
      // SDXL face fix is skipped entirely (a second near-full CPU
      // generation is untenable at SDXL step costs), so SDXL keeps
      // the TAESD fast-decode load.
      final wantEncodeCapable = faceFixSettings.enabled && !isSdxl;
      final loadConfigs = <({bool encodeCapable, String? taesdPath})>[
        if (wantEncodeCapable) (encodeCapable: true, taesdPath: null),
        (encodeCapable: false, taesdPath: taesdPath),
      ];
      for (final config in loadConfigs) {
        for (final backend in candidateBackends) {
          print('[LocalImageService] Trying backend: '
              '${backend.displayName} '
              '(encodeCapable=${config.encodeCapable})');
          final modelLoaded = await _tryLoadWithBackend(
            backend: backend,
            modelPath: modelPath,
            taesdPath: config.taesdPath,
            maxVramGb: backend == Backend.cpu ? 0.0 : maxVramGb,
            quantization: quantization,
            vaeDecodeOnly: !config.encodeCapable,
          );
          if (!modelLoaded) {
            print('[LocalImageService] Backend failed: '
                '${backend.displayName}; trying fallback');
            continue;
          }

          currentBackend.value = backend;
          isUsingGpu.value = backend != Backend.cpu;
          isModelLoaded.value = true;
          isLoadingModel.value = false;
          loadedModelName.value = modelName ?? modelPath.split('/').last;
          _loadedModelPath = modelPath;
          _loadedTaesdPath = taesdPath;
          _loadedQuantization = quantization;
          _loadedMaxVramGb = maxVramGb;
          _loadedIsSdxl = isSdxl;
          _encodeCapable = _processor?.encodeCapable ?? false;
          // Why the actual backend differs from the user's choice,
          // for Settings and the load result. Empty when it matches.
          backendFallbackNote.value = backendVetoReason ??
              (useGpu &&
                      requestedBackend != Backend.cpu &&
                      backend == Backend.cpu
                  ? '${requestedBackend.displayName} could not load '
                      'this model, so it loaded on CPU. Your GPU '
                      'choice is kept for the next model.'
                  : '');
          print('[LocalImageService] Loaded: backend='
              '${backend.displayName}, encodeCapable=$_encodeCapable, '
              'cancelAvailable=${_processor?.cancelAvailable}');
          await _hive.setSetting(AppConstants.keyImageModelPath, modelPath);
          await _hive.setSetting(
              AppConstants.keyImageModelName, loadedModelName.value);
          await _applySettingsForLoadedModel(loadedModelName.value);
          // The saved backend key is the user's preference; a load
          // landing on CPU must never overwrite it.
          await _hive.setSetting(AppConstants.keyImageGenQuantization,
              currentQuantization.value.index);
          final faceNote = wantEncodeCapable && !_encodeCapable
              ? ' Face fix is unavailable for this load (no VAE '
                  'encoder); images still generate normally.'
              : '';
          final openClNote = backend == Backend.opencl && !isSdxl
              ? ' OpenCL size is capped at the proven 512px longest '
                  'side; CPU keeps the full portrait preset.'
              : '';
          final backendNote = backendFallbackNote.value.isEmpty
              ? ''
              : ' ${backendFallbackNote.value}';
          return (isSdxl
                  ? 'SDXL image model loaded on ${backend.displayName} '
                      'at reduced size with its native quantized '
                      'weights. Warning: SDXL is very heavy on a '
                      'phone — close other apps first, and expect '
                      'generation to be slow.'
                  : 'Image model loaded on ${backend.displayName}.') +
              backendNote +
              faceNote +
              openClNote;
        }
        if (config.encodeCapable) {
          print('[LocalImageService] Encode-capable load failed on '
              'every backend; falling back to decode-only load');
          latestLog.value = 'Full-VAE load failed; retrying with fast decode '
              '(face fix off for this load)';
        }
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

  /// Reload the retained model on [backend] with the requested
  /// encode capability. Used by CPU fallback and by the
  /// face-fix-toggled-on-after-load path. On failure the processor
  /// is null and the caller decides whether to restore.
  Future<bool> _reloadProcessor({
    required Backend backend,
    required bool encodeCapable,
  }) async {
    final modelPath = _loadedModelPath;
    if (modelPath == null) return false;
    await _processor?.dispose();
    _processor = null;
    final loaded = await _tryLoadWithBackend(
      backend: backend,
      modelPath: modelPath,
      taesdPath: encodeCapable ? null : _loadedTaesdPath,
      maxVramGb: backend == Backend.cpu ? 0.0 : _loadedMaxVramGb,
      quantization: _loadedQuantization,
      vaeDecodeOnly: !encodeCapable,
    );
    if (loaded) {
      currentBackend.value = backend;
      isUsingGpu.value = backend != Backend.cpu;
      isModelLoaded.value = true;
      _encodeCapable = _processor?.encodeCapable ?? false;
    }
    return loaded;
  }

  /// Face fix toggled on after a decode-only load: reload once with
  /// the full VAE encoder before generating, instead of running
  /// img2img on a context that cannot encode. If that reload fails,
  /// restore the decode-only context and let generation proceed
  /// without face fix (honest log, base image still generated).
  Future<void> _ensureEncodeCapableForFaceFix() async {
    if (Platform.isIOS ||
        !faceFixSettings.enabled ||
        _encodeCapable ||
        _loadedModelPath == null) {
      return;
    }
    final originalBackend = currentBackend.value;
    final candidates = <Backend>[
      originalBackend,
      if (originalBackend != Backend.cpu) Backend.cpu,
    ];
    latestLog.value = 'Face fix on — reloading model with full VAE encoder…';
    print('[LocalImageService] Encode-capable reload '
        'for face fix (backend=${originalBackend.displayName})');
    for (final backend in candidates) {
      if (await _reloadProcessor(backend: backend, encodeCapable: true) &&
          _encodeCapable) {
        latestLog.value = 'Model reloaded with VAE encoder for face fix';
        return;
      }
      if (_processor != null) break; // loaded but not encode-capable
    }
    print('[LocalImageService] Encode-capable reload failed; '
        'restoring decode-only context, face fix will skip');
    latestLog.value =
        'Could not load VAE encoder — generating without face fix';
    for (final backend in candidates) {
      if (await _reloadProcessor(backend: backend, encodeCapable: false)) {
        return;
      }
    }
    isModelLoaded.value = false;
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
    _loadedModelPath = null;
    _loadedTaesdPath = null;
    _encodeCapable = false;
    backendFallbackNote.value = '';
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

  // Native work runs synchronously in the generation isolate.
  // Cancel sets a native atomic (checked between stages/steps and,
  // on CPU, inside ggml graph compute); _nativeJobRunning stays
  // true until the native call actually returns, so a new job or
  // unload cannot race a still-stopping render.
  bool _nativeJobRunning = false;
  bool _faceFixRunning = false;
  int _jobId = 0;

  /// Why the last [generateImage] call returned null, when known.
  String? lastFailureReason;

  void cancelGeneration() {
    final jobId = _jobId;
    _jobId++;
    final processor = _processor;
    final sent = processor?.cancelActiveGeneration(jobId) ?? false;
    // Proof the flag landed in the generation library, logged to
    // the app log (print() alone left the 2026-12-13 dead Cancel
    // with no trace to diagnose from).
    final landed = processor == null
        ? false
        : SdFfiBindings.cancelRequestedFor(processor.backend, jobId);
    Get.find<AppLogService>().info(
      'Image generation cancel requested: job=$jobId '
      'nativeCancelSent=$sent flagLanded=$landed '
      'backend=${processor?.backend.displayName} '
      'wasGenerating=${isGenerating.value}',
    );
    if (isGenerating.value) {
      latestLog.value = sent
          ? 'Cancelling generation…'
          : 'Cancelling — native cancel unavailable on this backend, '
              'waiting for the current step to finish';
      isGenerating.value = false;
    }
  }

  Future<Uint8List?> generateImage({
    required String prompt,
    void Function(int step, int totalSteps)? onProgress,
    FutureOr<void> Function(Uint8List basePngBytes)? onBaseImage,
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
        jobId: jobId,
        onProgress: (step, total) {
          if (jobId == _jobId) onProgress?.call(step, total);
        },
        onBaseImage: onBaseImage,
      );
      return jobId == _jobId ? bytes : null;
    } finally {
      _nativeJobRunning = false;
    }
  }

  Future<Uint8List?> _generateImage({
    required String prompt,
    required int jobId,
    void Function(int step, int totalSteps)? onProgress,
    FutureOr<void> Function(Uint8List basePngBytes)? onBaseImage,
  }) async {
    if (!isModelLoaded.value) return null;
    if (!Platform.isIOS && _processor == null) return null;
    if (isGenerating.value) return null;

    isGenerating.value = true;
    StreamSubscription? progressSub;
    StreamSubscription? logSub;

    Future<GenerationResult> runBaseGeneration(
      ImageGenerationPreset generation,
    ) async {
      // Subscribe to progress and log streams. During the face-fix
      // pass the refine steps are not forwarded: the chat progress
      // UI is step/total for the base image and would jump
      // backwards; latestLog carries the face-fix status instead.
      await progressSub?.cancel();
      await logSub?.cancel();
      progressSub = _processor!.progressStream.listen((update) {
        print('[LocalImageService] Progress: step '
            '${update.step}/${update.totalSteps}');
        if (!_faceFixRunning) {
          onProgress?.call(update.step, update.totalSteps);
        }
      });
      logSub = _processor!.logStream.listen((log) {
        // No per-line print/obs churn during generation; errors
        // still surface immediately.
        if (log.level >= 2) {
          print('[LocalImageService] Log [L${log.level}]: ${log.message}');
        }
        latestLog.value = log.message;
      });
      return _processor!.generate(
        prompt: prompt,
        negativePrompt: generation.negativePrompt,
        width: generation.width,
        height: generation.height,
        steps: generation.steps,
        cfgScale: generation.cfgScale,
        sampleMethod: generation.sampleMethod,
        schedule: generation.schedule,
        vaeTiling: true,
        jobId: jobId,
      );
    }

    try {
      // Face fix toggled on after a decode-only load reloads with
      // the full VAE encoder first; never img2img a decode-only
      // context.
      await _ensureEncodeCapableForFaceFix();
      if (jobId != _jobId) {
        isGenerating.value = false;
        lastFailureReason = 'Image generation cancelled.';
        return null;
      }
      if (!Platform.isIOS && _processor == null) {
        isGenerating.value = false;
        lastFailureReason = 'Image model could not be reloaded. Load it again.';
        return null;
      }

      var generation = effectiveGenerationSettings();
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

      print('[LocalImageService] generateImage start: prompt="$prompt", '
          'backend=${currentBackend.value.displayName}, '
          'size=${imageWidth}x$imageHeight, steps=$effectiveSteps, '
          'cfg=${generation.cfgScale}, '
          'sampler=${generation.sampleMethod.name}, '
          'schedule=${generation.schedule.name}, '
          'negativeChars=${generation.negativePrompt.length}, '
          'encodeCapable=$_encodeCapable, '
          'availableRam=${availableRamMb}MB');

      GenerationResult? result;

      if (Platform.isIOS) {
        if (currentBackend.value == Backend.metal) {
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
            await onBaseImage?.call(bytes);
            isGenerating.value = false;
            return bytes; // CoreML returns PNG directly
          }
          result = GenerationResult(
              rgbBytes: null,
              width: imageWidth,
              height: imageHeight,
              error: 'Failed to generate on CoreML');
        } else {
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
      } else if (jobId != _jobId) {
        isGenerating.value = false;
        lastFailureReason = 'Image generation cancelled.';
        return null;
      } else {
        result = await runBaseGeneration(generation);

        // Generation-time GPU allocation failure: reload on CPU and
        // retry the same request once, at the CPU (uncapped) size.
        // Device-proven need: OpenCL 512x768 died allocating a
        // 1152 MiB compute buffer with no fallback (2026-12-13).
        if ((result.error != null || result.rgbBytes == null) &&
            jobId == _jobId &&
            shouldFallbackToCpuAfterGenerationFailure(
              backend: currentBackend.value,
              error: result.error,
            )) {
          final failedBackend = currentBackend.value;
          final note = '${failedBackend.displayName} ran out of '
              'compute memory — retrying on CPU (slower, full size)';
          print('[LocalImageService] $note. Error: ${result.error}');
          latestLog.value = note;
          backendFallbackNote.value = note;
          final reloaded = await _reloadProcessor(
            backend: Backend.cpu,
            encodeCapable: _encodeCapable,
          );
          if (reloaded && jobId == _jobId) {
            generation = effectiveGenerationSettings(backend: Backend.cpu);
            print('[LocalImageService] CPU retry at '
                '${generation.sizeLabel}, steps=${generation.steps}');
            result = await runBaseGeneration(generation);
          } else if (jobId == _jobId) {
            // Restore the GPU context so the model stays loaded.
            await _reloadProcessor(
              backend: failedBackend,
              encodeCapable: _encodeCapable,
            );
            lastFailureReason =
                '$note, but the CPU reload failed. Try again or '
                'choose a smaller size.';
          }
        }
      }

      print('[LocalImageService] Generation result: '
          'error=${result.error}, bytes=${result.rgbBytes?.length}, '
          '${result.width}x${result.height}');

      if (result.error != null ||
          result.rgbBytes == null ||
          result.rgbBytes!.length != result.width * result.height * 3) {
        await progressSub?.cancel();
        await logSub?.cancel();
        print('[LocalImageService] Generation failed: ${result.error}');
        if ((result.error ?? '').toLowerCase().contains('cancel')) {
          lastFailureReason = 'Image generation cancelled.';
          latestLog.value = 'Generation cancelled';
        } else {
          Get.find<AppLogService>().error(
            'Local image generation failed',
            details: 'backend=${currentBackend.value.displayName}, '
                'model=${loadedModelName.value}, '
                'error=${result.error ?? "empty/bad image bytes"}',
          );
          lastFailureReason ??=
              'Image generation failed: ${result.error ?? 'empty image'}';
        }
        isGenerating.value = false;
        return null;
      }

      print('[LocalImageService] Encoding '
          '${result.width}x${result.height} RGB to PNG...');

      Uint8List pngBytes;
      if (Platform.isIOS) {
        pngBytes = await compute(encodeRgbPng, {
          'rgb': result.rgbBytes!,
          'width': 512,
          'height': 512,
        });
        await onBaseImage?.call(pngBytes);
      } else {
        final baseImage = img.Image.fromBytes(
          width: result.width,
          height: result.height,
          bytes: result.rgbBytes!.buffer,
          numChannels: 3,
        );
        final basePng = await compute(encodeRgbPng, {
          'rgb': result.rgbBytes!,
          'width': result.width,
          'height': result.height,
        });
        // Base image goes to chat FIRST; only then does face fix
        // run. Any refine failure returns the base PNG untouched.
        try {
          pngBytes = await persistBaseBeforeRefine<Uint8List>(
            base: basePng,
            onBaseImage: onBaseImage,
            refine: () async {
              final refined = await _runFaceFixPass(
                baseImage,
                generation: generation,
                jobId: jobId,
                onProgress: onProgress,
              );
              return identical(refined, baseImage)
                  ? basePng
                  : await compute(encodeRgbPng, {
                      'rgb': refined.getBytes(order: img.ChannelOrder.rgb),
                      'width': refined.width,
                      'height': refined.height,
                    });
            },
          );
        } catch (e) {
          print('[LocalImageService] Base/refine handoff failed ($e); '
              'keeping base image');
          pngBytes = basePng;
        }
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
          details: 'backend=${currentBackend.value.displayName}, '
              'model=${loadedModelName.value}, error=$e');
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
    required int jobId,
    void Function(int step, int totalSteps)? onProgress,
  }) async {
    final settings = faceFixSettings;
    if (!settings.enabled) {
      print('[LocalImageService] Face fix off — skipping');
      return image;
    }
    if (_loadedIsSdxl) {
      print('[LocalImageService] Face fix skipped for SDXL: refine '
          'would be a second near-full CPU generation');
      latestLog.value =
          'Face fix skipped for SDXL (too slow on phone CPU)';
      return image;
    }
    if (!_encodeCapable) {
      // Hard stop, not a preference: img2img on a decode-only
      // context is the 2026-12-13 SIGSEGV. Keep the base image.
      print('[LocalImageService] Face fix skipped: resident context '
          'is decode-only (no VAE encoder)');
      latestLog.value = 'Face fix skipped — this load has no VAE encoder; '
          'base image kept';
      return image;
    }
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
        isSdxl: _loadedIsSdxl,
        maxRefineSide: currentBackend.value == Backend.opencl ? 512 : null,
        isCancelled: () => jobId != _jobId,
        log: (message) {
          print('[LocalImageService] $message');
          latestLog.value = message;
        },
        memoryGateAllows: (width, height) async {
          if (!Platform.isAndroid) return true;
          var availableBytes = 0;
          try {
            availableBytes =
                await SdFlutterAndroid.getAvailableMemory() * 1024 * 1024;
          } catch (e) {
            print('[LocalImageService] Face-fix memory check failed: $e');
          }
          // Fail closed when RAM is unmeasured: skipping refine is
          // always safe (base image is already in chat).
          if (availableBytes <= 0) {
            print('[LocalImageService] Face-fix memory gate: '
                'available RAM unmeasured — refusing refine');
            return false;
          }
          // Estimate scales with refine pixels (full-VAE encode +
          // sampler + decode activations), not a flat guess.
          final estimatedBytes = (300 * 1024 * 1024) + width * height * 1200;
          final gate = evaluateLoadGate(
            estimatedBytes: estimatedBytes,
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
            vaeTiling: true,
            jobId: jobId,
            initRgba: request.initRgba,
            initWidth: request.width,
            initHeight: request.height,
            mask: request.mask,
            maskWidth: request.width,
            maskHeight: request.height,
            strength: request.strength,
          );
          if (result.error != null ||
              result.rgbBytes == null ||
              result.rgbBytes!.length != result.width * result.height * 3 ||
              result.width != request.width ||
              result.height != request.height) {
            print('[LocalImageService] Face refine failed: '
                '${result.error} (${result.width}x${result.height}, '
                '${result.rgbBytes?.length} bytes)');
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
