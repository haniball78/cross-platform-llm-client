import 'dart:async';
import 'package:get/get.dart';
import 'hive_service.dart';
import '../core/constants.dart';
import 'context_builder.dart';
import 'device_info_service.dart';
import 'app_log_service.dart';
import 'cluster_service.dart';
import 'gguf_metadata.dart';
import 'model_load_gate.dart';
import 'stop_sequence_filter.dart';

// Conditionally import llama_flutter_android — only on Android
import 'inference_android.dart' if (dart.library.html) 'inference_stub.dart'
    as platform;

/// Cross-platform inference service.
/// - Android / iOS: uses llama_flutter_android for local GGUF models
/// - Android: uses flutter_litert_lm for LiteRT-LM models
/// - Web: cloud-only mode (local inference coming soon)
class InferenceService extends GetxService {
  final HiveService _hive = Get.find<HiveService>();

  // ── Observable State ──
  final isModelLoaded = false.obs;
  final isGenerating = false.obs;
  final isLoadingModel = false.obs;
  final isVisionLoaded = false.obs;
  final loadingModelName = ''.obs;
  final loadedModelName = ''.obs;
  final tokenCount = 0.obs;
  final tokensPerSecond = 0.0.obs;
  final contextTokensUsed = 0.obs;
  final contextTokensTotal = 0.obs;
  final modelLoadProgress = 0.0.obs;
  final generationSource = ''.obs;
  final streamingText = ''.obs;
  final gpuName = ''.obs;
  final gpuLayersUsed = 0.obs;
  int _generationId = 0;

  /// Incremented whenever a generation is stopped early (by the user, a
  /// newer generation, or a disconnecting server client). Callers compare it
  /// before/after generate() to detect that their result was cut short.
  int get stopCount => _stopCount;
  int _stopCount = 0;
  final isGpuAccelerated = false.obs;
  final loadedModelRuntime = ''.obs;
  final loadedBackend = ''.obs;

  /// Whether the current platform supports local inference.
  bool get supportsLocalInference => platform.supportsLocalInference;

  // Platform-specific engine
  platform.InferenceEngine? _engine;
  String _sessionNativeRuntime = '';

  String get sessionNativeRuntime => _sessionNativeRuntime;

  /// The loaded GGUF model has a working vision projector (images allowed).
  bool get ggufVisionLoaded => _engine?.ggufVisionLoaded ?? false;

  /// The loaded LiteRT model was started with its vision encoder
  /// (images allowed). False on the text-only fallback load.
  bool get liteRtVisionLoaded => _engine?.liteRtVisionLoaded ?? false;

  /// The loaded local model can actually take images right now:
  /// a GGUF model with its vision projector, or a LiteRT model
  /// whose vision encoder loaded. False when no model is loaded
  /// (no engine) — the agent's vision gate also checks
  /// [isModelLoaded], so a stale flag can never leak through.
  bool get localVisionReady => ggufVisionLoaded || liteRtVisionLoaded;

  /// Creates the platform inference engine. Separated out so tests can
  /// supply a scripted engine — the real engine needs Android/iOS
  /// native plugins that cannot run on the test host. Production
  /// always uses the real engine. (No @visibleForTesting here: the
  /// edit guard's definition check is Kotlin-shaped and does not
  /// recognise a Dart method line after an annotation.)
  platform.InferenceEngine createEngine() {
    return platform.InferenceEngine();
  }

  /// Marks a GPU session for [modelName] as pending, on [isLiteRt]'s
  /// runtime keys. Only a process death leaves the marker behind:
  /// every Dart-observed end of the session clears it (load failure,
  /// a load that lands on the CPU, a clean unload, a generation that
  /// returns).
  Future<void> _markGpuPending({
    required bool isLiteRt,
    required String modelName,
  }) async {
    await _hive.setSetting(
      isLiteRt
          ? AppConstants.keyLiteRtGpuLoadPending
          : AppConstants.keyGgufGpuPending,
      true,
    );
    await _hive.setSetting(
      isLiteRt
          ? AppConstants.keyLiteRtGpuPendingModel
          : AppConstants.keyGgufGpuPendingModel,
      modelName,
    );
  }

