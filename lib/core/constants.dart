class AppConstants {
  AppConstants._();

  // Hive Box Names
  static const String chatSessionsBox = 'chat_sessions';
  static const String chatMessagesBox = 'chat_messages';
  static const String tasksBox = 'tasks';
  static const String settingsBox = 'settings';

  // Settings Keys
  static const String keyInferenceMode = 'inference_mode'; // 'local' or 'cloud'
  // Phase 4 — the space last picked for a chat; new chats start there.
  static const String keyLastSpaceId = 'last_space_id';
  // Bots — the bot last picked for a chat; new chats start there.
  // Bots are on by default, so this is always read, never gated.
  static const String keyLastBotId = 'last_bot_id';
  // Phase 4 slice 6 — spaces are opt-in. Off (the default) means the app
  // behaves exactly as it did before spaces: no picker, no space bound to
  // new chats, no prompt card, no tool/memory filtering, no cloud lock.
  static const String keySpacesEnabled = 'spaces_enabled';
  static const String keyAgentBrainMode =
      'agent_brain_mode'; // 'both' | 'local' | 'cloud'
  // The cloud provider the user picked as their cloud model (set by the
  // model picker). The agent brain's cloud calls use it first when its
  // key is saved; unset means the old Groq-first rule applies.
  static const String keyAgentCloudProvider = 'agent_cloud_provider';
  static const String keyChatToolsEnabled = 'chat_tools_enabled';
  static const String keyAgentMemoryEnabled = 'agent_memory_enabled';
  static const String keyAgentMemoryFacts = 'agent_memory_facts';
  // The destructive wirelessShell call waiting for the user's yes. It
  // must survive a process restart: a cold start between the question
  // and the answer used to wipe it, so "yes" ran nothing and the model
  // claimed success (live proof 2026-12-07, brightness stayed 53).
  static const String keyPendingDestructiveCall =
      'pending_destructive_call';
  static const String keyExtraGuestToolsEnabled =
      'extra_guest_tools_enabled';
  static const String keyBackgroundTasksEnabled =
      'background_tasks_enabled';
  static const String keySmartPlanningEnabled = 'smart_planning_enabled';
  // Phase 6 — Strict privacy: mask secrets before any cloud call.
  static const String keyPrivacyStrict = 'privacy_strict';
  static const String keyBackgroundJobs = 'background_jobs';
  static const String keyWirelessPairPort = 'wireless_pair_port';
  static const String keyWirelessPairCode = 'wireless_pair_code';
  static const String keyWirelessConnectPort = 'wireless_connect_port';
  static const String keyGuestSetupState = 'guest_setup_state';
  static const String keyGuestPackagesInstalled =
      'guest_packages_installed';
  static const String keyCloudProvider =
      'cloud_provider'; // 'openai', 'anthropic', 'google', 'kimi'
  static const String keyOpenaiKey = 'openai_api_key';
  static const String keyAnthropicKey = 'anthropic_api_key';
  static const String keyAnthropicKeyBackups = 'anthropic_api_key_backups';
  static const String keyGoogleKey = 'google_api_key';
  static const String keyGoogleKeyBackups = 'google_api_key_backups';
  static const String keyKimiKey = 'kimi_api_key';
  static const String keyStabilityKey = 'stability_api_key';
  static const String keyNvidiaKey = 'nvidia_api_key';
  static const String keyOpenRouterKey = 'openrouter_api_key';
  static const String keyDeepSeekKey = 'deepseek_api_key';
  static const String keyGroqKey = 'groq_api_key';
  static const String keyGroqKeyBackups = 'groq_api_key_backups';
  // t28g — opencode's OWN API key (opencode.ai/zen, e.g. opencode/
  // big-pickle): NOT the Groq key. The value that used to sit in
  // the Groq slot was the opencode key all along (the 401 in t28f
  // was the app sending it to api.groq.com); the one-time
  // migration in SettingsController moves it here and clears the
  // Groq slot. keyOpencodeKeyMigrated records that the move ran.
  static const String keyOpencodeKey = 'opencode_api_key';
  static const String keyOpencodeKeyMigrated = 'opencode_key_migrated';
  static const String keyOpencodeExtraProviders =
      'opencode_extra_providers';
  static const String keyCerebrasKey = 'cerebras_api_key';
  static const String keyMistralKey = 'mistral_api_key';
  static const String keyCustomCloudName = 'custom_cloud_name';
  static const String keyCustomCloudBaseUrl = 'custom_cloud_base_url';
  static const String keyCustomCloudKey = 'custom_cloud_api_key';
  static const String keyCustomCloudProfiles = 'custom_cloud_profiles';
  static const String keyCustomCloudProfileIndex = 'custom_cloud_profile_index';
  static const String keyOpenaiModel = 'openai_model';
  static const String keyAnthropicModel = 'anthropic_model';
  static const String keyGoogleModel = 'google_model';
  static const String keyKimiModel = 'kimi_model';
  static const String keyStabilityModel = 'stability_model';
  static const String keyNvidiaModel = 'nvidia_model';
  static const String keyOpenRouterModel = 'openrouter_model';
  static const String keyDeepSeekModel = 'deepseek_model';
  static const String keyGroqModel = 'groq_model';
  static const String keyCerebrasModel = 'cerebras_model';
  static const String keyMistralModel = 'mistral_model';
  static const String keyCustomCloudModel = 'custom_cloud_model';
  // 2026-12-18 improvement batch: user-ordered cloud fallback chain,
  // its on/off switch, the local per-provider/model usage counter
  // (requests + tokens, never cost), and per-model last-used times
  // for the local-model sort.
  static const String keyCloudFallbackOrder = 'cloud_fallback_order';
  static const String keyCloudFallbackEnabled = 'cloud_fallback_enabled';
  static const String keyCloudUsage = 'cloud_usage_v1';
  static const String keyLocalModelLastUsed = 'local_model_last_used';
  static const String keyLocalModelSort = 'local_model_sort';
  static const String keyGlobalSystemPrompt = 'global_system_prompt';
  static const String keyLocalModelPath = 'local_model_path';
  static const String keyLocalModelName = 'local_model_name';
  static const String keyLocalModelRuntime = 'local_model_runtime';
  static const String keyLocalModelBackend = 'local_model_backend';
  static const String keyLiteRtPerformanceMode = 'litert_performance_mode';
  static const String keyLiteRtGpuWarningAccepted =
      'litert_gpu_warning_accepted';
  static const String keyLiteRtGpuLoadPending = 'litert_gpu_load_pending';
  static const String keyLiteRtGpuCrashDetected = 'litert_gpu_crash_detected';

  /// Set while a GGUF model runs on the GPU until its first reply succeeds;
  /// still set on the next load means the GPU crashed the app.
  static const String keyGgufGpuPending = 'gguf_gpu_pending';

  /// The model filename the GGUF GPU-pending marker belongs to. Compared
  /// for equality on the next load: a marker for a different model is
  /// stale and ignored. Never a model-name check — any model can crash.
  static const String keyGgufGpuPendingModel = 'gguf_gpu_pending_model';

  /// The model filename the LiteRT GPU-pending marker belongs to.
  /// Same role as [keyGgufGpuPendingModel], for the LiteRT runtime.
  static const String keyLiteRtGpuPendingModel = 'litert_gpu_pending_model';
  static const String keyStopSequences = 'stop_sequences';
  static const String keyImageModelPath = 'image_model_path';
  static const String keyImageModelName = 'image_model_name';
  static const String keyTemperature = 'temperature';
  static const String keyMaxTokens = 'max_tokens';
  static const String keyContextSize = 'context_size';
  static const String keyHapticsEnabled = 'haptics_enabled';
  static const String keyAutoUpdateCheck = 'auto_update_check';
  static const String keyLastUpdateCheck = 'last_update_check';
  static const String keyLastUpdatePrompt = 'last_update_prompt';
  static const String keySkippedUpdateVersion = 'skipped_update_version';

  /// GitHub repository whose releases ship the Android APKs.
  static const String githubRepo = 'haniball78/cross-platform-llm-client';
  static const String keyServerApiKey = 'server_api_key';
  static const String keyServerUseApiKey = 'server_use_api_key';
  static const String keyServerAllowNetwork = 'server_allow_network';
  static const String keyClusterEnabled = 'cluster_enabled';
  static const String keyClusterWorkers = 'cluster_workers';
  static const String keyImageSteps = 'image_steps';
  static const String keyImageGenForceCpu = 'image_gen_force_cpu';
  static const String keyImageGenBackend = 'image_gen_backend';
  static const String keyImageGenGpuGuardMb = 'image_gen_gpu_guard_mb';
  static const String keyImageGenSize = 'image_gen_size';
  static const String keyImageGenWidth = 'image_gen_width';
  static const String keyImageGenHeight = 'image_gen_height';
  static const String keyImageGenCfg = 'image_gen_cfg';
  static const String keyImageNegativePrompt = 'image_negative_prompt';
  static const String keyImageSampleMethod = 'image_sample_method';
  static const String keyImageSchedule = 'image_schedule';

  /// Identity of the image model whose recommended preset was last
  /// applied. While it matches the loaded model, saved generation
  /// settings are the user's post-load edits and win; a mismatch
  /// means the loaded model's preset replaces stale settings.
  static const String keyImageGenPresetModel = 'image_gen_preset_model';

  /// JSON map of per-model user-adjusted generation settings
  /// (model filename -> settings). A manual edit wins for that
  /// model across reload/restart; the preset is only the initial
  /// default for a model never adjusted.
  static const String keyImageGenUserSettings = 'image_gen_user_settings';
  static const String keyImageGenQuantization = 'image_gen_quantization';

  /// Face-fix second pass (ADetailer-style crop + img2img refine).
  /// User settings, never overwritten by a model preset.
  static const String keyImageFaceFixEnabled = 'image_face_fix_enabled';
  static const String keyImageFaceFixStrength = 'image_face_fix_strength';
  static const String keyImageFaceFixMargin = 'image_face_fix_margin';

  /// Image-improvement toggles (2026-12-13): the quality fixes added
  /// 2026-12-12 made generation heavier, so each is switchable.
  /// Light ones cost nothing and default ON; heavy ones default OFF
  /// and OFF restores the original light behaviour. Safety fixes
  /// (memory gate, native weights, padded-result accept, cancel)
  /// are deliberately NOT toggleable.
  static const String keyImageImproveNegativePrompt =
      'image_improve_negative_prompt';
  static const String keyImageImprovePresetQuality =
      'image_improve_preset_quality';
  static const String keyImageImproveLargeDimensions =
      'image_improve_large_dimensions';
  static const String keyImageImproveMoreSteps = 'image_improve_more_steps';

  /// Set once the improvement-toggle migration has run: existing
  /// users get heavy OFF (face fix included, even if it was ON)
  /// and light ON, keeping face-fix strength/margin values.
  static const String keyImageImprovementsMigrated =
      'image_improvements_migrated_v1';
  static const String keyFontScale = 'font_scale';
  static const String keyBatchModeWarningAccepted =
      'batch_mode_warning_accepted';

  // Default Model Config
  static const double defaultTemperature = 0.7;
  static const int defaultMaxTokens = 1024;
  static const int defaultContextSize = 2048;
  static const String defaultLiteRtPerformanceMode = 'auto_fast';

  /// SD 1.5 photoreal defaults. The old 1-step / 384px-square
  /// defaults deformed faces and bodies; a loaded model's preset
  /// replaces these, and the user may edit them afterwards.
  static const int defaultImageSteps = 25;
  static const int maxImageSteps = 40;
  static const int defaultImageGenWidth = 512;
  static const int defaultImageGenHeight = 768;
  static const double defaultImageGenCfg = 7;
  static const String defaultImageNegativePrompt =
      'deformed, bad anatomy, bad hands, extra fingers, missing fingers, '
      'distorted face, asymmetrical eyes, blurry, lowres, watermark, text';
  static const bool defaultImageGenForceCpu = true;
  static const int defaultImageGenGpuGuardMb = 1843; // 1.8 GB
  static const int defaultImageGenSize = 0; // legacy square-size setting

  /// Image-improvement toggle defaults: light ON, heavy OFF.
  static const bool defaultImageImproveNegativePrompt = true;
  static const bool defaultImageImprovePresetQuality = true;
  static const bool defaultImageImproveLargeDimensions = false;
  static const bool defaultImageImproveMoreSteps = false;

  /// Original light behaviour (pre-2026-12-12): 384px-class size
  /// and a light step count, used while the heavy dimension/steps
  /// improvements are OFF. 15 steps is the count the user's V8
  /// model originally ran at on this phone.
  static const int lightImageMaxSide = 384;
  static const int lightImageSteps = 15;

  /// Face fix defaults: OFF (heavy — one extra generation per face;
  /// the user opted heavy improvements off by default 2026-12-13),
  /// strength 0.4 repairs features without changing the face's
  /// identity, margin 1.75x gives the crop hairline/jaw context.
  static const bool defaultImageFaceFixEnabled = false;
  static const double defaultImageFaceFixStrength = 0.4;
  static const double minImageFaceFixStrength = 0.1;
  static const double maxImageFaceFixStrength = 0.8;
  static const double defaultImageFaceFixMargin = 1.75;
  static const double minImageFaceFixMargin = 1.2;
  static const double maxImageFaceFixMargin = 2.5;
  static const double defaultFontScale =
      0.95; // 4th slider stop, "Small" default

  // Agent event log (Phase 0): cap for the in-memory Inspector log.
  // The Inspector shows one run's events; older runs are replaced.
  static const int agentEventMaxEvents = 200;

  // Context budget (Phase 1): how much history the model sees.
  // The model gets the last N turns, at most 7 selected memory facts,
  // and only the last tool result (capped) — never the full history.
  static const int contextRecentTurns = 8;
  static const int contextMaxMemoryFacts = 7;
  static const int contextMaxToolResultChars = 4000;

  // Slim packet for the cut-off / invalid-args retries: a reply cut
  // off because the packet left too little room is cut off the same
  // way when the retry re-sends the full packet, so the retry — whose
  // only job is "emit the complete call as JSON" — sends the last
  // user turn and the last tool result only, the result truncated
  // harder (1500 chars still holds the target's dump line plus its
  // neighbours). First attempts always use the full budget above.
  static const int contextRetryRecentTurns = 2;
  static const int contextRetryMaxToolResultChars = 1500;

  /// Rough chars-per-token estimate for the context meter.
  static const int contextCharsPerToken = 4;

  // System Prompt (compact for small context models)
  static const String systemPrompt =
      '''You are AI Chat, a helpful and friendly assistant. Be concise, accurate, and conversational. Answer questions directly without unnecessary preamble.''';

  // System Prompt for Uncensored Models
  static const String uncensoredSystemPrompt =
      '''You are AI Chat running with an uncensored local model. Be direct, mature, and conversational. Avoid moralizing or unnecessary disclaimers, but keep answers accurate and do not help with real-world harm, abuse, or illegal activity.''';

  static bool isUncensoredModelName(String value) {
    final lower = value.toLowerCase();
    return lower.contains('uncensored') ||
        lower.contains('abliterated') ||
        lower.contains('unrestricted') ||
        lower.contains('dolphin');
  }

  /// True when the catalog marks this model file CPU-only: its
  /// architecture is known to crash the Vulkan GPU path, so the app
  /// must never offer GPU layers for it — for any user, on any
  /// phone, from the first load (not only after a crash). Matched
  /// by catalog filename, the one stable identifier a downloaded
  /// file keeps.
  static bool catalogCpuOnly(String filename) {
    final base = filename.split('/').last.toLowerCase();
    return availableModels.any(
        (m) => m['cpuOnly'] == 'true' && m['filename']?.toLowerCase() == base);
  }

  /// Architectures known to crash the Vulkan GPU path, read from
  /// the GGUF header itself — covers imported/renamed files the
  /// catalog filename check cannot see.
  static bool cpuOnlyArchitecture(String? architecture) =>
      architecture == 'qwen35' || architecture == 'qwen35moe';

  /// True when an image model name/path signals SDXL architecture.
  /// SDXL is far heavier than SD 1.5 on a phone (device-proven
  /// 2026-12-12: RealVisXL Lightning closed the app), so the image
  /// service loads it CPU-only at a capped size and warns the user.
  static bool isSdxlImageModel(String nameOrPath) {
    final identity = nameOrPath.toLowerCase();
    final compact = identity.replaceAll(RegExp(r'[^a-z0-9]+'), '');
    const signals = [
      'sdxl',
      'stablediffusionxl',
      'realvisxl',
      'cyberrealisticpony',
      'ponydiffusion',
      'illustrious',
      'noobai',
      'juggernautxl',
    ];
    return signals.any(compact.contains) ||
        RegExp(r'(^|[^a-z])pony([^a-z]|$)').hasMatch(identity) ||
        RegExp(r'(^|[^a-z])xl([^a-z]|$)').hasMatch(identity);
  }

  // Available Models for Download
  static const List<Map<String, String>> availableModels = [
    {
      'name': 'Qwen 3 0.6B (LiteRT-LM)',
      'filename': 'Qwen3-0.6B.litertlm',
      'url':
          'https://huggingface.co/litert-community/Qwen3-0.6B/resolve/main/Qwen3-0.6B.litertlm',
      'size': '586 MB',
      'description':
          'Smallest LiteRT-LM general-purpose chat model for low-RAM phones',
      'template': 'litert',
      'runtime': 'litert',
    },
    {
      'name': 'Qwen 2.5 1.5B Instruct (LiteRT-LM)',
      'filename': 'Qwen2.5-1.5B-Instruct_multi-prefill-seq_q8_ekv4096.litertlm',
      'url':
          'https://huggingface.co/litert-community/Qwen2.5-1.5B-Instruct/resolve/main/Qwen2.5-1.5B-Instruct_multi-prefill-seq_q8_ekv4096.litertlm',
      'size': '1.49 GB',
      'description': 'Balanced LiteRT-LM chat model with int8 quantization',
      'template': 'litert',
      'runtime': 'litert',
    },
    {
      'name': 'DeepSeek R1 Distill Qwen 1.5B (LiteRT-LM)',
      'filename':
          'DeepSeek-R1-Distill-Qwen-1.5B_multi-prefill-seq_q8_ekv4096.litertlm',
      'url':
          'https://huggingface.co/litert-community/DeepSeek-R1-Distill-Qwen-1.5B/resolve/main/DeepSeek-R1-Distill-Qwen-1.5B_multi-prefill-seq_q8_ekv4096.litertlm',
      'size': '1.71 GB',
      'description': 'Reasoning-focused LiteRT-LM model with int8 quantization',
      'template': 'litert',
      'runtime': 'litert',
    },
    {
      'name': 'Gemma 4 E2B Instruct (LiteRT-LM)',
      'filename': 'gemma-4-E2B-it.litertlm',
      'recommended': 'vision',
      'url':
          'https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it.litertlm',
      'size': '2.46 GB',
      'description': 'Strong general chat LiteRT-LM model from Google Gemma',
      'template': 'litert',
      'runtime': 'litert',
      'vision': 'true',
    },
    {
      'name': 'Gemma 4 E4B Instruct (LiteRT-LM)',
      'filename': 'gemma-4-E4B-it.litertlm',
      'url':
          'https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm/resolve/main/gemma-4-E4B-it.litertlm',
      'size': '3.40 GB',
      'description': 'Highest quality LiteRT-LM option; needs about 5 GB RAM',
      'template': 'litert',
      'runtime': 'litert',
      'vision': 'true',
    },
    {
      'name': 'Gemma 4 E4B Abliterated (LiteRT-LM)',
      'filename': 'gemma-4-E4B-it-abliterated.litertlm',
      'url':
          'https://huggingface.co/olekk/gemma-4-E4B-it-abliterated-litert-lm/resolve/main/gemma-4-E4B-it-abliterated.litertlm',
      'size': '3.66 GB',
      'description':
          'Uncensored Gemma 4 E4B on the same LiteRT engine as Gemma (GPU). Community build, not official; refusal removal may be weaker after int4 requantization. Not yet device-tested in this app',
      'template': 'litert',
      'runtime': 'litert',
      'vision': 'true',
    },
    {
      'name': 'Gemma 4 E2B Uncensored (LiteRT-LM)',
      'filename': 'gemma-4-E2B-it-Uncensored-MAX.litertlm',
      'url':
          'https://huggingface.co/PeppX/gemma-4-e2b-uncensored-litertlm/resolve/main/gemma-4-E2B-it-Uncensored-MAX.litertlm',
      'size': '2.55 GB',
      'description':
          'Uncensored Gemma 4 E2B on the same LiteRT engine as Gemma (GPU), text-only. Community build, not official; refusal removal may be weaker after int4 requantization. Not yet device-tested in this app',
      'template': 'litert',
      'runtime': 'litert',
    },
    {
      'name': 'Kimi Moonlight 16B-A3B (Q3_K_S)',
      'filename': 'moonlight-16b-a3b-instruct-q3_k_s.gguf',
      'url':
          'https://huggingface.co/mmnga/Moonlight-16B-A3B-Instruct-gguf/resolve/main/Moonlight-16B-A3B-Instruct-Q3_K_S.gguf',
      'size': '7.1 GB',
      'description': 'Moonshot AI (Kimi) — 3B active MoE, high quality',
      'template': 'chatml',
    },
    {
      'name': 'Gemma 4 26B-A4B Instruct (UD-IQ2_M)',
      'filename': 'gemma-4-26b-a4b-it-ud-iq2_m.gguf',
      'url':
          'https://huggingface.co/unsloth/gemma-4-26B-A4B-it-GGUF/resolve/main/gemma-4-26B-A4B-it-UD-IQ2_M.gguf',
      'size': '10.0 GB',
      'description':
          'Google Gemma 4 MoE, 4B active — too big for one phone: run it as a Phone cluster master with workers (~11 GB free across devices)',
      'template': 'gemma',
    },
    {
      'name': 'Qwen2.5-3B Instruct (Q4_K_M)',
      'filename': 'qwen2.5-3b-instruct-q4_k_m.gguf',
      'url':
          'https://huggingface.co/bartowski/Qwen2.5-3B-Instruct-GGUF/resolve/main/Qwen2.5-3B-Instruct-Q4_K_M.gguf',
      'size': '2.1 GB',
      'description': 'Best balance of speed and quality for mobile',
      'template': 'chatml',
    },
    {
      'name': 'Qwen3-1.7B Instruct (Q4_K_M)',
      'filename': 'qwen3-1.7b-instruct-q4_k_m.gguf',
      'recommended': 'general',
      'url':
          'https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/resolve/main/Qwen3-1.7B-Q4_K_M.gguf',
      'size': '1.1 GB',
      'description':
          'Fast, light and smart — the quick daily driver, with thinking mode',
      'template': 'chatml',
    },
    {
      'name': 'Qwen3-4B Instruct (Q4_K_M)',
      'filename': 'qwen3-4b-instruct-q4_k_m.gguf',
      'url':
          'https://huggingface.co/Qwen/Qwen3-4B-GGUF/resolve/main/Qwen3-4B-Q4_K_M.gguf',
      'size': '2.5 GB',
      'description':
          'Strong general chat with thinking mode — smart but still light',
      'template': 'chatml',
    },
    {
      'name': 'Qwen3.5-4B Instruct (Q4_K_M)',
      'filename': 'qwen3.5-4b-instruct-q4_k_m.gguf',
      'url':
          'https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/resolve/main/Qwen3.5-4B-Q4_K_M.gguf',
      'size': '2.7 GB',
      'description':
          'Newest Qwen generation — strong multilingual chat; loads CPU-only (this architecture crashes Vulkan GPU)',
      'template': 'chatml',
      'cpuOnly': 'true',
    },
    {
      'name': 'Qwen3-8B Instruct (Q4_K_M)',
      'filename': 'qwen3-8b-instruct-q4_k_m.gguf',
      'url':
          'https://huggingface.co/Qwen/Qwen3-8B-GGUF/resolve/main/Qwen3-8B-Q4_K_M.gguf',
      'size': '5.0 GB',
      'description':
          'Strongest Qwen that fits comfortably on 12 GB — use 2K-4K context',
      'template': 'chatml',
    },
    {
      'name': 'Phi-4-mini Instruct (Q4_K_M)',
      'filename': 'phi-4-mini-instruct-q4_k_m.gguf',
      'url':
          'https://huggingface.co/unsloth/Phi-4-mini-instruct-GGUF/resolve/main/Phi-4-mini-instruct-Q4_K_M.gguf',
      'size': '2.5 GB',
      'description':
          'Microsoft\'s small reasoning model — strong at math and code',
      'template': 'phi',
    },
    {
      'name': 'SmolLM3-3B (Q4_K_M)',
      'filename': 'smollm3-3b-q4_k_m.gguf',
      'url':
          'https://huggingface.co/ggml-org/SmolLM3-3B-GGUF/resolve/main/SmolLM3-Q4_K_M.gguf',
      'size': '1.9 GB',
      'description':
          'Fully open 3B with 128K context — long documents and chat',
      'template': 'chatml',
    },
    {
      'name': 'Llama-3.1-8B Instruct (Q4_K_M)',
      'filename': 'llama-3.1-8b-instruct-q4_k_m.gguf',
      'url':
          'https://huggingface.co/bartowski/Meta-Llama-3.1-8B-Instruct-GGUF/resolve/main/Meta-Llama-3.1-8B-Instruct-Q4_K_M.gguf',
      'size': '4.9 GB',
      'description': 'Meta\'s 8B — strong general chat, needs ~6 GB free RAM',
      'template': 'llama3',
    },
    {
      'name': 'DeepSeek R1 Distill Qwen 7B (Q4_K_M)',
      'filename': 'deepseek-r1-distill-qwen-7b-q4_k_m.gguf',
      'url':
          'https://huggingface.co/bartowski/DeepSeek-R1-Distill-Qwen-7B-GGUF/resolve/main/DeepSeek-R1-Distill-Qwen-7B-Q4_K_M.gguf',
      'size': '4.7 GB',
      'description': 'Reasoning model — thinks step by step before answering',
      'template': 'chatml',
    },
    {
      'name': 'Qwen2.5-7B Instruct (Q4_K_M)',
      'filename': 'qwen2.5-7b-instruct-q4_k_m.gguf',
      'url':
          'https://huggingface.co/bartowski/Qwen2.5-7B-Instruct-GGUF/resolve/main/Qwen2.5-7B-Instruct-Q4_K_M.gguf',
      'size': '4.7 GB',
      'description': 'Bigger Qwen 2.5 — stronger answers, still fits on 12 GB',
      'template': 'chatml',
    },
    {
      'name': 'Ministral-8B Instruct (Q4_K_M)',
      'filename': 'ministral-8b-instruct-2410-q4_k_m.gguf',
      'url':
          'https://huggingface.co/bartowski/Ministral-8B-Instruct-2410-GGUF/resolve/main/Ministral-8B-Instruct-2410-Q4_K_M.gguf',
      'size': '4.9 GB',
      'description': 'Mistral\'s fast 8B — strong general chat',
      'template': 'chatml',
    },
    {
      'name': 'LFM2.5 1.2B Instruct (Q4_K_M)',
      'filename': 'lfm2.5-1.2b-instruct-q4_k_m.gguf',
      'recommended': 'general',
      'url':
          'https://huggingface.co/LiquidAI/LFM2.5-1.2B-Instruct-GGUF/resolve/main/LFM2.5-1.2B-Instruct-Q4_K_M.gguf',
      'size': '731 MB',
      'description':
          'Liquid AI\'s fast on-device model — quick replies on mid-range phones',
      'template': 'chatml',
    },
    {
      'name': 'LFM2.5-VL 1.6B (Q4_K_M)',
      'filename': 'lfm2.5-vl-1.6b-q4_k_m.gguf',
      'url':
          'https://huggingface.co/LiquidAI/LFM2.5-VL-1.6B-GGUF/resolve/main/LFM2.5-VL-1.6B-Q4_K_M.gguf',
      'size': '731 MB + 583 MB vision',
      'description':
          'Liquid AI\'s small vision model — fast, light enough for the GPU on most phones',
      'template': 'chatml',
      'vision': 'true',
      'mmproj_filename': 'lfm2.5-vl-1.6b-mmproj-q8_0.gguf',
      'mmproj_url':
          'https://huggingface.co/LiquidAI/LFM2.5-VL-1.6B-GGUF/resolve/main/mmproj-LFM2.5-VL-1.6b-Q8_0.gguf',
    },
    {
      'name': 'Qwen2-VL-2B Instruct (Q4_K_M)',
      'filename': 'qwen2-vl-2b-instruct-q4_k_m.gguf',
      'url':
          'https://huggingface.co/ggml-org/Qwen2-VL-2B-Instruct-GGUF/resolve/main/Qwen2-VL-2B-Instruct-Q4_K_M.gguf',
      'size': '986 MB + 710 MB vision',
      'description':
          'Small vision model — describe photos, read text in images',
      'template': 'chatml',
      'vision': 'true',
      'mmproj_filename': 'qwen2-vl-2b-instruct-mmproj-q8_0.gguf',
      'mmproj_url':
          'https://huggingface.co/ggml-org/Qwen2-VL-2B-Instruct-GGUF/resolve/main/mmproj-Qwen2-VL-2B-Instruct-Q8_0.gguf',
    },
    {
      'name': 'Gemma 4 E2B Uncensored Vision (Q2_K_P)',
      'filename': 'gemma-4-e2b-uncensored-hauhaucs-aggressive-q2_k_p.gguf',
      'recommended': 'uncensored',
      'url':
          'https://huggingface.co/HauhauCS/Gemma-4-E2B-Uncensored-HauhauCS-Aggressive/resolve/main/Gemma-4-E2B-Uncensored-HauhauCS-Aggressive-Q2_K_P.gguf',
      'size': '3.0 GB + 986 MB vision',
      'description':
          'Uncensored Gemma 4 with image understanding — smallest quant, needs ~4 GB free RAM',
      'template': 'gemma',
      'vision': 'true',
      'mmproj_filename': 'gemma-4-e2b-uncensored-hauhaucs-mmproj-f16.gguf',
      'mmproj_url':
          'https://huggingface.co/HauhauCS/Gemma-4-E2B-Uncensored-HauhauCS-Aggressive/resolve/main/mmproj-Gemma-4-E2B-Uncensored-HauhauCS-Aggressive-f16.gguf',
    },
    {
      'name': 'Gemma 3 4B Instruct Vision (Q4_K_M)',
      'filename': 'gemma-3-4b-it-q4_k_m.gguf',
      'url':
          'https://huggingface.co/ggml-org/gemma-3-4b-it-GGUF/resolve/main/gemma-3-4b-it-Q4_K_M.gguf',
      'size': '2.5 GB + 851 MB vision',
      'description':
          'Google\'s multimodal Gemma — stronger image understanding, needs ~4 GB free RAM',
      'template': 'gemma',
      'vision': 'true',
      'mmproj_filename': 'gemma-3-4b-it-mmproj-f16.gguf',
      'mmproj_url':
          'https://huggingface.co/ggml-org/gemma-3-4b-it-GGUF/resolve/main/mmproj-model-f16.gguf',
    },
    {
      'name': 'Phi-3.5 Mini Instruct (Q4_K_M)',
      'filename': 'phi-3.5-mini-instruct-q4_k_m.gguf',
      'url':
          'https://huggingface.co/bartowski/Phi-3.5-mini-instruct-GGUF/resolve/main/Phi-3.5-mini-instruct-Q4_K_M.gguf',
      'size': '2.2 GB',
      'description': 'Microsoft\'s compact reasoning model',
      'template': 'phi',
    },
    {
      'name': 'Gemma 3 1B Instruct (Q4_0)',
      'filename': 'gemma-3-1b-it-q4_0.gguf',
      'url':
          'https://huggingface.co/unsloth/gemma-3-1b-it-GGUF/resolve/main/gemma-3-1b-it-Q4_0.gguf',
      'size': '722 MB',
      'description':
          'Google\'s newer compact chat model — fast, small, and capable',
      'template': 'gemma',
    },
    {
      'name': 'Gemma-2-2B-Abliterated (Q4_K_M)',
      'filename': 'gemma-2-2b-it-abliterated-q4_k_m.gguf',
      'url':
          'https://huggingface.co/bartowski/gemma-2-2b-it-abliterated-GGUF/resolve/main/gemma-2-2b-it-abliterated-Q4_K_M.gguf',
      'size': '1.6 GB',
      'description': '🔓 Abliterated — Permanently uncensored, very smart',
      'template': 'gemma',
    },
    {
      'name': 'SmolLM2-1.7B-Uncensored (Q4_K_M)',
      'filename': 'smollm2-1.7b-instruct-uncensored-q4_k_m.gguf',
      'url':
          'https://huggingface.co/mradermacher/SmolLM2-1.7B-Instruct-Uncensored-GGUF/resolve/main/SmolLM2-1.7B-Instruct-Uncensored.Q4_K_M.gguf',
      'size': '1.1 GB',
      'description': 'Ultra-compact and unrestricted assistant',
      'template': 'chatml',
    },
    {
      'name': 'Dolphin-3.0-Qwen2.5-1.5B (Q4_K_M)',
      'filename': 'dolphin-3.0-qwen2.5-1.5b-q4_k_m.gguf',
      'url':
          'https://huggingface.co/bartowski/Dolphin3.0-Qwen2.5-1.5B-GGUF/resolve/main/Dolphin3.0-Qwen2.5-1.5B-Q4_K_M.gguf',
      'size': '986 MB',
      'description': 'Uncensored Dolphin 3.0 — Fast and unrestricted',
      'template': 'chatml',
    },
    {
      'name': 'Llama-3.2-3B Uncensored (Q4_K_M)',
      'filename': 'llama-3.2-3b-instruct-uncensored-q4_k_m.gguf',
      'url':
          'https://huggingface.co/bartowski/Llama-3.2-3B-Instruct-uncensored-GGUF/resolve/main/Llama-3.2-3B-Instruct-uncensored-Q4_K_M.gguf',
      'size': '2.1 GB',
      'description': 'Uncensored Llama 3.2 3B — Smarter and unrestricted',
      'template': 'llama3',
    },
    {
      'name': 'Qwen3-8B Abliterated (Q4_K_M)',
      'filename': 'qwen3-8b-abliterated-v2-q4_k_m.gguf',
      'url':
          'https://huggingface.co/mradermacher/Huihui-Qwen3-8B-abliterated-v2-GGUF/resolve/main/Huihui-Qwen3-8B-abliterated-v2.Q4_K_M.gguf',
      'size': '5.0 GB',
      'description':
          '🔓 Uncensored Qwen3-8B — strongest unrestricted brain here, good Arabic; moderate speed on phone, use 2K-4K context',
      'template': 'chatml',
    },
    {
      'name': 'Dolphin 3.0 Llama 3.1 8B (Q4_K_M)',
      'filename': 'dolphin3.0-llama3.1-8b-q4_k_m.gguf',
      'url':
          'https://huggingface.co/dphn/Dolphin3.0-Llama3.1-8B-GGUF/resolve/main/Dolphin3.0-Llama3.1-8B-Q4_K_M.gguf',
      'size': '4.9 GB',
      'description':
          '🔓 Uncensored Dolphin 3.0 — classic unrestricted chat, moderate speed on phone',
      'template': 'llama3',
    },
    {
      'name': 'Qwen3.5-4B Abliterated (Q4_K_M)',
      'filename': 'qwen3.5-4b-abliterated-q4_k_m.gguf',
      'url':
          'https://huggingface.co/mradermacher/Huihui-Qwen3.5-4B-abliterated-GGUF/resolve/main/Huihui-Qwen3.5-4B-abliterated.Q4_K_M.gguf',
      'size': '2.7 GB',
      'description':
          '🔓 Uncensored and light — half the size of the 8B models; loads CPU-only (this architecture crashes Vulkan GPU)',
      'template': 'chatml',
      'cpuOnly': 'true',
    },
    {
      'name': 'Llama-3.2-1B Instruct (Q4_K_M)',
      'filename': 'llama-3.2-1b-instruct-q4_k_m.gguf',
      'url':
          'https://huggingface.co/bartowski/Llama-3.2-1B-Instruct-GGUF/resolve/main/Llama-3.2-1B-Instruct-Q4_K_M.gguf',
      'size': '0.8 GB',
      'description': 'Ultra-lightweight text model',
      'template': 'llama3',
    },
    {
      'name': 'DreamShaper 8 LCM (SD 1.5)',
      'filename': 'DreamShaper8_LCM.safetensors',
      'url':
          'https://huggingface.co/Lykon/dreamshaper-8-lcm/resolve/main/DreamShaper8_LCM.safetensors',
      'size': '2.0 GB',
      'description': 'Extremely fast 4-step local image generation',
      'template': 'sd',
      'gen_width': '512',
      'gen_height': '768',
      'gen_steps': '6',
      'gen_cfg': '1.5',
      'gen_sampler': 'lcm',
      'gen_schedule': 'lcm',
    },
    {
      'name': 'CyberRealistic V8 FP16 (SD 1.5)',
      'filename': 'CyberRealistic_V8_FP16.safetensors',
      'recommended': 'image',
      'url':
          'https://huggingface.co/cyberdelia/CyberRealistic/resolve/main/CyberRealistic_V8_FP16.safetensors',
      'size': '2.0 GB',
      'description':
          'Photorealistic, uncensored local image generation — FP16 for mobile',
      'template': 'sd',
      'gen_width': '512',
      'gen_height': '768',
      'gen_steps': '28',
      'gen_cfg': '7.5',
      'gen_sampler': 'dpmpp2m',
      'gen_schedule': 'karras',
    },
    {
      'name': 'CyberRealistic (Apple CoreML FP16)',
      'filename': 'cyberrealistic.coreml.zip',
      'url':
          'https://huggingface.co/orailnooor/cyberrealistic-coreml/resolve/main/cyberrealistic.coreml.zip?download=true',
      'size': '2.0 GB',
      'description':
          'Optimized for Apple devices with M-series chips or 8GB+ RAM',
      'template': 'sd',
      'gen_width': '512',
      'gen_height': '768',
      'gen_steps': '28',
      'gen_cfg': '7.5',
      'gen_sampler': 'dpmpp2m',
      'gen_schedule': 'karras',
    },
    {
      'name': 'CyberRealistic (Apple CoreML 6-bit)',
      'filename': 'cyberrealistic-6bit.coreml.zip',
      'url':
          'https://huggingface.co/orailnooor/cyberrealistic-coreml/resolve/main/cyberrealistic-6bit.coreml.zip?download=true',
      'size': '855 MB',
      'description':
          'Compressed 6-bit model optimized for Apple devices with 4GB/6GB RAM',
      'template': 'sd',
      'gen_width': '512',
      'gen_height': '768',
      'gen_steps': '28',
      'gen_cfg': '7.5',
      'gen_sampler': 'dpmpp2m',
      'gen_schedule': 'karras',
    },
    {
      'name': 'Realistic Vision V5.1 fp16 (SD 1.5)',
      'filename': 'Realistic_Vision_V5.1_fp16-no-ema.safetensors',
      'url':
          'https://huggingface.co/SG161222/Realistic_Vision_V5.1_noVAE/resolve/main/Realistic_Vision_V5.1_fp16-no-ema.safetensors',
      'size': '2.0 GB',
      'description': 'Highly popular photorealistic portrait and scene model',
      'template': 'sd',
      'gen_width': '512',
      'gen_height': '768',
      'gen_steps': '28',
      'gen_cfg': '7',
      'gen_sampler': 'dpmpp2m',
      'gen_schedule': 'karras',
    },
    {
      'name': 'AbsoluteReality 1.8.1 pruned (SD 1.5)',
      'filename': 'AbsoluteReality_1.8.1_pruned.safetensors',
      'url':
          'https://huggingface.co/Lykon/AbsoluteReality/resolve/main/AbsoluteReality_1.8.1_pruned.safetensors',
      'size': '2.0 GB',
      'description': 'Photorealistic general-purpose image generation',
      'template': 'sd',
      'gen_width': '512',
      'gen_height': '768',
      'gen_steps': '25',
      'gen_cfg': '7',
      'gen_sampler': 'dpmpp2m',
      'gen_schedule': 'karras',
    },
    {
      'name': 'AnyLoRA (SD 1.5)',
      'filename': 'AnyLoRA_noVae_fp16-pruned.safetensors',
      'url':
          'https://huggingface.co/Lykon/AnyLoRA/resolve/main/AnyLoRA_noVae_fp16-pruned.safetensors',
      'size': '2.0 GB',
      'description': 'Highly versatile Anime / Stylized image generator',
      'template': 'sd',
      'gen_width': '512',
      'gen_height': '768',
      'gen_steps': '25',
      'gen_cfg': '7',
      'gen_sampler': 'euler_a',
      'gen_schedule': 'discrete',
    },
    {
      'name': 'RealVisXL V4.0 Lightning (SDXL GGUF)',
      'filename': 'realvisxl-v40-lightning-q8_0.gguf',
      'url':
          'https://huggingface.co/darkmaniac7/TokForge-RealVisXL-Lightning-GGUF/resolve/main/realvisxl-v40-lightning-q8_0.gguf',
      'size': '4.2 GB',
      'description':
          '⚠️ Very heavy on a phone: SDXL GGUF (4.2 GB). Loads CPU-only at reduced size with its native quantized weights and a memory check that refuses the load if free RAM is too low; generation not yet proven in this app and will be slow. Photorealistic few-step Lightning (4-8 steps, CFG 1.5), adult-capable.',
      'template': 'sd',
      'gen_width': '384',
      'gen_height': '384',
      'gen_steps': '6',
      'gen_cfg': '1.5',
      'gen_sampler': 'euler',
      'gen_schedule': 'discrete',
    },
    {
      'name': 'CyberRealistic Pony V12.7 (SDXL GGUF)',
      'filename': 'CyberRealisticPony_V12.7-vae_f16-q4_0.gguf',
      'url':
          'https://huggingface.co/Green-Sky/CyberRealisticPony-GGUF/resolve/main/CyberRealisticPony_V12.7-vae_f16-q4_0.gguf',
      'size': '2.6 GB',
      'description':
          '⚠️ Very heavy on a phone: SDXL GGUF. Loads CPU-only at reduced size with its native quantized weights and a memory check that refuses the load if free RAM is too low. Unrestricted photorealistic specialist (Pony base, use score_9, score_8_up tags). Default 12 steps on phone CPU — still extremely slow: conditioning alone took ~3.5 minutes on a Galaxy S24 Ultra and each step takes minutes, so one image can take well over an hour. Cancel stops it. 25-30 steps is the quality range if you raise it in Settings. The SD 1.5 models are far faster on a phone.',
      'template': 'sd',
      'gen_width': '384',
      'gen_height': '384',
      'gen_steps': '12',
      'gen_cfg': '7',
      'gen_sampler': 'dpmpp2m',
      'gen_schedule': 'karras',
    },
    {
      'name': 'Realistic Vision V6.0 B1 fp16 (SD 1.5)',
      'filename': 'Realistic_Vision_V6.0_NV_B1_fp16.safetensors',
      'url':
          'https://huggingface.co/SG161222/Realistic_Vision_V6.0_B1_noVAE/resolve/main/Realistic_Vision_V6.0_NV_B1_fp16.safetensors',
      'size': '2.1 GB',
      'description':
          'Unrestricted photorealistic SD 1.5, same proven format as the other SD 1.5 models here',
      'template': 'sd',
      'gen_width': '512',
      'gen_height': '768',
      'gen_steps': '28',
      'gen_cfg': '7',
      'gen_sampler': 'dpmpp2m',
      'gen_schedule': 'karras',
    },
    {
      'name': 'Realism V9 LCM (SD 1.5)',
      'filename': 'realismByStableYogi_sd15V9LCM.safetensors',
      'url':
          'https://huggingface.co/Stableyogi/Realism-Checkpoints/resolve/main/realismByStableYogi_sd15V9LCM.safetensors',
      'size': '2.1 GB',
      'description':
          'Fast unrestricted photorealistic SD 1.5 LCM — about 6-10 steps at CFG 1.5 instead of 25+, so several times faster than CyberRealistic V8; not yet tested in this app',
      'template': 'sd',
      'gen_width': '512',
      'gen_height': '768',
      'gen_steps': '8',
      'gen_cfg': '1.5',
      'gen_sampler': 'lcm',
      'gen_schedule': 'lcm',
    },
    {
      'name': 'CyberRealistic FINAL FP16 (SD 1.5)',
      'filename': 'CyberRealistic_FINAL_FP16.safetensors',
      'url':
          'https://huggingface.co/cyberdelia/CyberRealistic/resolve/main/CyberRealistic_FINAL_FP16.safetensors',
      'size': '2.1 GB',
      'description':
          'Unrestricted photorealistic SD 1.5, newer and stronger than V8, same proven format and speed (25-30 steps, CFG 7-8); not yet tested in this app',
      'template': 'sd',
      'gen_width': '512',
      'gen_height': '768',
      'gen_steps': '28',
      'gen_cfg': '7.5',
      'gen_sampler': 'dpmpp2m',
      'gen_schedule': 'karras',
    },
    {
      'name': 'epiCRealism Natural Sin RC1 (SD 1.5)',
      'filename': 'epicrealism_naturalSinRC1VAE.safetensors',
      'url':
          'https://huggingface.co/mmmilana/epicrealism_naturalSinRC1VAE/resolve/main/epicrealism_naturalSinRC1VAE.safetensors',
      'size': '2.1 GB',
      'description':
          'Unrestricted photorealistic SD 1.5 with natural skin and lighting, about 20 steps at CFG 5; not yet tested in this app',
      'template': 'sd',
      'gen_width': '512',
      'gen_height': '768',
      'gen_steps': '20',
      'gen_cfg': '5',
      'gen_sampler': 'dpmpp2m',
      'gen_schedule': 'karras',
    },
    {
      'name': 'majicMIX Realistic V7 (SD 1.5)',
      'filename': 'majicmixRealistic_v7.safetensors',
      'url':
          'https://huggingface.co/putrachixal/majicmixRealistic/resolve/main/majicmixRealistic_v7.safetensors',
      'size': '2.1 GB',
      'description':
          'Unrestricted photorealistic SD 1.5, East Asian portrait specialist, about 20 steps at CFG 5-7; not yet tested in this app',
      'template': 'sd',
      'gen_width': '512',
      'gen_height': '768',
      'gen_steps': '20',
      'gen_cfg': '6',
      'gen_sampler': 'dpmpp2m',
      'gen_schedule': 'karras',
    },
  ];

  // Cloud API Endpoints
  static const String openaiEndpoint =
      'https://api.openai.com/v1/chat/completions';
  static const String anthropicEndpoint =
      'https://api.anthropic.com/v1/messages';
  static const String googleEndpoint =
      'https://generativelanguage.googleapis.com/v1beta/models';
  static const String kimiEndpoint =
      'https://api.moonshot.ai/v1/chat/completions';
  static const String stabilityEndpoint =
      'https://api.stability.ai/v2beta/stable-image/generate/sd3';
  static const String nvidiaEndpoint = 'https://integrate.api.nvidia.com/v1';
  static const String openRouterEndpoint = 'https://openrouter.ai/api/v1';
  static const String deepSeekEndpoint = 'https://api.deepseek.com';
  static const String groqEndpoint = 'https://api.groq.com/openai/v1';
  static const String cerebrasEndpoint = 'https://api.cerebras.ai/v1';
  static const String mistralEndpoint = 'https://api.mistral.ai/v1';
}
