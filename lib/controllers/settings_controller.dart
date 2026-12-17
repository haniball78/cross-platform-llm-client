import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import '../core/constants.dart';
import '../core/haptics.dart';
import '../core/l10n.dart';
import '../core/ui.dart';
import '../services/hive_service.dart';
import '../services/cli_tools.dart';
import '../services/app_log_service.dart';
import '../services/local_image_service.dart';
import '../services/image_generation_preset.dart';
import '../ffi/sd_ffi_bindings.dart';
import 'package:sd_flutter_android/sd_flutter_android.dart';

class SettingsController extends GetxController {
  final HiveService _hive = Get.find<HiveService>();

  // Observable settings
  final themeMode = ThemeMode.system.obs;
  final inferenceMode = 'local'.obs; // 'local' or 'cloud'
  // Phase 4 slice 6 — spaces are opt-in and off by default. The stored
  // last space is never cleared, only ignored while this is false.
  final spacesEnabled = false.obs;
  final cloudProvider = 'openrouter'.obs;
  final openaiKey = ''.obs;
  final anthropicKey = ''.obs;
  final googleKey = ''.obs;
  final kimiKey = ''.obs;
  final stabilityKey = ''.obs;
  final nvidiaKey = ''.obs;
  final openRouterKey = ''.obs;
  final deepSeekKey = ''.obs;
  final groqKey = ''.obs;
  // t28g — opencode's OWN API key (opencode.ai/zen): the value
  // that used to sit in the Groq slot was this key all along.
  final opencodeKey = ''.obs;
  final cerebrasKey = ''.obs;
  final mistralKey = ''.obs;
  final customCloudName = 'Custom API'.obs;
  final customCloudBaseUrl = ''.obs;
  final customCloudKey = ''.obs;
  final customCloudProfiles = <Map<String, String>>[].obs;
  final customCloudProfileIndex = (-1).obs;
  final openaiModel = 'gpt-5.2'.obs;
  final anthropicModel = 'claude-sonnet-4-6'.obs;
  final googleModel = 'gemini-2.5-flash'.obs;
  final kimiModel = 'kimi-k2.6'.obs;
  final stabilityModel = 'sd3.5-flash'.obs;
  final nvidiaModel = 'meta/llama-3.1-8b-instruct'.obs;
  final openRouterModel = 'openai/gpt-4o-mini'.obs;
  final deepSeekModel = 'deepseek-v4-flash'.obs;
  final groqModel = 'openai/gpt-oss-120b'.obs;
  final cerebrasModel = 'gpt-oss-120b'.obs;
  final mistralModel = 'mistral-small-latest'.obs;
  final customCloudModel = ''.obs;
  final globalSystemPrompt = AppConstants.systemPrompt.obs;
  final nvidiaModels = <String>[].obs;
  final isLoadingNvidiaModels = false.obs;
  final temperature = 0.1.obs;
  final maxTokens = 512.obs;
  final contextSize = 2048.obs;
  final liteRtPerformanceMode = AppConstants.defaultLiteRtPerformanceMode.obs;

  final imageSteps = AppConstants.defaultImageSteps.obs;
  final imageGenForceCpu = AppConstants.defaultImageGenForceCpu.obs;
  final imageGenBackend = Backend.cpu.obs;
  final imageGpuVendor = 'detecting'.obs;
  final imageGenGpuGuardMb = AppConstants.defaultImageGenGpuGuardMb.obs;
  final imageGenSize = AppConstants.defaultImageGenSize.obs;
  final imageGenWidth = AppConstants.defaultImageGenWidth.obs;
  final imageGenHeight = AppConstants.defaultImageGenHeight.obs;
  final imageGenCfg = AppConstants.defaultImageGenCfg.obs;
  final imageNegativePrompt = AppConstants.defaultImageNegativePrompt.obs;
  final imageSampleMethod = SampleMethod.dpmpp2m.obs;
  final imageSchedule = Schedule.karras.obs;
  final imageGenPresetModel = ''.obs;

  /// Bumped after every persisted image-settings edit. The chat
  /// chip resolves effective settings from Hive (non-reactive), so
  /// this guarantees a rebuild once an edit's record has landed —
  /// without it the stepper display lagged one edit behind
  /// (device-proven 2026-12-13).
  final imageSettingsRevision = 0.obs;

  /// Plain reason the last backend tap could not do what it asked
  /// (e.g. no GPU backend on this device). Shown under the selector
  /// instead of silently staying on CPU.
  final imageBackendNote = ''.obs;
  // Image-improvement toggles: light default ON, heavy default OFF.
  final imageImproveNegativePrompt =
      AppConstants.defaultImageImproveNegativePrompt.obs;
  final imageImprovePresetQuality =
      AppConstants.defaultImageImprovePresetQuality.obs;
  final imageImproveLargeDimensions =
      AppConstants.defaultImageImproveLargeDimensions.obs;
  final imageImproveMoreSteps =
      AppConstants.defaultImageImproveMoreSteps.obs;
  // Face-fix user settings: never overwritten by a model preset.
  final imageFaceFixEnabled = AppConstants.defaultImageFaceFixEnabled.obs;
  final imageFaceFixStrength = AppConstants.defaultImageFaceFixStrength.obs;
  final imageFaceFixMargin = AppConstants.defaultImageFaceFixMargin.obs;
  final fontScale = AppConstants.defaultFontScale.obs;
  final hapticsEnabled = true.obs;
  final appVersion = ''.obs;

  // Persistent text controllers for settings fields
  final openaiKeyController = TextEditingController();
  final anthropicKeyController = TextEditingController();
  final googleKeyController = TextEditingController();
  final kimiKeyController = TextEditingController();
  final stabilityKeyController = TextEditingController();
  final nvidiaKeyController = TextEditingController();
  final openRouterKeyController = TextEditingController();
  final deepSeekKeyController = TextEditingController();
  final groqKeyController = TextEditingController();
  final opencodeKeyController = TextEditingController();
  final cerebrasKeyController = TextEditingController();
  final mistralKeyController = TextEditingController();
  final customCloudNameController = TextEditingController();
  final customCloudBaseUrlController = TextEditingController();
  final customCloudKeyController = TextEditingController();
  final globalSystemPromptController = TextEditingController();
  final imageNegativePromptController = TextEditingController();

  /// Strings that end a local model's reply (one per line in Settings).
  final stopSequences = <String>[].obs;
  final stopSequencesController = TextEditingController();

  final openaiModelController = TextEditingController();
  final anthropicModelController = TextEditingController();
  final googleModelController = TextEditingController();
  final kimiModelController = TextEditingController();
  final stabilityModelController = TextEditingController();
  final nvidiaModelController = TextEditingController();
  final openRouterModelController = TextEditingController();
  final deepSeekModelController = TextEditingController();
  final groqModelController = TextEditingController();
  final cerebrasModelController = TextEditingController();
  final mistralModelController = TextEditingController();
  final customCloudModelController = TextEditingController();

  Timer? _apiKeyDebounceTimer;
  Timer? _modelDebounceTimer;

  @override
  void onInit() {
    super.onInit();
    _loadSettings();
    unawaited(_loadAppVersion());
  }