  /// Clears both runtimes' GPU-pending markers. Only one model is ever
  /// loaded at a time, so clearing both can never drop a live marker.
  Future<void> _clearGpuPendingMarkers() async {
    await _hive.setSetting(AppConstants.keyLiteRtGpuLoadPending, false);
    await _hive.setSetting(AppConstants.keyGgufGpuPending, false);
    await _hive.setSetting(AppConstants.keyLiteRtGpuPendingModel, '');
    await _hive.setSetting(AppConstants.keyGgufGpuPendingModel, '');
  }

  Future<String> loadModel(
    String modelPath, {
    String? modelName,
    String? modelRuntime,
    bool enableLiteRtVision = false,
    String? mmprojPath,
  }) async {
    if (!supportsLocalInference) {
      return 'ERROR: Local inference is not available on this platform. Use Cloud mode.';
    }
    if (isLoadingModel.value) return 'ERROR: Model is already loading.';

    if (platform.isRunning32Bit) {
      final lower = modelPath.toLowerCase();
      if (_runtimeFor(modelPath, modelRuntime) == 'litert') {
        return 'ERROR: LiteRT models need 64-bit Android. This phone runs '
            '32-bit Android; use a small GGUF model (under 1.5 GB) instead.';
      }
      // A 32-bit process can't map a model this large next to everything else.
      if (lower.endsWith('.gguf') &&
          await _fileBytes(modelPath) > 1536 * 1024 * 1024) {
        return 'ERROR: This model is too large for 32-bit Android. Choose a '
            'GGUF model under 1.5 GB (for example a 1B Q4 model).';
      }
    }

    if (modelPath.toLowerCase().endsWith('.safetensors')) {
      return 'ERROR: Cannot load image generation models (.safetensors) into the local text engine. Native local image generation requires the upcoming stable-diffusion engine update. Use Cloud Stability AI for now.';
    }

    try {
      final runtime = _runtimeFor(modelPath, modelRuntime);
      final isLiteRt = runtime == 'litert';
      final liteRtMode = _hive.getSetting<String>(
            AppConstants.keyLiteRtPerformanceMode,
            defaultValue: AppConstants.defaultLiteRtPerformanceMode,
          ) ??
          AppConstants.defaultLiteRtPerformanceMode;
      // The Performance setting alone decides: CPU safe never uses the GPU;
      // Auto fast and GPU fast always try it. A crash doesn't pause the GPU
      // for later loads (Auto fast still falls back to CPU if a GPU load
      // itself fails).
      final cpuOnly = liteRtMode == 'cpu_safe';
      // Catalog CPU-only marking: architectures known to crash the
      // Vulkan path (qwen35 hybrid, device-proven 2026-12-12) never
      // get GPU layers, for any user from the first load — the
      // crash-recovery marker below only protects the load AFTER a
      // crash, which is one crash too late.
      var catalogCpuOnly =
          !isLiteRt && AppConstants.catalogCpuOnly(modelPath);
      GgufInfo? ggufInfo;
      if (!isLiteRt) {
        // Header architecture decides CPU-only for imported/renamed
        // GGUF, and the same header feeds the memory gate below.
        ggufInfo = await readGgufInfo(modelPath);
        if (!catalogCpuOnly) {
          catalogCpuOnly =
              AppConstants.cpuOnlyArchitecture(ggufInfo?.architecture);
        }
      }
      var forceLiteRtCpu = isLiteRt && cpuOnly;
      var shouldTryLiteRtGpu = isLiteRt && !cpuOnly;
      var allowGgufGpu = !isLiteRt && !cpuOnly && !catalogCpuOnly;
      if (catalogCpuOnly) {
        Get.find<AppLogService>().info(
          'Catalog CPU-only model ${modelPath.split('/').last}: '
          'loading on CPU (Vulkan crash known for this architecture)',
        );
      }
      final requestedModelName = modelName ?? modelPath.split('/').last;

      // ── GPU crash recovery (restart detection) ──
      // HONEST LIMITS: a native GPU crash kills the process, so no Dart
      // catch can intercept it — the restart-detection marker below IS
      // the fallback. The first GPU generation after a load can still
      // crash once; this protects the NEXT load, not the crashing one.
      // After a fallback the model stays CPU until the user re-enables
      // the GPU and reloads; a repeat crash repeats the cycle. No
      // infinite loop, no data loss. The trigger is backend==GPU plus
      // process death, for ANY model on EITHER runtime — never a
      // model-name check, only the pending-model EQUALITY check below
      // (the marker belongs to the same model being loaded now).
      // CrashReportingService (Firebase Crashlytics) cannot drive this:
      // it only uploads reports, exposes no synchronous "previous run
      // crashed" flag, and is disabled without google-services.json.
      // So the fallback stays with this local Hive marker.
      final pendingKey = isLiteRt
          ? AppConstants.keyLiteRtGpuLoadPending
          : AppConstants.keyGgufGpuPending;
      final pendingModelKey = isLiteRt
          ? AppConstants.keyLiteRtGpuPendingModel
          : AppConstants.keyGgufGpuPendingModel;
      final gpuWasPending =
          _hive.getSetting<bool>(pendingKey, defaultValue: false) ?? false;
      final pendingModelName = _hive.getSetting<String>(pendingModelKey);
      var fellBackToCpu = false;
      if (gpuWasPending &&
          pendingModelName == requestedModelName &&
          !cpuOnly) {
        // The previous GPU session for this model ended without the
        // marker being cleared — the process died mid-generation (or
        // mid-load). Load CPU-safe this time.
        forceLiteRtCpu = true;
        shouldTryLiteRtGpu = false;
        allowGgufGpu = false;
        fellBackToCpu = true;
        Get.find<AppLogService>().info(
          'GPU crash recovery: previous GPU session for $requestedModelName '
          'ended unexpectedly — loading CPU-safe',
        );
      }
      // Clear crash state left by older versions of the app, and the
      // marker just read (a stale marker for a different model is
      // cleared here too — only the load about to start may set it).
      await _hive.setSetting(AppConstants.keyLiteRtGpuCrashDetected, false);
      await _hive.setSetting(AppConstants.keyLiteRtGpuLoadPending, false);
      await _hive.setSetting(AppConstants.keyGgufGpuPending, false);
      await _hive.setSetting(AppConstants.keyLiteRtGpuPendingModel, '');
      await _hive.setSetting(AppConstants.keyGgufGpuPendingModel, '');

      await unloadModel(source: 'load');
      isLoadingModel.value = true;
      loadingModelName.value = modelName ?? modelPath.split('/').last;
      modelLoadProgress.value = 0.0;

      _engine = createEngine();

      final contextSize = _hive.getSetting<int>(
            AppConstants.keyContextSize,
            defaultValue: AppConstants.defaultContextSize,
          ) ??
          AppConstants.defaultContextSize;

      final finalContextSize =
          isLiteRt ? contextSize.clamp(512, 4096) : contextSize;

      final lastLoadedContext =
          _hive.getSetting<int>('last_loaded_context_size') ?? 0;
      final contextChanged = isLiteRt && lastLoadedContext != finalContextSize;

      final deviceTier = _getDeviceTier();
      final isTensorSoC = _getIsTensorSoC();

      // Phone cluster: GGUF layers spread across worker phones. This phone
      // then runs its share on the CPU.
      var clusterWorkers = 0;
      if (!isLiteRt && Get.isRegistered<ClusterService>()) {
        clusterWorkers = await Get.find<ClusterService>()
            .applyForNextLoad(modelPath, modelName: modelName);
      }


      // ── Pre-load memory gate (every text/LiteRT model) ──
      // llama.cpp keeps GGUF tensor types native (mmap, no weight-type
      // override anywhere in the load path) and LiteRT-LM loads its
      // own quantized bundle, so neither expands weights the way the
      // image path did. What neither had was a hard stop: a model
      // larger than free RAM loaded anyway and Android's LMK closed
      // this app and others. Estimate resident bytes (GGUF header:
      // weights + KV cache for the configured context + overhead;
      // LiteRT: file + reserve; vision projector added), compare
      // against measured available RAM after the unload above, and
      // refuse honestly instead. Cluster-split loads are exempt:
      // the weights are spread across phones and ClusterService
      // checks the whole cluster. Swap is never counted.
      if (clusterWorkers == 0) {
        final fileBytes = await _fileBytes(modelPath);
        final mmprojBytes =
            mmprojPath == null ? 0 : await _fileBytes(mmprojPath);
        final estimatedBytes = isLiteRt
            ? estimateLiteRtLoadBytes(fileBytes: fileBytes)
            : (ggufInfo?.estimateBytes(finalContextSize) ??
                    estimateTextGgufFallbackBytes(fileBytes: fileBytes)) +
                mmprojBytes;
        var availableBytes = 0;
        if (Get.isRegistered<DeviceInfoService>()) {
          final device = Get.find<DeviceInfoService>();
          await device.refreshMemoryInfo();
          availableBytes =
              (device.availableRamGB.value * 1024 * 1024 * 1024).round();
        }
        final gate = evaluateLoadGate(
          estimatedBytes: estimatedBytes,
          availableBytes: availableBytes,
        );
        print('[InferenceService] Load gate: estimated '
            '${gate.estimatedLabel}, available ${gate.availableLabel}, '
            'allowed=${gate.allowed}');
        if (!gate.allowed) {
          isModelLoaded.value = false;
          isLoadingModel.value = false;
          loadingModelName.value = '';
          modelLoadProgress.value = 0.0;
          Get.find<AppLogService>().error(
            'Local model load refused by memory gate',
            details: 'model=$requestedModelName, runtime=$runtime, '
                'estimated=${gate.estimatedLabel}, '
                'available=${gate.availableLabel}',
          );
          return 'ERROR: Not enough free memory for this model: it '
              'needs about ${gate.estimatedLabel} and only '
              '${gate.availableLabel} is free. Close other apps and '
              'try again, lower the context size in Settings, or '
              'choose a smaller model. Nothing was loaded.';
        }
      }

      var activeModelName = requestedModelName;
      // Mark this GPU session pending BEFORE the native load: only a
      // process death leaves the marker behind (a Dart failure clears
      // it below, a clean unload clears it in unloadModel()).
      final effectiveAllowGgufGpu = allowGgufGpu && clusterWorkers == 0;
      if (shouldTryLiteRtGpu || effectiveAllowGgufGpu) {
        await _markGpuPending(
          isLiteRt: isLiteRt,
          modelName: requestedModelName,
        );
      }
      var result = await _loadModelOnEngine(
        modelPath: modelPath,
        modelRuntime: modelRuntime,
        contextSize: finalContextSize,
        deviceTier: deviceTier,
        isTensorSoC: isTensorSoC,
        liteRtPerformanceMode: liteRtMode,
        forceLiteRtCpu: forceLiteRtCpu,
        clearLiteRtCache: contextChanged,
        tryLiteRtGpu: shouldTryLiteRtGpu,
        enableLiteRtVision: enableLiteRtVision,
        allowGgufGpu: effectiveAllowGgufGpu,
        mmprojPath: mmprojPath,
      );

      if (!result.success) {
        // The load failed in Dart, so the process lived: this is not a
        // crash — clear the pending marker set before the load.
        await _clearGpuPendingMarkers();
        isModelLoaded.value = false;
        isLoadingModel.value = false;
        loadingModelName.value = '';
        modelLoadProgress.value = 0.0;
        loadedModelName.value = '';
        loadedModelRuntime.value = '';
        loadedBackend.value = '';
        gpuName.value = '';
        gpuLayersUsed.value = 0;
        isGpuAccelerated.value = false;
        Get.find<AppLogService>().error(
          'Local model load failed',
          details:
              'model=$requestedModelName, runtime=$runtime, backend=${result.backend}, message=${result.message}',
        );
        return result.message;
      }

      // The load survived in Dart: if it landed on the CPU (Dart-side
      // fallback or CPU-safe), there is no live GPU session to protect.
      if (result.backend != 'gpu') {
        await _clearGpuPendingMarkers();
      }
      // Honest note for a crash-recovery load, surfaced through the
      // existing 'Model Loaded' toast by the caller.
      final fallbackNote = fellBackToCpu
          ? ' Note: the previous GPU session for this model ended '
              'unexpectedly, so this load used the CPU. Reload the model '
              'to try the GPU again.'
          : '';

      isModelLoaded.value = result.success;
      isLoadingModel.value = false;
      loadingModelName.value = '';
      modelLoadProgress.value = 1.0;
      loadedModelName.value = activeModelName;
      loadedModelRuntime.value = result.runtime;
      if (result.runtime == 'llama' || result.runtime == 'litert') {
        _sessionNativeRuntime = result.runtime;
      }
      loadedBackend.value = result.backend;
      gpuName.value = result.gpuName;
      gpuLayersUsed.value = result.gpuLayers;
      isGpuAccelerated.value = result.backend == 'gpu' || result.gpuLayers > 0;
      contextTokensUsed.value = 0;
      contextTokensTotal.value = finalContextSize;

      await _hive.setSetting(AppConstants.keyLocalModelPath, modelPath);
      await _hive.setSetting(
          AppConstants.keyLocalModelName, loadedModelName.value);
      await _hive.setSetting(
          AppConstants.keyLocalModelRuntime, loadedModelRuntime.value);
      await _hive.setSetting(
          AppConstants.keyLocalModelBackend, loadedBackend.value);

      if (isLiteRt) {
        await _hive.setSetting('last_loaded_context_size', finalContextSize);
      }

      if (clusterWorkers > 0) {
        final cluster = Get.find<ClusterService>();
        await cluster.refreshSplit(modelPath);
        return 'Model loaded across ${cluster.splitSummary ?? '${clusterWorkers + 1} phones'}.$fallbackNote';
      }
      return '${result.message}$fallbackNote';
    } catch (e) {
      // The load threw in Dart, so the process lived: not a crash.
      await _clearGpuPendingMarkers();
      isModelLoaded.value = false;
      isLoadingModel.value = false;
      loadingModelName.value = '';
      modelLoadProgress.value = 0.0;
      loadedBackend.value = '';
      Get.find<AppLogService>().error('Failed to load local model', details: e);
      return 'ERROR: Failed to load model — $e';
    }
  }

  Future<void> unloadModel({String source = 'unknown'}) async {
    // Silent until test #12: the unload that dropped the chat model left
    // no line in the log, so its caller could not be identified. Name
    // the caller (banner / chat-sheet / load) so the next one is.
    print('[InferenceService] unloadModel (source: $source)');
    // A clean unload means no crash: the GPU session ended deliberately.
    await _clearGpuPendingMarkers();
    final engine = _engine;
    _engine = null;
    if (Get.isRegistered<ClusterService>()) {
      Get.find<ClusterService>().clearSplit();
    }
    if (engine != null) {
      await stopGeneration();
      await engine.dispose();
    }
    isModelLoaded.value = false;
    isVisionLoaded.value = false;
    loadedModelName.value = '';
    loadingModelName.value = '';
    loadedModelRuntime.value = '';
    loadedBackend.value = '';
    gpuLayersUsed.value = 0;
    isGpuAccelerated.value = false;
    gpuName.value = '';
    contextTokensUsed.value = 0;
    contextTokensTotal.value = 0;
    _sessionNativeRuntime = '';
  }

  Future<String> generate({
    required String prompt,
    String? systemPrompt,
    List<Map<String, String>>? conversationHistory,
    String source = 'chat',
    String? imagePath,
    String? audioPath,
    int? maxTokens,
    List<String> stopSequences = const [],
    void Function(String token)? onToken,
  }) async {
    if (!supportsLocalInference || _engine == null || !isModelLoaded.value) {
      return 'ERROR: No model loaded. Go to Models tab to download and load one.';
    }

    // Phase 1: the engine rebuilds its prompt from this history on
    // every call (stateless), so budgeting it here is the choke point
    // for all local generations — chat, agent and server alike. Only
    // the last N turns and the last tool result reach the model.
    final budgetedHistory = conversationHistory == null
        ? null
        : ContextBuilder.budgetTurns(conversationHistory).turns;

    if (isGenerating.value) {
      // Wait for previous generation
      for (int i = 0; i < 10; i++) {
        await Future.delayed(const Duration(milliseconds: 500));
        if (!isGenerating.value) break;
      }
      if (isGenerating.value) {
        await stopGeneration();
        await Future.delayed(const Duration(milliseconds: 300));
      }
    }

    // Identifies this generation so a stopped one that finishes late can't
    // reset the state of the generation that replaced it.
    final generationId = ++_generationId;
    bool isCurrent() => generationId == _generationId;

    isGenerating.value = true;
    tokenCount.value = 0;
    tokensPerSecond.value = 0.0;
    generationSource.value = source;
    streamingText.value = '';

    final startTime = DateTime.now();
    DateTime? firstVisibleTokenAt;
    Timer? tokenFlushTimer;
    final tokenFlushBuffer = StringBuffer();

    void flushTokenBuffer() {
      if (tokenFlushBuffer.isEmpty) return;
      final text = tokenFlushBuffer.toString();
      tokenFlushBuffer.clear();
      onToken?.call(text);
    }

    final stopFilter = StopSequenceFilter(stopSequences);
    var stopSequenceHit = false;

    try {
      final temperature = _hive.getSetting<double>(
            AppConstants.keyTemperature,
            defaultValue: AppConstants.defaultTemperature,
          ) ??
          AppConstants.defaultTemperature;

      final settingMaxTokens = _hive.getSetting<int>(
            AppConstants.keyMaxTokens,
            defaultValue: AppConstants.defaultMaxTokens,
          ) ??
          AppConstants.defaultMaxTokens;
      var effectiveMaxTokens = (maxTokens != null && maxTokens > 0)
          ? (maxTokens < settingMaxTokens ? maxTokens : settingMaxTokens)
          : settingMaxTokens;
      // Never ask the native engine for more than the window has
      // left after the prompt: overflow crashed LiteRT natively
      // (2026-12-16 SIGSEGV) instead of erroring. Estimate is
      // chars/4 like ContextBuilder; keep a small reserve.
      final ctxTotal = contextTokensTotal.value;
      if (ctxTotal > 0) {
        var promptChars = prompt.length +
            (systemPrompt ?? AppConstants.systemPrompt).length;
        for (final turn in budgetedHistory ?? const <Map<String, String>>[]) {
          promptChars += (turn['content'] ?? '').length;
        }
        final remaining = ctxTotal -
            (promptChars / AppConstants.contextCharsPerToken).ceil() -
            64;
        if (remaining < effectiveMaxTokens) {
          effectiveMaxTokens = remaining < 32 ? 32 : remaining;
        }
      }

      // GPU-pending marker, strictly around the native call: a native
      // crash inside generate() is exactly the death this mechanism
      // detects. A caught Dart error means the process lived, so the
      // finally below clears the marker. Early returns above never
      // touch it.
      final generationOnGpu = isGpuAccelerated.value;
      if (generationOnGpu) {
        await _markGpuPending(
          isLiteRt: loadedModelRuntime.value == 'litert',
          modelName: loadedModelName.value,
        );
      }
      final String result;
      try {
        result = await _engine!.generate(
        prompt: prompt,
        conversationHistory: budgetedHistory,
        systemPrompt: systemPrompt ?? AppConstants.systemPrompt,
        modelName: loadedModelName.value,
        maxTokens: effectiveMaxTokens,
        temperature: temperature,
        imagePath: imagePath,
        audioPath: audioPath,
        source: source,
        onToken: (rawToken) {
          if (!isCurrent()) return;
          var token = rawToken;
          if (stopFilter.isActive) {
            token = stopFilter.add(rawToken);
            if (stopFilter.stopped && !stopSequenceHit) {
              stopSequenceHit = true;
              // Halt the engine directly: this is a normal finish, not a
              // user/server interruption, so stopCount must not change.
              unawaited(
                  _engine?.stop().catchError((_) {}) ?? Future<void>.value());
            }
            if (token.isEmpty) return;
          }
          firstVisibleTokenAt ??= DateTime.now();
          tokenCount.value++;
          streamingText.value += token;
          final speedStart = firstVisibleTokenAt ?? startTime;
          final elapsedSeconds =
              DateTime.now().difference(speedStart).inMilliseconds / 1000.0;
          if (elapsedSeconds > 0) {
            tokensPerSecond.value = tokenCount.value / elapsedSeconds;
          }
          if (loadedModelRuntime.value == 'litert') {
            tokenFlushBuffer.write(token);
            tokenFlushTimer ??= Timer(const Duration(milliseconds: 60), () {
              tokenFlushTimer = null;
              flushTokenBuffer();
            });
          } else {
            onToken?.call(token);
          }
        },
      );
      } finally {
        // The native call returned (or threw in Dart): the process
        // lived, so this generation was not a crash.
        if (generationOnGpu) await _clearGpuPendingMarkers();
      }
      tokenFlushTimer?.cancel();
      if (!isCurrent()) return result;
      if (stopFilter.isActive) {
        final tail = stopFilter.flush();
        if (tail.isNotEmpty) {
          streamingText.value += tail;
          tokenFlushBuffer.write(tail);
        }
      }
      flushTokenBuffer();
      final finalText = stopSequenceHit ? stopFilter.text : result;

      await refreshContextInfo();
      if (isCurrent()) {
        isGenerating.value = false;
        generationSource.value = '';
      }

      // Detect Tensor SoC + Gemma Q4_K_M corruption: model outputs only
      // special tokens and terminates immediately with empty result.
      if (result.trim().isEmpty &&
          tokenCount.value < 5 &&
          loadedModelName.value.toLowerCase().contains('gemma')) {
        final isTensor = _getIsTensorSoC();
        if (isTensor) {
          return 'This Gemma model is incompatible with your Pixel\'s Google Tensor chip. '
              'The Q4_K_M quantization format has a known bug on Tensor SoC that produces empty responses.\n\n'
              'Try one of these fixes:\n'
              '1. Download a Q4_0 or Q5_K_M version of the same model\n'
              '2. Use a different model (Qwen, Phi, or Llama-3)\n'
              '3. Switch to Cloud mode in Settings';
        }
      }

      return finalText;
    } catch (e) {
      tokenFlushTimer?.cancel();
      if (isCurrent()) {
        isGenerating.value = false;
        generationSource.value = '';
        streamingText.value = '';
        flushTokenBuffer();
      }
      Get.find<AppLogService>().error('Local generation failed', details: e);
      return 'ERROR: $e';
    }
  }