  Future<void> _loadAppVersion() async {
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      appVersion.value = packageInfo.version;
    } catch (_) {
      appVersion.value = '';
    }
  }

  @override
  void onClose() {
    openaiKeyController.dispose();
    anthropicKeyController.dispose();
    googleKeyController.dispose();
    kimiKeyController.dispose();
    stabilityKeyController.dispose();
    nvidiaKeyController.dispose();
    openRouterKeyController.dispose();
    deepSeekKeyController.dispose();
    groqKeyController.dispose();
    opencodeKeyController.dispose();
    cerebrasKeyController.dispose();
    mistralKeyController.dispose();
    customCloudNameController.dispose();
    customCloudBaseUrlController.dispose();
    customCloudKeyController.dispose();
    globalSystemPromptController.dispose();
    imageNegativePromptController.dispose();
    stopSequencesController.dispose();
    openaiModelController.dispose();
    anthropicModelController.dispose();
    googleModelController.dispose();
    kimiModelController.dispose();
    stabilityModelController.dispose();
    nvidiaModelController.dispose();
    openRouterModelController.dispose();
    deepSeekModelController.dispose();
    groqModelController.dispose();
    cerebrasModelController.dispose();
    mistralModelController.dispose();
    customCloudModelController.dispose();
    _apiKeyDebounceTimer?.cancel();
    _modelDebounceTimer?.cancel();
    super.onClose();
  }

  void _loadSettings() {
    final savedTheme = _hive.getSetting<String>('theme_mode');
    themeMode.value = _themeModeFromString(savedTheme);
    spacesEnabled.value = _hive.getSetting<bool>(
          AppConstants.keySpacesEnabled,
          defaultValue: false,
        ) ??
        false;
    inferenceMode.value = _hive.getSetting(AppConstants.keyInferenceMode,
            defaultValue: 'local') ??
        'local';
    cloudProvider.value = _hive.getSetting(AppConstants.keyCloudProvider,
            defaultValue: 'openrouter') ??
        'openrouter';
    openaiKey.value = _hive.getSetting(AppConstants.keyOpenaiKey) ?? '';
    anthropicKey.value = _hive.getSetting(AppConstants.keyAnthropicKey) ?? '';
    googleKey.value = _hive.getSetting(AppConstants.keyGoogleKey) ?? '';
    kimiKey.value = _hive.getSetting(AppConstants.keyKimiKey) ?? '';
    stabilityKey.value = _hive.getSetting(AppConstants.keyStabilityKey) ?? '';
    nvidiaKey.value = _hive.getSetting(AppConstants.keyNvidiaKey) ?? '';
    openRouterKey.value = _hive.getSetting(AppConstants.keyOpenRouterKey) ?? '';
    deepSeekKey.value = _hive.getSetting(AppConstants.keyDeepSeekKey) ?? '';
    groqKey.value = _hive.getSetting(AppConstants.keyGroqKey) ?? '';
    opencodeKey.value = _hive.getSetting(AppConstants.keyOpencodeKey) ?? '';
    cerebrasKey.value = _hive.getSetting(AppConstants.keyCerebrasKey) ?? '';
    mistralKey.value = _hive.getSetting(AppConstants.keyMistralKey) ?? '';
    customCloudName.value = _hive.getSetting(AppConstants.keyCustomCloudName,
            defaultValue: 'Custom API') ??
        'Custom API';
    customCloudBaseUrl.value =
        _hive.getSetting(AppConstants.keyCustomCloudBaseUrl) ?? '';
    customCloudKey.value =
        _hive.getSetting(AppConstants.keyCustomCloudKey) ?? '';
    openaiModel.value = _hive.getSetting(AppConstants.keyOpenaiModel,
            defaultValue: 'gpt-5.2') ??
        'gpt-5.2';
    anthropicModel.value = _hive.getSetting(AppConstants.keyAnthropicModel,
            defaultValue: 'claude-sonnet-4-6') ??
        'claude-sonnet-4-6';
    googleModel.value = _hive.getSetting(AppConstants.keyGoogleModel,
            defaultValue: 'gemini-2.5-flash') ??
        'gemini-2.5-flash';
    kimiModel.value = _hive.getSetting(AppConstants.keyKimiModel,
            defaultValue: 'kimi-k2.6') ??
        'kimi-k2.6';
    stabilityModel.value = _hive.getSetting(AppConstants.keyStabilityModel,
            defaultValue: 'sd3.5-flash') ??
        'sd3.5-flash';
    nvidiaModel.value = _hive.getSetting(AppConstants.keyNvidiaModel,
            defaultValue: 'meta/llama-3.1-8b-instruct') ??
        'meta/llama-3.1-8b-instruct';
    openRouterModel.value = _hive.getSetting(AppConstants.keyOpenRouterModel,
            defaultValue: 'openai/gpt-4o-mini') ??
        'openai/gpt-4o-mini';
    deepSeekModel.value = _hive.getSetting(AppConstants.keyDeepSeekModel,
            defaultValue: 'deepseek-v4-flash') ??
        'deepseek-v4-flash';
    groqModel.value = _hive.getSetting(AppConstants.keyGroqModel,
            defaultValue: 'openai/gpt-oss-120b') ??
        'openai/gpt-oss-120b';
    cerebrasModel.value = _hive.getSetting(AppConstants.keyCerebrasModel,
            defaultValue: 'gpt-oss-120b') ??
        'gpt-oss-120b';
    mistralModel.value = _hive.getSetting(AppConstants.keyMistralModel,
            defaultValue: 'mistral-small-latest') ??
        'mistral-small-latest';
    customCloudModel.value =
        _hive.getSetting(AppConstants.keyCustomCloudModel) ?? '';
    _loadCustomCloudProfiles();
    globalSystemPrompt.value = _hive.getSetting(
            AppConstants.keyGlobalSystemPrompt,
            defaultValue: AppConstants.systemPrompt) ??
        AppConstants.systemPrompt;
    temperature.value = _hive.getSetting(AppConstants.keyTemperature,
            defaultValue: AppConstants.defaultTemperature) ??
        AppConstants.defaultTemperature;
    maxTokens.value = _hive.getSetting(AppConstants.keyMaxTokens,
            defaultValue: AppConstants.defaultMaxTokens) ??
        AppConstants.defaultMaxTokens;
    contextSize.value = _hive.getSetting(AppConstants.keyContextSize,
            defaultValue: AppConstants.defaultContextSize) ??
        AppConstants.defaultContextSize;
    liteRtPerformanceMode.value = _hive.getSetting(
          AppConstants.keyLiteRtPerformanceMode,
          defaultValue: AppConstants.defaultLiteRtPerformanceMode,
        ) ??
        AppConstants.defaultLiteRtPerformanceMode;
    imageSteps.value = (_hive.getSetting(AppConstants.keyImageSteps,
                defaultValue: AppConstants.defaultImageSteps) ??
            AppConstants.defaultImageSteps)
        .clamp(1, AppConstants.maxImageSteps)
        .toInt();
    imageGenForceCpu.value = _hive.getSetting(AppConstants.keyImageGenForceCpu,
            defaultValue: AppConstants.defaultImageGenForceCpu) ??
        AppConstants.defaultImageGenForceCpu;
    imageGenGpuGuardMb.value = _hive.getSetting(
            AppConstants.keyImageGenGpuGuardMb,
            defaultValue: AppConstants.defaultImageGenGpuGuardMb) ??
        AppConstants.defaultImageGenGpuGuardMb;
    imageGenSize.value = _hive.getSetting(AppConstants.keyImageGenSize,
            defaultValue: AppConstants.defaultImageGenSize) ??
        AppConstants.defaultImageGenSize;
    imageGenWidth.value = _hive.getSetting(AppConstants.keyImageGenWidth,
            defaultValue: AppConstants.defaultImageGenWidth) ??
        AppConstants.defaultImageGenWidth;
    imageGenHeight.value = _hive.getSetting(AppConstants.keyImageGenHeight,
            defaultValue: AppConstants.defaultImageGenHeight) ??
        AppConstants.defaultImageGenHeight;
    imageGenCfg.value = (_hive.getSetting(AppConstants.keyImageGenCfg,
                defaultValue: AppConstants.defaultImageGenCfg) ??
            AppConstants.defaultImageGenCfg)
        .clamp(1.0, 12.0)
        .toDouble();
    imageNegativePrompt.value = _hive.getSetting(
            AppConstants.keyImageNegativePrompt,
            defaultValue: AppConstants.defaultImageNegativePrompt) ??
        AppConstants.defaultImageNegativePrompt;
    imageSampleMethod.value = parseImageSampleMethod(
        _hive.getSetting<String>(AppConstants.keyImageSampleMethod));
    imageSchedule.value = parseImageSchedule(
        _hive.getSetting<String>(AppConstants.keyImageSchedule));
    imageGenPresetModel.value =
        _hive.getSetting<String>(AppConstants.keyImageGenPresetModel) ?? '';
    // Improvement-toggle migration (once): existing users get
    // heavy OFF — face fix included, even if it was ON — and light
    // ON. Strength/margin below keep their saved values.
    final improvementWrites = ImageImprovementToggles.migrationWrites(
      migrated:
          _hive.getSetting<bool>(AppConstants.keyImageImprovementsMigrated) ??
              false,
    );
    for (final write in improvementWrites.entries) {
      _hive.setSetting(write.key, write.value);
    }
    // Just migrated: the defaults ARE the state, whatever the
    // un-awaited writes above have landed so far.
    final toggles = improvementWrites.isNotEmpty
        ? const ImageImprovementToggles()
        : ImageImprovementToggles.fromStored(
            migrated: true,
      negativePrompt:
          _hive.getSetting<bool>(AppConstants.keyImageImproveNegativePrompt),
      presetQuality:
          _hive.getSetting<bool>(AppConstants.keyImageImprovePresetQuality),
      faceFix: _hive.getSetting<bool>(AppConstants.keyImageFaceFixEnabled),
      largeDimensions: _hive
          .getSetting<bool>(AppConstants.keyImageImproveLargeDimensions),
      moreSteps:
          _hive.getSetting<bool>(AppConstants.keyImageImproveMoreSteps),
    );
    imageImproveNegativePrompt.value = toggles.negativePrompt;
    imageImprovePresetQuality.value = toggles.presetQuality;
    imageImproveLargeDimensions.value = toggles.largeDimensions;
    imageImproveMoreSteps.value = toggles.moreSteps;
    imageFaceFixEnabled.value = toggles.faceFix;
    imageFaceFixStrength.value = (_hive.getSetting<double>(
                AppConstants.keyImageFaceFixStrength,
                defaultValue: AppConstants.defaultImageFaceFixStrength) ??
            AppConstants.defaultImageFaceFixStrength)
        .clamp(AppConstants.minImageFaceFixStrength,
            AppConstants.maxImageFaceFixStrength)
        .toDouble();
    imageFaceFixMargin.value = (_hive.getSetting<double>(
                AppConstants.keyImageFaceFixMargin,
                defaultValue: AppConstants.defaultImageFaceFixMargin) ??
            AppConstants.defaultImageFaceFixMargin)
        .clamp(AppConstants.minImageFaceFixMargin,
            AppConstants.maxImageFaceFixMargin)
        .toDouble();
    final savedImageBackend = _hive.getSetting<int>(
        AppConstants.keyImageGenBackend,
        defaultValue: Backend.cpu.index);
    if (savedImageBackend != null &&
        savedImageBackend >= 0 &&
        savedImageBackend < Backend.values.length &&
        !imageGenForceCpu.value) {
      imageGenBackend.value = Backend.values[savedImageBackend];
    } else {
      imageGenBackend.value = Backend.cpu;
    }
    _detectImageGpu();
    fontScale.value = _hive.getSetting(AppConstants.keyFontScale,
            defaultValue: AppConstants.defaultFontScale) ??
        AppConstants.defaultFontScale;
    hapticsEnabled.value = _hive.getSetting<bool>(
            AppConstants.keyHapticsEnabled,
            defaultValue: true) ??
        true;
    Haptics.enabled = hapticsEnabled.value;
    final savedLocale = _hive.getSetting<String>('app_locale');
    if (savedLocale != null && L10n.supported.containsKey(savedLocale)) {
      L10n.code.value = savedLocale;
    }

    // Sync controllers with loaded values
    openaiKeyController.text = openaiKey.value;
    anthropicKeyController.text = anthropicKey.value;
    googleKeyController.text = googleKey.value;
    kimiKeyController.text = kimiKey.value;
    stabilityKeyController.text = stabilityKey.value;
    nvidiaKeyController.text = nvidiaKey.value;
    openRouterKeyController.text = openRouterKey.value;
    deepSeekKeyController.text = deepSeekKey.value;
    groqKeyController.text = groqKey.value;
    opencodeKeyController.text = opencodeKey.value;
    cerebrasKeyController.text = cerebrasKey.value;
    mistralKeyController.text = mistralKey.value;
    customCloudNameController.text = customCloudName.value;
    customCloudBaseUrlController.text = customCloudBaseUrl.value;
    customCloudKeyController.text = customCloudKey.value;
    globalSystemPromptController.text = globalSystemPrompt.value;
    imageNegativePromptController.text = imageNegativePrompt.value;
    stopSequences.value = (_hive.getSetting<List>(AppConstants.keyStopSequences,
                defaultValue: const []) ??
            const [])
        .whereType<String>()
        .toList();
    stopSequencesController.text = stopSequences.join('\n');

    openaiModelController.text = openaiModel.value;
    anthropicModelController.text = anthropicModel.value;
    googleModelController.text = googleModel.value;
    kimiModelController.text = kimiModel.value;
    stabilityModelController.text = stabilityModel.value;
    nvidiaModelController.text = nvidiaModel.value;
    openRouterModelController.text = openRouterModel.value;
    deepSeekModelController.text = deepSeekModel.value;
    groqModelController.text = groqModel.value;
    cerebrasModelController.text = cerebrasModel.value;
    mistralModelController.text = mistralModel.value;
    customCloudModelController.text = customCloudModel.value;
    // t28g migration (one-time, unawaited): the key in the Groq
    // slot was opencode's own key — move it to the opencode slot.
    unawaited(_migrateOpencodeKey());
  }

  /// One-time migration (t28g): the key saved in the Groq slot was
  /// actually opencode's own key (the user confirmed 2026-12-10).
  /// When the opencode slot is empty and the Groq slot holds a
  /// value, the value moves to the opencode slot and the Groq slot
  /// is cleared; the migrated flag is set either way so it never
  /// runs twice. The value is only ever moved in memory and Hive —
  /// never printed, never logged, never sent anywhere here.
  Future<void> _migrateOpencodeKey() async {
    final migrated = _hive.getSetting<bool>(
          AppConstants.keyOpencodeKeyMigrated,
          defaultValue: false,
        ) ??
        false;
    if (migrated) return;
    final moved = CliTools.migrateOpencodeKey(
      opencodeKey: opencodeKey.value,
      groqKey: groqKey.value,
    );
    if (moved.opencodeKey != opencodeKey.value ||
        moved.groqKey != groqKey.value) {
      await _hive.setSetting(AppConstants.keyOpencodeKey, moved.opencodeKey);
      await _hive.setSetting(AppConstants.keyGroqKey, moved.groqKey);
      opencodeKey.value = moved.opencodeKey;
      opencodeKeyController.text = moved.opencodeKey;
      groqKey.value = moved.groqKey;
      groqKeyController.text = moved.groqKey;
    }
    await _hive.setSetting(AppConstants.keyOpencodeKeyMigrated, true);
  }

  TextEditingController apiKeyControllerFor(String provider) {
    switch (provider) {
      case 'anthropic':
        return anthropicKeyController;
      case 'google':
        return googleKeyController;
      case 'kimi':
        return kimiKeyController;
      case 'stability':
        return stabilityKeyController;
      case 'nvidia':
        return nvidiaKeyController;
      case 'openrouter':
        return openRouterKeyController;
      case 'deepseek':
        return deepSeekKeyController;
      case 'groq':
        return groqKeyController;
      case 'cerebras':
        return cerebrasKeyController;
      case 'mistral':
        return mistralKeyController;
      case 'custom':
        return customCloudKeyController;
      default:
        return openaiKeyController;
    }
  }

  TextEditingController modelControllerFor(String provider) {
    switch (provider) {
      case 'anthropic':
        return anthropicModelController;
      case 'google':
        return googleModelController;
      case 'kimi':
        return kimiModelController;
      case 'stability':
        return stabilityModelController;
      case 'nvidia':
        return nvidiaModelController;
      case 'openrouter':
        return openRouterModelController;
      case 'deepseek':
        return deepSeekModelController;
      case 'groq':
        return groqModelController;
      case 'cerebras':
        return cerebrasModelController;
      case 'mistral':
        return mistralModelController;
      case 'custom':
        return customCloudModelController;
      default:
        return openaiModelController;
    }
  }

  String get selectedCloudModelName {
    switch (cloudProvider.value) {
      case 'anthropic':
        return anthropicModel.value;
      case 'google':
        return googleModel.value;
      case 'kimi':
        return kimiModel.value;
      case 'stability':
        return stabilityModel.value;
      case 'nvidia':
        return nvidiaModel.value;
      case 'openrouter':
        return openRouterModel.value;
      case 'deepseek':
        return deepSeekModel.value;
      case 'groq':
        return groqModel.value;
      case 'cerebras':
        return cerebrasModel.value;
      case 'mistral':
        return mistralModel.value;
      case 'custom':
        return customCloudModel.value;
      default:
        return openaiModel.value;
    }
  }

  Future<void> setInferenceMode(String mode) async {
    inferenceMode.value = mode;
    await _hive.setSetting(AppConstants.keyInferenceMode, mode);
  }

  Future<void> setCloudProvider(String provider) async {
    cloudProvider.value = provider;
    await _hive.setSetting(AppConstants.keyCloudProvider, provider);
  }

  Future<void> setApiKey(String provider, String key) async {
    final trimmed = key.trim();
    switch (provider) {
      case 'openai':
        openaiKey.value = trimmed;
        openaiKeyController.text = trimmed;
        await _hive.setSetting(AppConstants.keyOpenaiKey, trimmed);
        break;
      case 'anthropic':
        anthropicKey.value = trimmed;
        anthropicKeyController.text = trimmed;
        await _hive.setSetting(AppConstants.keyAnthropicKey, trimmed);
        break;
      case 'google':
        googleKey.value = trimmed;
        googleKeyController.text = trimmed;
        await _hive.setSetting(AppConstants.keyGoogleKey, trimmed);
        break;
      case 'kimi':
        kimiKey.value = trimmed;
        kimiKeyController.text = trimmed;
        await _hive.setSetting(AppConstants.keyKimiKey, trimmed);
        break;
      case 'stability':
        stabilityKey.value = trimmed;
        stabilityKeyController.text = trimmed;
        await _hive.setSetting(AppConstants.keyStabilityKey, trimmed);
        break;
      case 'nvidia':
        nvidiaKey.value = trimmed;
        nvidiaKeyController.text = trimmed;
        await _hive.setSetting(AppConstants.keyNvidiaKey, trimmed);
        await refreshNvidiaModels();
        break;
      case 'openrouter':
        openRouterKey.value = trimmed;
        openRouterKeyController.text = trimmed;
        await _hive.setSetting(AppConstants.keyOpenRouterKey, trimmed);
        break;
      case 'deepseek':
        deepSeekKey.value = trimmed;
        deepSeekKeyController.text = trimmed;
        await _hive.setSetting(AppConstants.keyDeepSeekKey, trimmed);
        break;
      case 'groq':
        groqKey.value = trimmed;
        groqKeyController.text = trimmed;
        await _hive.setSetting(AppConstants.keyGroqKey, trimmed);
        break;
      case 'opencode':
        // t28g — opencode's OWN key (opencode.ai/zen), saved from
        // the CLI tools page. It is opencode's primary key; the
        // Groq key stays a separate, optional slot.
        opencodeKey.value = trimmed;
        opencodeKeyController.text = trimmed;
        await _hive.setSetting(AppConstants.keyOpencodeKey, trimmed);
        break;
      case 'cerebras':
        cerebrasKey.value = trimmed;
        cerebrasKeyController.text = trimmed;
        await _hive.setSetting(AppConstants.keyCerebrasKey, trimmed);
        break;
      case 'mistral':
        mistralKey.value = trimmed;
        mistralKeyController.text = trimmed;
        await _hive.setSetting(AppConstants.keyMistralKey, trimmed);
        break;
      case 'custom':
        customCloudKey.value = trimmed;
        customCloudKeyController.text = trimmed;
        await _hive.setSetting(AppConstants.keyCustomCloudKey, trimmed);
        break;
    }
  }

  void debouncedSetApiKey(String provider, String key) {
    _apiKeyDebounceTimer?.cancel();
    _apiKeyDebounceTimer = Timer(const Duration(milliseconds: 800), () {
      setApiKey(provider, key);
    });
  }

  /// Backup keys for one CLI provider ('groq' | 'anthropic' |
  /// 'google'), in try order after the primary: when the primary
  /// key's usage is exhausted the agent retries the same task with
  /// the next saved key. Stored as a Hive list under the provider's
  /// backup key — never logged, never sent anywhere except as a
  /// one-command env var, exactly like the primary.
  List<String> backupKeysFor(String provider) {
    final hiveKey = _backupHiveKey(provider);
    if (hiveKey == null) return const [];
    final raw = _hive.getSetting<List>(hiveKey);
    if (raw == null) return const [];
    return raw
        .whereType<String>()
        .map((k) => k.trim())
        .where((k) => k.isNotEmpty)
        .toList();
  }

  Future<void> setBackupKeysFor(String provider, List<String> keys) async {
    final hiveKey = _backupHiveKey(provider);
    if (hiveKey == null) return;
    final clean = keys.map((k) => k.trim()).where((k) => k.isNotEmpty).toList();
    await _hive.setSetting(hiveKey, clean);
  }

  String? _backupHiveKey(String provider) => switch (provider) {
        'groq' => AppConstants.keyGroqKeyBackups,
        'anthropic' => AppConstants.keyAnthropicKeyBackups,
        'google' => AppConstants.keyGoogleKeyBackups,
        _ => null,
      };

  /// The primary key already saved for [provider] ('groq' |
  /// 'anthropic' | 'google' | ...), or '' when none is saved.
  /// Used to prefill opencode's extra-provider rows, so a key the
  /// user already entered (e.g. the Google key for agy) does not
  /// have to be typed again.
  String savedKeyForProvider(String provider) => switch (provider) {
        'openai' => openaiKey.value,
        'anthropic' => anthropicKey.value,
        'google' => googleKey.value,
        'kimi' => kimiKey.value,
        'deepseek' => deepSeekKey.value,
        'groq' => groqKey.value,
        'cerebras' => cerebrasKey.value,
        'mistral' => mistralKey.value,
        'openrouter' => openRouterKey.value,
        _ => '',
      };

  /// Extra providers opencode may use besides its own key: each entry is
  /// a provider id plus the key opencode sees for it (as an env
  /// var on every opencode run). Stored as a Hive list of maps
  /// under [AppConstants.keyOpencodeExtraProviders] — one row per
  /// provider, first row wins on duplicates, empty keys dropped.
  List<({String provider, String key})> opencodeExtraProviders() {
    final raw = _hive.getSetting<List>(AppConstants.keyOpencodeExtraProviders);
    if (raw == null) return const [];
    final seen = <String>{};
    final out = <({String provider, String key})>[];
    for (final entry in raw.whereType<Map>()) {
      final provider = '${entry['provider'] ?? ''}'.trim();
      final key = '${entry['key'] ?? ''}'.trim();
      if (provider.isEmpty || key.isEmpty || !seen.add(provider)) {
        continue;
      }
      out.add((provider: provider, key: key));
    }
    return out;
  }

  Future<void> setOpencodeExtraProviders(
      List<({String provider, String key})> extras) async {
    final clean = <Map<String, String>>[];
    final seen = <String>{};
    for (final e in extras) {
      final key = e.key.trim();
      if (e.provider.isEmpty || key.isEmpty || !seen.add(e.provider)) {
        continue;
      }
      clean.add({'provider': e.provider, 'key': key});
    }
    await _hive.setSetting(AppConstants.keyOpencodeExtraProviders, clean);
  }

  void cancelApiKeyDebounce() {
    _apiKeyDebounceTimer?.cancel();
  }

  Future<void> setCloudModel(String provider, String model) async {
    switch (provider) {
      case 'openai':
        openaiModel.value = model;
        openaiModelController.text = model;
        await _hive.setSetting(AppConstants.keyOpenaiModel, model);
        break;
      case 'anthropic':
        anthropicModel.value = model;
        anthropicModelController.text = model;
        await _hive.setSetting(AppConstants.keyAnthropicModel, model);
        break;
      case 'google':
        googleModel.value = model;
        googleModelController.text = model;
        await _hive.setSetting(AppConstants.keyGoogleModel, model);
        break;
      case 'kimi':
        kimiModel.value = model;
        kimiModelController.text = model;
        await _hive.setSetting(AppConstants.keyKimiModel, model);
        break;
      case 'stability':
        stabilityModel.value = model;
        stabilityModelController.text = model;
        await _hive.setSetting(AppConstants.keyStabilityModel, model);
        break;
      case 'nvidia':
        nvidiaModel.value = model;
        nvidiaModelController.text = model;
        await _hive.setSetting(AppConstants.keyNvidiaModel, model);
        break;
      case 'openrouter':
        openRouterModel.value = model;
        openRouterModelController.text = model;
        await _hive.setSetting(AppConstants.keyOpenRouterModel, model);
        break;
      case 'deepseek':
        deepSeekModel.value = model;
        deepSeekModelController.text = model;
        await _hive.setSetting(AppConstants.keyDeepSeekModel, model);
        break;
      case 'groq':
        groqModel.value = model;
        groqModelController.text = model;
        await _hive.setSetting(AppConstants.keyGroqModel, model);
        break;
      case 'cerebras':
        cerebrasModel.value = model;
        cerebrasModelController.text = model;
        await _hive.setSetting(AppConstants.keyCerebrasModel, model);
        break;
      case 'mistral':
        mistralModel.value = model;
        mistralModelController.text = model;
        await _hive.setSetting(AppConstants.keyMistralModel, model);
        break;
      case 'custom':
        customCloudModel.value = model;
        customCloudModelController.text = model;
        await _hive.setSetting(AppConstants.keyCustomCloudModel, model);
        break;
    }
  }

  Future<void> setCustomCloudConfig({
    required String name,
    required String baseUrl,
    required String apiKey,
    required String model,
  }) async {
    final normalizedName = name.trim().isEmpty ? 'Custom API' : name.trim();
    final normalizedBaseUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');

    customCloudName.value = normalizedName;
    customCloudBaseUrl.value = normalizedBaseUrl;
    customCloudKey.value = apiKey.trim();
    customCloudModel.value = model.trim();

    final profile = <String, String>{
      'name': customCloudName.value,
      'baseUrl': customCloudBaseUrl.value,
      'apiKey': customCloudKey.value,
      'model': customCloudModel.value,
    };
    final index = customCloudProfileIndex.value;
    if (index >= 0 && index < customCloudProfiles.length) {
      customCloudProfiles[index] = profile;
    } else {
      customCloudProfiles.add(profile);
      customCloudProfileIndex.value = customCloudProfiles.length - 1;
    }

    customCloudNameController.text = customCloudName.value;
    customCloudBaseUrlController.text = customCloudBaseUrl.value;
    customCloudKeyController.text = customCloudKey.value;
    customCloudModelController.text = customCloudModel.value;

    await _hive.setSetting(
        AppConstants.keyCustomCloudName, customCloudName.value);
    await _hive.setSetting(
        AppConstants.keyCustomCloudBaseUrl, customCloudBaseUrl.value);
    await _hive.setSetting(
        AppConstants.keyCustomCloudKey, customCloudKey.value);
    await _hive.setSetting(
        AppConstants.keyCustomCloudModel, customCloudModel.value);
    await _saveCustomCloudProfiles();
  }

  Future<void> clearCustomCloudConfig() async {
    final index = customCloudProfileIndex.value;
    if (index >= 0 && index < customCloudProfiles.length) {
      customCloudProfiles.removeAt(index);
    }
    if (customCloudProfiles.isNotEmpty) {
      await selectCustomCloudProfile(
          index.clamp(0, customCloudProfiles.length - 1).toInt());
      return;
    }
    customCloudName.value = 'Custom API';
    customCloudBaseUrl.value = '';
    customCloudKey.value = '';
    customCloudModel.value = '';

    customCloudNameController.text = customCloudName.value;
    customCloudBaseUrlController.clear();
    customCloudKeyController.clear();
    customCloudModelController.clear();

    await _hive.setSetting(
        AppConstants.keyCustomCloudName, customCloudName.value);
    await _hive.setSetting(AppConstants.keyCustomCloudBaseUrl, '');
    await _hive.setSetting(AppConstants.keyCustomCloudKey, '');
    await _hive.setSetting(AppConstants.keyCustomCloudModel, '');
    customCloudProfileIndex.value = -1;
    await _saveCustomCloudProfiles();
  }

  void beginNewCustomCloudProfile() {
    customCloudProfileIndex.value = -1;
    customCloudName.value = 'Custom API';
    customCloudBaseUrl.value = '';
    customCloudKey.value = '';
    customCloudModel.value = '';
    customCloudNameController.text = customCloudName.value;
    customCloudBaseUrlController.clear();
    customCloudKeyController.clear();
    customCloudModelController.clear();
  }

  Future<void> selectCustomCloudProfile(int index) async {
    if (index < 0 || index >= customCloudProfiles.length) return;
    customCloudProfileIndex.value = index;
    final profile = customCloudProfiles[index];
    customCloudName.value = profile['name'] ?? 'Custom API';
    customCloudBaseUrl.value = profile['baseUrl'] ?? '';
    customCloudKey.value = profile['apiKey'] ?? '';
    customCloudModel.value = profile['model'] ?? '';
    customCloudNameController.text = customCloudName.value;
    customCloudBaseUrlController.text = customCloudBaseUrl.value;
    customCloudKeyController.text = customCloudKey.value;
    customCloudModelController.text = customCloudModel.value;
    await _hive.setSetting(
        AppConstants.keyCustomCloudName, customCloudName.value);
    await _hive.setSetting(
        AppConstants.keyCustomCloudBaseUrl, customCloudBaseUrl.value);
    await _hive.setSetting(
        AppConstants.keyCustomCloudKey, customCloudKey.value);
    await _hive.setSetting(
        AppConstants.keyCustomCloudModel, customCloudModel.value);
    await _hive.setSetting(AppConstants.keyCustomCloudProfileIndex, index);
  }

  void _loadCustomCloudProfiles() {
    final raw = _hive.getSetting<List>(AppConstants.keyCustomCloudProfiles);
    if (raw != null) {
      customCloudProfiles.assignAll(raw.whereType<Map>().map((profile) =>
          profile.map((key, value) =>
              MapEntry(key.toString(), value?.toString() ?? ''))));
    }
    if (customCloudProfiles.isEmpty && customCloudBaseUrl.value.isNotEmpty) {
      customCloudProfiles.add({
        'name': customCloudName.value,
        'baseUrl': customCloudBaseUrl.value,
        'apiKey': customCloudKey.value,
        'model': customCloudModel.value,
      });
    }
    if (customCloudProfiles.isEmpty) return;
    final savedIndex = _hive.getSetting<int>(
            AppConstants.keyCustomCloudProfileIndex,
            defaultValue: 0) ??
        0;
    final index = savedIndex.clamp(0, customCloudProfiles.length - 1).toInt();
    customCloudProfileIndex.value = index;
    final profile = customCloudProfiles[index];
    customCloudName.value = profile['name'] ?? 'Custom API';
    customCloudBaseUrl.value = profile['baseUrl'] ?? '';
    customCloudKey.value = profile['apiKey'] ?? '';
    customCloudModel.value = profile['model'] ?? '';
  }

  Future<void> _saveCustomCloudProfiles() async {
    await _hive.setSetting(
        AppConstants.keyCustomCloudProfiles, customCloudProfiles.toList());
    await _hive.setSetting(
        AppConstants.keyCustomCloudProfileIndex, customCloudProfileIndex.value);
  }

  /// One stop sequence per line. Escapes like `\n` are allowed so a stop
  /// string can include a newline (e.g. `\nUser:`).
  Future<void> setStopSequences(String text) async {
    final list = text
        .split('\n')
        .map((l) => l.replaceAll(r'\n', '\n').replaceAll(r'\t', '\t'))
        .where((l) => l.trim().isNotEmpty)
        .take(8)
        .toList();
    stopSequences.value = list;
    stopSequencesController.text =
        text.split('\n').where((l) => l.trim().isNotEmpty).take(8).join('\n');
    await _hive.setSetting(AppConstants.keyStopSequences, list);
    showToast(
        'Saved',
        list.isEmpty
            ? 'Stop sequences cleared.'
            : '${list.length} stop sequence(s) saved.',
        tone: ToastTone.success);
  }

  Future<void> setGlobalSystemPrompt(String prompt) async {
    final normalized =
        prompt.trim().isEmpty ? AppConstants.systemPrompt : prompt.trim();
    globalSystemPrompt.value = normalized;
    globalSystemPromptController.text = normalized;
    await _hive.setSetting(AppConstants.keyGlobalSystemPrompt, normalized);
  }

  String effectiveSystemPromptForModel(String modelName) {
    final prompt = globalSystemPrompt.value.trim();
    final hasCustomPrompt =
        prompt.isNotEmpty && prompt != AppConstants.systemPrompt;
    if (hasCustomPrompt) return prompt;
    if (AppConstants.isUncensoredModelName(modelName)) {
      return AppConstants.uncensoredSystemPrompt;
    }
    return AppConstants.systemPrompt;
  }

  Future<void> refreshNvidiaModels() async {
    if (nvidiaKey.value.trim().isEmpty) return;
    isLoadingNvidiaModels.value = true;
    try {
      final response = await http.get(
        Uri.parse('${AppConstants.nvidiaEndpoint}/models'),
        headers: {'Authorization': 'Bearer ${nvidiaKey.value.trim()}'},
      ).timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        Get.find<AppLogService>().warning(
          'NVIDIA model list request failed',
          details: '${response.statusCode}: ${response.body}',
        );
        return;
      }
      final data = jsonDecode(response.body);
      final rawModels = data['data'] as List? ?? [];
      nvidiaModels.value = rawModels
          .map((model) => model is Map ? model['id']?.toString() : null)
          .whereType<String>()
          .toList();
    } catch (e) {
      Get.find<AppLogService>()
          .warning('NVIDIA model list request failed', details: e);
    } finally {
      isLoadingNvidiaModels.value = false;
    }
  }

  void debouncedSetCloudModel(String provider, String model) {
    _modelDebounceTimer?.cancel();
    _modelDebounceTimer = Timer(const Duration(milliseconds: 800), () {
      setCloudModel(provider, model);
    });
  }

  void cancelModelDebounce() {
    _modelDebounceTimer?.cancel();
  }

  Future<void> setTemperature(double value) async {
    temperature.value = value;
    await _hive.setSetting(AppConstants.keyTemperature, value);
  }

  Future<void> setMaxTokens(int value) async {
    maxTokens.value = value;
    await _hive.setSetting(AppConstants.keyMaxTokens, value);
  }

  Future<void> setContextSize(int value) async {
    contextSize.value = value;
    await _hive.setSetting(AppConstants.keyContextSize, value);
  }

  Future<void> setLiteRtPerformanceMode(String mode) async {
    final normalized = switch (mode) {
      'gpu_fast' => 'gpu_fast',
      'cpu_safe' => 'cpu_safe',
      _ => AppConstants.defaultLiteRtPerformanceMode,
    };
    liteRtPerformanceMode.value = normalized;
    await _hive.setSetting(AppConstants.keyLiteRtPerformanceMode, normalized);
  }

  Future<void> setImageSteps(int value) async {
    final normalized = value.clamp(1, AppConstants.maxImageSteps).toInt();
    final candidate =
        currentImageGenerationPreset.copyWith(steps: normalized).normalized;
    // Start both Hive writes BEFORE touching the observable: the
    // chip rebuilds on the observable and resolves from Hive, so
    // the new record must already be there when it reads.
    final recordWrite = _recordUserImageEdit(preset: candidate);
    final savedWrite =
        _hive.setSetting(AppConstants.keyImageSteps, normalized);
    imageSteps.value = normalized;
    await Future.wait([recordWrite, savedWrite]);
  }

  void _notifyImageSettingsChanged() {
    imageSettingsRevision.value++;
  }

  /// Persist [preset] (default: the current observables) as the
  /// user's own settings for [modelName] (default: the preset
  /// model), so a later load of that model reapplies THESE values,
  /// never the preset over them. Edits made with no model loaded
  /// have no owner and are not recorded. Callers start this write
  /// before changing observables; the revision bump after the
  /// write retriggers any display that resolved too early.
  Future<void> _recordUserImageEdit({
    ImageGenerationPreset? preset,
    String? modelName,
  }) async {
    final owner = modelName ?? imageGenPresetModel.value;
    if (owner.isEmpty) {
      _notifyImageSettingsChanged();
      return;
    }
    final settings = decodeImageUserSettings(
      _hive.getSetting<String>(AppConstants.keyImageGenUserSettings),
    );
    settings[owner] = (preset ?? currentImageGenerationPreset).normalized;
    await _hive.setSetting(
      AppConstants.keyImageGenUserSettings,
      encodeImageUserSettings(settings),
    );
    _notifyImageSettingsChanged();
  }

  ImageGenerationPreset get currentImageGenerationPreset =>
      ImageGenerationPreset(
        width: imageGenWidth.value,
        height: imageGenHeight.value,
        steps: imageSteps.value,
        cfgScale: imageGenCfg.value,
        sampleMethod: imageSampleMethod.value,
        schedule: imageSchedule.value,
        negativePrompt: imageNegativePrompt.value,
      ).normalized;

  /// Sync Settings' observables to what a load of [modelName]
  /// actually applied: the user's saved adjustments for that model
  /// if they exist, else its recommended preset. A load must never
  /// revert a manual edit back to the preset.
  Future<void> syncImageGenerationForModel(String modelName) async {
    final settings = decodeImageUserSettings(
      _hive.getSetting<String>(AppConstants.keyImageGenUserSettings),
    );
    await applyImageGenerationPreset(
      resolveImageSettingsForLoad(
        modelName: modelName,
        userSettings: settings,
        toggles: imageImprovementToggles,
      ),
      modelName: modelName,
    );
  }

  ImageImprovementToggles get imageImprovementToggles =>
      ImageImprovementToggles(
        negativePrompt: imageImproveNegativePrompt.value,
        presetQuality: imageImprovePresetQuality.value,
        faceFix: imageFaceFixEnabled.value,
        largeDimensions: imageImproveLargeDimensions.value,
        moreSteps: imageImproveMoreSteps.value,
      );

  /// Persist one improvement toggle and re-apply the current
  /// model's default under the new toggles — unless the user has
  /// manual edits saved for that model, which always win and are
  /// left exactly as they are.
  Future<void> _setImageImprovement(
    String key,
    bool value,
    RxBool observable,
  ) async {
    // Hive write first, observable second: displays resolving
    // from Hive on the observable change must see the new toggle.
    final write = _hive.setSetting(key, value);
    observable.value = value;
    await write;
    _notifyImageSettingsChanged();
    final modelName = imageGenPresetModel.value;
    if (modelName.isEmpty) return;
    final settings = decodeImageUserSettings(
      _hive.getSetting<String>(AppConstants.keyImageGenUserSettings),
    );
    if (settings.containsKey(modelName)) return;
    await applyImageGenerationPreset(
      resolveImageSettingsForLoad(
        modelName: modelName,
        userSettings: settings,
        toggles: imageImprovementToggles,
      ),
      modelName: modelName,
    );
  }

  Future<void> setImageImproveNegativePrompt(bool value) =>
      _setImageImprovement(AppConstants.keyImageImproveNegativePrompt, value,
          imageImproveNegativePrompt);

  Future<void> setImageImprovePresetQuality(bool value) =>
      _setImageImprovement(AppConstants.keyImageImprovePresetQuality, value,
          imageImprovePresetQuality);

  Future<void> setImageImproveLargeDimensions(bool value) =>
      _setImageImprovement(AppConstants.keyImageImproveLargeDimensions,
          value, imageImproveLargeDimensions);

  Future<void> setImageImproveMoreSteps(bool value) => _setImageImprovement(
      AppConstants.keyImageImproveMoreSteps, value, imageImproveMoreSteps);

  /// «الوضع الخفيف الأصلي»: every heavy improvement off at once —
  /// face fix, large dimensions, more steps — restoring the
  /// original light behaviour. Light toggles keep their state.
  Future<void> applyOriginalLightImageMode() async {
    await setImageFaceFixEnabled(false);
    await setImageImproveLargeDimensions(false);
    await setImageImproveMoreSteps(false);
  }

  /// «إعدادات الصور الأصلية»: restore image settings exactly as
  /// before the 2026-12-12/13 modifications (baseline 9cef6ec):
  /// CPU backend forced, GPU Safety 1843MB, square 384x384,
  /// 15 steps, CFG 7, Euler A/discrete, empty negative prompt,
  /// FP16 quantization preference, every improvement/face toggle
  /// off, and per-model user records cleared. Models, chats, and
  /// keys are untouched. Safety fixes (memory gate, native GGUF
  /// weights, padded-result accept, cancel) stay — they prevent
  /// crashes and are not settings.
  Future<void> resetImageSettingsToOriginal() async {
    final writes = <Future<void>>[
      _hive.deleteSetting(AppConstants.keyImageGenUserSettings),
      _hive.setSetting(AppConstants.keyImageGenBackend, Backend.cpu.index),
      _hive.setSetting(AppConstants.keyImageGenForceCpu, true),
      _hive.setSetting(AppConstants.keyImageGenGpuGuardMb,
          AppConstants.defaultImageGenGpuGuardMb),
      _hive.setSetting(
          AppConstants.keyImageGenQuantization, QuantizationType.f16.index),
      _hive.setSetting(AppConstants.keyImageImproveNegativePrompt, false),
      _hive.setSetting(AppConstants.keyImageImprovePresetQuality, false),
      _hive.setSetting(AppConstants.keyImageImproveLargeDimensions, false),
      _hive.setSetting(AppConstants.keyImageImproveMoreSteps, false),
      _hive.setSetting(AppConstants.keyImageFaceFixEnabled, false),
      _hive.setSetting(AppConstants.keyImageFaceFixStrength,
          AppConstants.defaultImageFaceFixStrength),
      _hive.setSetting(AppConstants.keyImageFaceFixMargin,
          AppConstants.defaultImageFaceFixMargin),
    ];
    imageGenBackend.value = Backend.cpu;
    imageGenForceCpu.value = true;
    imageGenGpuGuardMb.value = AppConstants.defaultImageGenGpuGuardMb;
    imageImproveNegativePrompt.value = false;
    imageImprovePresetQuality.value = false;
    imageImproveLargeDimensions.value = false;
    imageImproveMoreSteps.value = false;
    imageFaceFixEnabled.value = false;
    imageFaceFixStrength.value = AppConstants.defaultImageFaceFixStrength;
    imageFaceFixMargin.value = AppConstants.defaultImageFaceFixMargin;
    imageBackendNote.value = '';
    await Future.wait(writes);
    if (Get.isRegistered<LocalImageService>()) {
      final service = Get.find<LocalImageService>();
      service.setBackend(Backend.cpu);
      service.setQuantization(QuantizationType.f16);
    }
    // Effective generation settings = the original preset, for
    // whichever model is loaded (records already cleared, so no
    // user edit can win over it).
    await applyImageGenerationPreset(
      const ImageGenerationPreset(
        width: 384,
        height: 384,
        steps: AppConstants.lightImageSteps,
        cfgScale: AppConstants.defaultImageGenCfg,
        sampleMethod: SampleMethod.eulerA,
        schedule: Schedule.discrete,
        negativePrompt: '',
      ),
      modelName: imageGenPresetModel.value,
    );
    _notifyImageSettingsChanged();
  }

  /// Apply generation settings for [modelName] to the observables
  /// and saved keys. [userEdit] marks a manual change (chat step
  /// buttons): it is recorded as the user's own for this model and
  /// wins on every later load.
  Future<void> applyImageGenerationPreset(
    ImageGenerationPreset preset, {
    required String modelName,
    bool userEdit = false,
  }) async {
    final normalized = preset.normalized;
    final size = normalized.width == normalized.height ? normalized.width : 0;
    // Start every Hive write BEFORE changing observables. The chat
    // chip rebuilds synchronously on the first observable change
    // and resolves effective settings from Hive; when the user
    // record was written after those awaits, it read the previous
    // record and the stepper display lagged one edit behind
    // (device-proven 2026-12-13). The revision bump in
    // _recordUserImageEdit / below retriggers it after the writes
    // land, so the display is right either way.
    final writes = <Future<void>>[
      if (userEdit)
        _recordUserImageEdit(preset: normalized, modelName: modelName),
      _hive.setSetting(AppConstants.keyImageSteps, normalized.steps),
      _hive.setSetting(AppConstants.keyImageGenWidth, normalized.width),
      _hive.setSetting(AppConstants.keyImageGenHeight, normalized.height),
      _hive.setSetting(AppConstants.keyImageGenSize, size),
      _hive.setSetting(AppConstants.keyImageGenCfg, normalized.cfgScale),
      _hive.setSetting(
          AppConstants.keyImageNegativePrompt, normalized.negativePrompt),
      _hive.setSetting(AppConstants.keyImageSampleMethod,
          imageSampleMethodKey(normalized.sampleMethod)),
      _hive.setSetting(
          AppConstants.keyImageSchedule, imageScheduleKey(normalized.schedule)),
      _hive.setSetting(AppConstants.keyImageGenPresetModel, modelName),
    ];
    imageSteps.value = normalized.steps;
    imageGenWidth.value = normalized.width;
    imageGenHeight.value = normalized.height;
    imageGenSize.value = size;
    imageGenCfg.value = normalized.cfgScale;
    imageNegativePrompt.value = normalized.negativePrompt;
    imageNegativePromptController.text = normalized.negativePrompt;
    imageSampleMethod.value = normalized.sampleMethod;
    imageSchedule.value = normalized.schedule;
    imageGenPresetModel.value = modelName;
    await Future.wait(writes);
    if (!userEdit) _notifyImageSettingsChanged();
  }

  // Every edit below follows the same ordering as the stepper
  // fix: start the Hive writes (user record + saved keys) BEFORE
  // changing observables, so a display resolving from Hive on the
  // observable change reads the new values, never the previous
  // edit's. _recordUserImageEdit bumps the revision after its
  // write lands as a second guarantee.
  Future<void> setImageGenDimensions(int width, int height) async {
    final normalized = currentImageGenerationPreset
        .copyWith(width: width, height: height)
        .normalized;
    final size = normalized.width == normalized.height ? normalized.width : 0;
    final writes = <Future<void>>[
      _recordUserImageEdit(preset: normalized),
      _hive.setSetting(AppConstants.keyImageGenWidth, normalized.width),
      _hive.setSetting(AppConstants.keyImageGenHeight, normalized.height),
      _hive.setSetting(AppConstants.keyImageGenSize, size),
    ];
    imageGenWidth.value = normalized.width;
    imageGenHeight.value = normalized.height;
    imageGenSize.value = size;
    await Future.wait(writes);
  }

  Future<void> setImageGenCfg(double value) async {
    final normalized = value.clamp(1.0, 12.0).toDouble();
    final candidate =
        currentImageGenerationPreset.copyWith(cfgScale: normalized).normalized;
    final writes = <Future<void>>[
      _recordUserImageEdit(preset: candidate),
      _hive.setSetting(AppConstants.keyImageGenCfg, normalized),
    ];
    imageGenCfg.value = normalized;
    await Future.wait(writes);
  }

  Future<void> setImageNegativePrompt(String value) async {
    final candidate = currentImageGenerationPreset
        .copyWith(negativePrompt: value)
        .normalized;
    final writes = <Future<void>>[
      _recordUserImageEdit(preset: candidate),
      _hive.setSetting(AppConstants.keyImageNegativePrompt, value),
    ];
    imageNegativePrompt.value = value;
    await Future.wait(writes);
  }

  Future<void> setImageSampleMethod(SampleMethod method) async {
    final schedule = switch (method) {
      SampleMethod.lcm => Schedule.lcm,
      SampleMethod.dpmpp2m => Schedule.karras,
      _ => Schedule.discrete,
    };
    final candidate = currentImageGenerationPreset
        .copyWith(sampleMethod: method, schedule: schedule)
        .normalized;
    final writes = <Future<void>>[
      _recordUserImageEdit(preset: candidate),
      _hive.setSetting(
          AppConstants.keyImageSampleMethod, imageSampleMethodKey(method)),
      _hive.setSetting(
          AppConstants.keyImageSchedule, imageScheduleKey(schedule)),
    ];
    imageSampleMethod.value = method;
    imageSchedule.value = schedule;
    await Future.wait(writes);
  }

  Future<void> setImageFaceFixEnabled(bool value) async {
    final write = _hive.setSetting(AppConstants.keyImageFaceFixEnabled, value);
    imageFaceFixEnabled.value = value;
    await write;
    _notifyImageSettingsChanged();
  }

  Future<void> setImageFaceFixStrength(double value) async {
    final normalized = value
        .clamp(AppConstants.minImageFaceFixStrength,
            AppConstants.maxImageFaceFixStrength)
        .toDouble();
    final write =
        _hive.setSetting(AppConstants.keyImageFaceFixStrength, normalized);
    imageFaceFixStrength.value = normalized;
    await write;
    _notifyImageSettingsChanged();
  }

  Future<void> setImageFaceFixMargin(double value) async {
    final normalized = value
        .clamp(
            AppConstants.minImageFaceFixMargin, AppConstants.maxImageFaceFixMargin)
        .toDouble();
    final write =
        _hive.setSetting(AppConstants.keyImageFaceFixMargin, normalized);
    imageFaceFixMargin.value = normalized;
    await write;
    _notifyImageSettingsChanged();
  }

  Future<void> setImageGenForceCpu(bool value) async {
    final write = _hive.setSetting(AppConstants.keyImageGenForceCpu, value);
    imageGenForceCpu.value = value;
    await write;
    _notifyImageSettingsChanged();
  }

  Future<void> setImageGenGpuGuardMb(int value) async {
    final write = _hive.setSetting(AppConstants.keyImageGenGpuGuardMb, value);
    imageGenGpuGuardMb.value = value;
    await write;
    _notifyImageSettingsChanged();
  }

  /// Legacy square-size setter kept for older callers. Zero now
  /// means the SD 1.5 portrait default, not a 384px square.
  Future<void> setImageGenSize(int value) async {
    if (value == 0) {
      await setImageGenDimensions(
        AppConstants.defaultImageGenWidth,
        AppConstants.defaultImageGenHeight,
      );
      return;
    }
    final allowed =
        value == 256 || value == 320 || value == 384 || value == 512;
    final normalized = allowed ? value : 512;
    await setImageGenDimensions(normalized, normalized);
  }

  Future<void> _detectImageGpu() async {
    try {
      imageGpuVendor.value = await SdFlutterAndroid.detectGpuVendor();
    } catch (_) {
      imageGpuVendor.value = 'unknown';
    }
  }

  Backend recommendedImageGpuBackend() {
    final vendor = imageGpuVendor.value;
    final preferred = switch (vendor) {
      'adreno' => Backend.opencl,
      'mali' || 'xclipse' || 'powervr' || 'imagination' => Backend.vulkan,
      _ => Backend.vulkan,
    };
    if (preferred.isAvailable) return preferred;
    if (Backend.opencl.isAvailable) return Backend.opencl;
    if (Backend.vulkan.isAvailable) return Backend.vulkan;
    return Backend.cpu;
  }

  String imageGpuLabel() {
    final vendor = imageGpuVendor.value;
    final backend = recommendedImageGpuBackend();
    final vendorLabel = vendor == 'detecting'
        ? 'Detecting'
        : vendor == 'unknown'
            ? 'Unknown GPU'
            : vendor.toUpperCase();
    return backend == Backend.cpu
        ? '$vendorLabel - GPU unavailable'
        : '$vendorLabel - ${backend.displayName}';
  }

  Future<void> setImageBackendMode(bool useGpu) async {
    final backend = useGpu ? recommendedImageGpuBackend() : Backend.cpu;
    // Never silently ignore a GPU tap: if no GPU backend library is
    // available on this device, say so plainly under the selector.
    imageBackendNote.value = useGpu && backend == Backend.cpu
        ? 'GPU is not available on this device (no OpenCL/Vulkan '
            'backend library), so image generation stays on CPU.'
        : '';
    final forceCpu = !useGpu || backend == Backend.cpu;
    final writes = <Future<void>>[
      _hive.setSetting(AppConstants.keyImageGenBackend, backend.index),
      _hive.setSetting(AppConstants.keyImageGenForceCpu, forceCpu),
    ];
    imageGenBackend.value = backend;
    imageGenForceCpu.value = forceCpu;
    await Future.wait(writes);
    _notifyImageSettingsChanged();
    if (Get.isRegistered<LocalImageService>()) {
      Get.find<LocalImageService>().setBackend(backend);
    }
  }

  Future<void> setHapticsEnabled(bool value) async {
    hapticsEnabled.value = value;
    Haptics.enabled = value;
    // A little confirmation tick when turning it on.
    Haptics.selectionClick();
    await _hive.setSetting(AppConstants.keyHapticsEnabled, value);
  }

  Future<void> setFontScale(double value) async {
    final clamped = value.clamp(0.8, 1.4);
    fontScale.value = clamped;
    await _hive.setSetting(AppConstants.keyFontScale, clamped);
  }

  /// Turns the optional spaces feature on or off. The saved last space
  /// is deliberately left in Hive: turning spaces off only makes the app
  /// ignore it, so turning them back on restores the user's choice.
  Future<void> setSpacesEnabled(bool value) async {
    spacesEnabled.value = value;
    Haptics.selectionClick();
    await _hive.setSetting(AppConstants.keySpacesEnabled, value);
  }

  Future<void> setAppLocale(String code) async {
    if (!L10n.supported.containsKey(code)) return;
    L10n.code.value = code;
    await _hive.setSetting('app_locale', code);
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    themeMode.value = mode;
    await _hive.setSetting('theme_mode', mode.name);
    Get.changeThemeMode(mode);
    _updateSystemUI();
  }

  void _updateSystemUI() {
    final isDark = themeMode.value == ThemeMode.dark ||
        (themeMode.value == ThemeMode.system &&
            Get.mediaQuery.platformBrightness == Brightness.dark);
    SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      systemNavigationBarColor: isDark ? const Color(0xFF1B211D) : Colors.white,
      systemNavigationBarIconBrightness:
          isDark ? Brightness.light : Brightness.dark,
    ));
  }

  static ThemeMode _themeModeFromString(String? value) {
    switch (value) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      default:
        return ThemeMode.system;
    }
  }
}