  Future<void> stopGeneration() async {
    _generationId++;
    _stopCount++;
    isGenerating.value = false;
    tokenCount.value = 0;
    generationSource.value = '';
    streamingText.value = '';
    final engine = _engine;
    if (engine != null) {
      unawaited(engine.stop().timeout(const Duration(seconds: 1)).catchError(
            (_) {},
          ));
    }
  }

  /// Reset the native conversation context. Call this whenever the user
  /// switches to a different chat session so old context doesn't leak.
  Future<void> resetConversation() async {
    final engine = _engine;
    if (engine != null) {
      await engine.resetConversation();
    }
  }

  Future<void> refreshContextInfo() async {
    if (!supportsLocalInference || _engine == null || !isModelLoaded.value) {
      return;
    }

    final info = await _engine!.getContextInfo();
    if (info == null) return;

    contextTokensUsed.value = info.tokensUsed;
    contextTokensTotal.value = info.contextSize;
  }

  String _getDeviceTier() {
    try {
      final device = Get.find<DeviceInfoService>();
      return device.deviceTier.value;
    } catch (_) {
      return 'mid';
    }
  }

  bool _getIsTensorSoC() {
    try {
      final device = Get.find<DeviceInfoService>();
      return device.isTensorSoC.value;
    } catch (_) {
      return false;
    }
  }

  Future<platform.LoadResult> _loadModelOnEngine({
    required String modelPath,
    required String? modelRuntime,
    required int contextSize,
    required String deviceTier,
    bool isTensorSoC = false,
    required String liteRtPerformanceMode,
    required bool forceLiteRtCpu,
    required bool clearLiteRtCache,
    required bool tryLiteRtGpu,
    required bool enableLiteRtVision,
    bool allowGgufGpu = false,
    String? mmprojPath,
  }) async {
    // Auto fast: if a GPU load fails in Dart, retry this load on the CPU.
    // Nothing is remembered — the next load tries the GPU again.
    // This is NOT the Qwen fix: a GGUF model that crashes in the native
    // Vulkan code (first GPU generation) loads fine and dies later, so
    // no Dart retry can catch it — the restart-detection marker in
    // loadModel()/generate() is the Qwen fix. This retry only covers a
    // load that itself throws (or reports failure) in Dart.
    final fallbackToCpu =
        (tryLiteRtGpu || allowGgufGpu) &&
        liteRtPerformanceMode == 'auto_fast';
    Future<platform.LoadResult> loadOnCpu() {
      modelLoadProgress.value = 0.0;
      return _engine!.loadModel(
        modelPath: modelPath,
        modelRuntime: modelRuntime,
        contextSize: contextSize,
        deviceTier: deviceTier,
        isTensorSoC: isTensorSoC,
        liteRtPerformanceMode: liteRtPerformanceMode,
        forceLiteRtCpu: true,
        clearLiteRtCache: true,
        enableLiteRtVision: enableLiteRtVision,
        // GGUF: a CPU retry must not re-attempt the GPU (the engine
        // defaults allowGgufGpu to true). LiteRT ignores this flag.
        allowGgufGpu: false,
        onProgress: (p) => modelLoadProgress.value = _normalizeProgress(p),
      );
    }

    try {
      final result = await _engine!.loadModel(
        modelPath: modelPath,
        modelRuntime: modelRuntime,
        contextSize: contextSize,
        deviceTier: deviceTier,
        isTensorSoC: isTensorSoC,
        liteRtPerformanceMode: liteRtPerformanceMode,
        forceLiteRtCpu: forceLiteRtCpu,
        clearLiteRtCache: clearLiteRtCache,
        enableLiteRtVision: enableLiteRtVision,
        allowGgufGpu: allowGgufGpu,
        mmprojPath: mmprojPath,
        onProgress: (p) => modelLoadProgress.value = _normalizeProgress(p),
      );
      if (result.success || !fallbackToCpu) return result;
      return await loadOnCpu();
    } catch (e) {
      if (fallbackToCpu) {
        try {
          return await loadOnCpu();
        } catch (cpuError) {
          return platform.LoadResult(
            success: false,
            message: 'ERROR: Failed to load model - $cpuError',
          );
        }
      }
      return platform.LoadResult(
        success: false,
        message: 'ERROR: Failed to load model - $e',
      );
    }
  }

  Future<int> _fileBytes(String path) async {
    try {
      return await platform.fileLength(path);
    } catch (_) {
      return 0;
    }
  }

  double _normalizeProgress(double progress) {
    if (progress.isNaN || progress.isInfinite) return 0.0;
    final normalized = progress > 1 ? progress / 100 : progress;
    return normalized.clamp(0.0, 1.0).toDouble();
  }

  String _runtimeFor(String modelPath, String? modelRuntime) {
    final runtime = modelRuntime?.toLowerCase();
    if (runtime == 'litert' || runtime == 'llama') return runtime!;
    return modelPath.toLowerCase().endsWith('.litertlm') ? 'litert' : 'llama';
  }
}
