import 'dart:async';
import 'dart:convert';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import '../core/constants.dart';
import 'hive_service.dart';
import 'improvement_logic.dart';
import 'app_log_service.dart';

/// Cloud API service supporting native and OpenAI-compatible providers.
class CloudService extends GetxService {
  final HiveService _hive = Get.find<HiveService>();

  /// One-call provider override for the agent brain. Null means the
  /// provider selected in Settings. Never persisted.
  String? _providerOverride;

  /// Who actually answered the last cloud request — the explicit
  /// badge source. Set on every successful reply, including a
  /// fallback provider, so a fallback is never silent.
  final lastAnsweredProvider = ''.obs;
  final lastAnsweredModel = ''.obs;

  /// Bumps whenever the usage counter changes, so the Cloud tab
  /// rebuilds its usage card.
  final usageVersion = 0.obs;

  /// Usage reported by the provider for the attempt in flight
  /// (null = not reported; the counter then estimates from text).
  int? _attemptTokensIn;
  int? _attemptTokensOut;

  /// Whether the user-ordered fallback chain is on (default on;
  /// the chain itself only ever contains providers with a saved
  /// key, and the answering provider is always badged).
  bool get fallbackEnabled =>
      _hive.getSetting<bool>(AppConstants.keyCloudFallbackEnabled,
          defaultValue: true) ??
      true;

  Future<void> setFallbackEnabled(bool enabled) async {
    await _hive.setSetting(AppConstants.keyCloudFallbackEnabled, enabled);
    usageVersion.value++;
  }

  /// The user's ordered fallback providers (canonical order until
  /// they reorder it in the Cloud tab).
  List<String> get fallbackOrder => normalizeFallbackOrder(
      _hive.getSetting<List>(AppConstants.keyCloudFallbackOrder));

  Future<void> setFallbackOrder(List<String> order) async {
    await _hive.setSetting(
        AppConstants.keyCloudFallbackOrder, normalizeFallbackOrder(order));
    usageVersion.value++;
  }

  /// True when [provider] has everything it needs to answer.
  bool isProviderConfigured(String provider) {
    if (provider == 'custom') {
      final baseUrl =
          _hive.getSetting(AppConstants.keyCustomCloudBaseUrl) ?? '';
      return _keyForProvider(provider).isNotEmpty &&
          modelNameForProvider(provider, _hive).isNotEmpty &&
          baseUrl.isNotEmpty;
    }
    return _keyForProvider(provider).isNotEmpty;
  }

  /// The local usage counter: provider|model → entry. Counts only,
  /// never cost.
  Map<String, CloudUsageEntry> get usageTable {
    final raw = _hive.getSetting<Map>(AppConstants.keyCloudUsage);
    if (raw == null) return {};
    return {
      for (final e in raw.entries)
        if (e.value is Map) '${e.key}': CloudUsageEntry.fromMap(e.value as Map),
    };
  }

  Future<void> _recordUsage({
    required String provider,
    required bool ok,
    required String promptText,
    required String replyText,
  }) async {
    final table = recordUsage(
      usageTable,
      provider: provider,
      model: modelNameForProvider(provider, _hive),
      ok: ok,
      tokensIn: _attemptTokensIn,
      tokensOut: _attemptTokensOut,
      promptText: promptText,
      replyText: replyText,
    );
    await _hive.setSetting(AppConstants.keyCloudUsage,
        {for (final e in table.entries) e.key: e.value.toMap()});
    usageVersion.value++;
  }

  /// Tests a saved key against the provider's model-list endpoint:
  /// validates the key without generating (no tokens spent). The
  /// key itself is never returned, logged or shown.
  Future<({bool ok, String detail})> testProviderKey(String provider) async {
    if (!isProviderConfigured(provider)) {
      return (ok: false, detail: 'No key saved for this provider.');
    }
    final key = _keyForProvider(provider);
    final (url, headers) = switch (provider) {
      'anthropic' => (
          'https://api.anthropic.com/v1/models',
          {'x-api-key': key, 'anthropic-version': '2023-06-01'}
        ),
      'google' => (AppConstants.googleEndpoint, {'x-goog-api-key': key}),
      'kimi' => (
          'https://api.moonshot.ai/v1/models',
          {'Authorization': 'Bearer $key'}
        ),
      'openrouter' => (
          '${AppConstants.openRouterEndpoint}/models',
          {'Authorization': 'Bearer $key'}
        ),
      'deepseek' => (
          '${AppConstants.deepSeekEndpoint}/models',
          {'Authorization': 'Bearer $key'}
        ),
      'groq' => (
          '${AppConstants.groqEndpoint}/models',
          {'Authorization': 'Bearer $key'}
        ),
      'cerebras' => (
          '${AppConstants.cerebrasEndpoint}/models',
          {'Authorization': 'Bearer $key'}
        ),
      'mistral' => (
          '${AppConstants.mistralEndpoint}/models',
          {'Authorization': 'Bearer $key'}
        ),
      'nvidia' => (
          '${AppConstants.nvidiaEndpoint}/models',
          {'Authorization': 'Bearer $key'}
        ),
      'custom' => (
          '${(_hive.getSetting(AppConstants.keyCustomCloudBaseUrl) ?? '').toString().replaceAll(RegExp(r'/+$'), '')}/models',
          {'Authorization': 'Bearer $key'}
        ),
      _ => (
          'https://api.openai.com/v1/models',
          {'Authorization': 'Bearer $key'}
        ),
    };
    try {
      final response = await http
          .get(Uri.parse(_endpointFor('test:$provider', url)), headers: headers)
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 200) {
        return (ok: true, detail: 'Key works — provider answered.');
      }
      if (response.statusCode == 401 || response.statusCode == 403) {
        return (
          ok: false,
          detail: 'Key rejected (${response.statusCode}). Check the key.'
        );
      }
      if (response.statusCode == 429) {
        return (
          ok: false,
          detail: 'Rate-limited (429) — key may be fine, try again later.'
        );
      }
      return (ok: false, detail: 'Provider answered ${response.statusCode}.');
    } catch (e) {
      return (ok: false, detail: 'Could not reach the provider — $e');
    }
  }

  String get _provider =>
      _providerOverride ??
      (_hive.getSetting(AppConstants.keyCloudProvider,
              defaultValue: 'openrouter') ??
          'openrouter');

  String get _apiKey => _keyForProvider(_provider);

  /// The saved key for one provider id, or '' when none is saved.
  /// The same switch backs [_apiKey] so the two can never disagree
  /// about which Hive key belongs to which provider.
  String _keyForProvider(String provider) {
    switch (provider) {
      case 'anthropic':
        return _hive.getSetting(AppConstants.keyAnthropicKey) ?? '';
      case 'google':
        return _hive.getSetting(AppConstants.keyGoogleKey) ?? '';
      case 'kimi':
        return _hive.getSetting(AppConstants.keyKimiKey) ?? '';
      case 'stability':
        return _hive.getSetting(AppConstants.keyStabilityKey) ?? '';
      case 'nvidia':
        return _hive.getSetting(AppConstants.keyNvidiaKey) ?? '';
      case 'openrouter':
        return _hive.getSetting(AppConstants.keyOpenRouterKey) ?? '';
      case 'deepseek':
        return _hive.getSetting(AppConstants.keyDeepSeekKey) ?? '';
      case 'groq':
        return _hive.getSetting(AppConstants.keyGroqKey) ?? '';
      case 'cerebras':
        return _hive.getSetting(AppConstants.keyCerebrasKey) ?? '';
      case 'mistral':
        return _hive.getSetting(AppConstants.keyMistralKey) ?? '';
      case 'custom':
        return _hive.getSetting(AppConstants.keyCustomCloudKey) ?? '';
      default:
        return _hive.getSetting(AppConstants.keyOpenaiKey) ?? '';
    }
  }

  /// The model name the agent's cloud leg would use for [provider].
  /// The cloud-vision gate ([AgentService] and the chat image warning)
  /// needs the model for the agent's provider, which may differ from
  /// the provider selected in Settings — so the switch lives here,
  /// once, as a static, instead of once per call site.
  static String modelNameForProvider(String provider, HiveService hive) {
    switch (provider) {
      case 'anthropic':
        return hive.getSetting(AppConstants.keyAnthropicModel) ??
            'claude-sonnet-4-6';
      case 'google':
        return hive.getSetting(AppConstants.keyGoogleModel) ??
            'gemini-2.5-flash';
      case 'kimi':
        return hive.getSetting(AppConstants.keyKimiModel) ?? 'kimi-k2.6';
      case 'stability':
        return hive.getSetting(AppConstants.keyStabilityModel) ?? 'sd3.5-flash';
      case 'nvidia':
        return hive.getSetting(AppConstants.keyNvidiaModel) ??
            'meta/llama-3.1-8b-instruct';
      case 'openrouter':
        return hive.getSetting(AppConstants.keyOpenRouterModel) ??
            'openai/gpt-4o-mini';
      case 'deepseek':
        return hive.getSetting(AppConstants.keyDeepSeekModel) ??
            'deepseek-v4-flash';
      case 'groq':
        return hive.getSetting(AppConstants.keyGroqModel) ??
            'openai/gpt-oss-120b';
      case 'cerebras':
        return hive.getSetting(AppConstants.keyCerebrasModel) ?? 'gpt-oss-120b';
      case 'mistral':
        return hive.getSetting(AppConstants.keyMistralModel) ??
            'mistral-small-latest';
      case 'custom':
        return hive.getSetting(AppConstants.keyCustomCloudModel) ?? '';
      default:
        return hive.getSetting(AppConstants.keyOpenaiModel) ?? 'gpt-5.2';
    }
  }

  /// True when a cloud model name is one of the known vision models
  /// (a name carrying 'vision' or '-vl', or a known multimodal
  /// family). The single source of truth for "can this cloud model
  /// see images" — the chat image warning and the agent's
  /// vision gate both read it, so the keyword list lives once.
  static bool modelSupportsVision(String modelName) {
    final model = modelName.toLowerCase();
    return model.contains('vision') ||
        model.contains('-vl') ||
        model.contains('gpt-4o') ||
        model.contains('claude-3') ||
        model.contains('gemini') ||
        model.contains('pixtral') ||
        model.contains('llava') ||
        model.contains('omni') ||
        model.contains('mistral-large') ||
        model.contains('mistral-small') ||
        model.contains('mistral-medium');
  }

  /// True when the agent's cloud leg would answer with a model that
  /// can take images: a provider with a saved key exists AND its
  /// model name is a known vision model. False when no provider key
  /// is saved — the agent then has no cloud leg at all.
  bool get agentCloudVisionReady {
    final provider = agentCloudProvider;
    if (provider == null) return false;
    return modelSupportsVision(modelNameForProvider(provider, _hive));
  }

  String get _model => modelNameForProvider(_provider, _hive);

  bool get isConfigured {
    if (_provider == 'custom') {
      final baseUrl =
          _hive.getSetting(AppConstants.keyCustomCloudBaseUrl) ?? '';
      return _apiKey.isNotEmpty && _model.isNotEmpty && baseUrl.isNotEmpty;
    }
    return _apiKey.isNotEmpty;
  }

  /// The cloud provider the user picked as their cloud model in the
  /// model picker, or null when they never picked one. Persisted, so
  /// the pick survives restarts.
  String? get agentPickedProvider {
    final picked = _hive.getSetting(AppConstants.keyAgentCloudProvider) ?? '';
    return picked.isEmpty ? null : picked;
  }

  /// Remember the user's picked cloud provider. The agent brain's
  /// cloud calls use it first (when its key is saved); picking a
  /// local model leaves it alone, so the pick is still there when
  /// the user goes back to cloud.
  Future<void> setAgentProvider(String provider) async {
    await _hive.setSetting(AppConstants.keyAgentCloudProvider, provider);
  }

  /// The cloud provider the agent brain escalates to: the provider
  /// the user picked as their cloud model when its key is saved,
  /// otherwise Groq when its key is saved, otherwise the provider
  /// selected in Settings. Null when none has a saved key — the
  /// agent then reports that plainly.
  String? get agentCloudProvider {
    final picked = agentPickedProvider;
    if (picked != null && _keyForProvider(picked).isNotEmpty) {
      return picked;
    }
    final groqKey = _hive.getSetting(AppConstants.keyGroqKey) ?? '';
    if (groqKey.isNotEmpty) return 'groq';
    return isConfigured ? _provider : null;
  }

  /// Sends one message with [provider] instead of the provider selected
  /// in Settings, without changing the saved setting. Used by the agent
  /// brain's cloud escalation.
  Future<String> sendMessageAs(
    String provider, {
    required List<Map<String, String>> messages,
    String? imageBase64,
    int? maxTokens,
    List<Map<String, dynamic>>? tools,
  }) async {
    final previous = _providerOverride;
    _providerOverride = provider;
    try {
      return await sendMessage(
          messages: messages,
          imageBase64: imageBase64,
          maxTokens: maxTokens,
          tools: tools);
    } finally {
      _providerOverride = previous;
    }
  }

  http.Client? _activeStreamClient;

  // Without timeouts a stalled connection (captive Wi-Fi, a hung custom
  // endpoint) leaves the chat loading forever.
  static const _connectTimeout = Duration(seconds: 30);
  static const _responseTimeout = Duration(seconds: 120);

  /// Max gap between streamed chunks. Not const so tests can shorten it.
  static Duration streamIdleTimeout = const Duration(seconds: 60);

  /// Delay before the single retry after a 429, when the response
  /// carries no usable Retry-After header. Not const so tests can
  /// shorten it (same precedent as [streamIdleTimeout]).
  static Duration rateLimitRetryDelay = const Duration(seconds: 2);

  /// Max wait honoring a Retry-After header, so a pathological header
  /// cannot stall the chat.
  static const _rateLimitRetryMaxWait = Duration(seconds: 30);

  /// The wait before retrying a 429: the response's Retry-After
  /// (seconds), clamped to [_rateLimitRetryMaxWait], or
  /// [rateLimitRetryDelay] when the header is absent or invalid.
  static Duration retryDelayFor429(http.Response response) =>
      retryDelayFor429Headers(response.headers);

  /// Same as [retryDelayFor429] but over raw headers, so the streaming
  /// path (which gets a [http.StreamedResponse], not a [http.Response])
  /// can honor Retry-After too.
  static Duration retryDelayFor429Headers(Map<String, String> headers) {
    final raw = headers['retry-after'];
    if (raw != null) {
      final seconds = int.tryParse(raw.trim());
      if (seconds != null && seconds >= 0) {
        final wait = Duration(seconds: seconds);
        return wait <= _rateLimitRetryMaxWait ? wait : _rateLimitRetryMaxWait;
      }
    }
    return rateLimitRetryDelay;
  }

  /// Test-only endpoint overrides (provider id → full endpoint URL),
  /// so unit tests can point a fixed-endpoint provider at a local fake
  /// server. Production code never sets it. Same precedent as
  /// [streamIdleTimeout] above.
  static final Map<String, String> testEndpointOverrides = {};

  /// The endpoint for a fixed-endpoint provider, honoring the
  /// test-only override above.
  static String _endpointFor(String provider, String defaultEndpoint) =>
      testEndpointOverrides[provider] ?? defaultEndpoint;

  /// Shared non-streaming POST for every cloud sender. A 429 means the
  /// request was rejected (rate limit), not processed, so it is safe to
  /// retry once after a short backoff — a TPM quota resets within the
  /// minute, so the retry usually succeeds where the first attempt hit
  /// the limit. Never more than one retry: a second 429 is reported
  /// honestly by the caller.
  Future<http.Response> _post(Uri url,
      {Map<String, String>? headers, Object? body}) async {
    final first = await http
        .post(url, headers: headers, body: body)
        .timeout(_responseTimeout);
    if (first.statusCode != 429) return first;
    final wait = retryDelayFor429(first);
    Get.find<AppLogService>().warning(
        'Cloud API rate-limited (429), retrying once after ${wait.inSeconds}s');
    await Future.delayed(wait);
    return http
        .post(url, headers: headers, body: body)
        .timeout(_responseTimeout);
  }

  /// Aborts the streaming response in progress, if any. Closing the client
  /// drops the connection, so the provider stops generating (and billing).
  void cancel() {
    final client = _activeStreamClient;
    _activeStreamClient = null;
    client?.close();
  }

  /// Send a message to the cloud API. Returns the response text.
  /// [messages] is a list of {role, content} maps forming the conversation.
  /// [imageBase64] is optional for multimodal requests.
  Future<String> sendMessage({
    required List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens,
    void Function(String token)? onToken,
    List<Map<String, dynamic>>? tools,
  }) async {
    if (!isConfigured) {
      return 'ERROR: No API key configured for $_provider. Go to Settings.';
    }
    // Fallback chain: primary first, then the user's ordered
    // providers. A 429/outage falls through to the next configured
    // provider; the one that answers is recorded for the badge.
    // Streaming only falls through before the first token — after
    // tokens reached the screen a retry would duplicate them.
    final primary = _provider;
    final chain = fallbackChain(
      primary: primary,
      ordered: fallbackOrder,
      enabled: fallbackEnabled,
      isConfigured: isProviderConfigured,
    );
    final promptText = messages.map((m) => m['content'] ?? '').join('\n');
    var streamedAny = false;
    void trackingToken(String token) {
      streamedAny = true;
      onToken?.call(token);
    }

    var reply = '';
    for (var i = 0; i < chain.length; i++) {
      final provider = chain[i];
      _attemptTokensIn = null;
      _attemptTokensOut = null;
      final previous = _providerOverride;
      _providerOverride = provider;
      try {
        reply = await _sendOnce(
          messages: messages,
          imageBase64: imageBase64,
          temperature: temperature,
          maxTokens: maxTokens,
          onToken: onToken == null ? null : trackingToken,
          tools: tools,
        );
      } finally {
        _providerOverride = previous;
      }
      final ok = !reply.startsWith('ERROR');
      await _recordUsage(
        provider: provider,
        ok: ok,
        promptText: promptText,
        replyText: ok ? reply : '',
      );
      if (ok) {
        lastAnsweredProvider.value = provider;
        lastAnsweredModel.value = modelNameForProvider(provider, _hive);
        if (provider != primary) {
          Get.find<AppLogService>()
              .info('Cloud fallback: ${cloudProviderLabel(primary)} failed, '
                  '${cloudProviderLabel(provider)} answered');
        }
        return reply;
      }
      final canFallThrough =
          i + 1 < chain.length && !streamedAny && shouldFallbackOnError(reply);
      if (!canFallThrough) return reply;
      Get.find<AppLogService>()
          .warning('Cloud ${cloudProviderLabel(provider)} failed '
              '(${reply.split('—').first.trim()}), trying '
              '${cloudProviderLabel(chain[i + 1])}');
    }
    return reply;
  }

  /// One attempt with the currently selected provider (no fallback).
  Future<String> _sendOnce({
    required List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens,
    void Function(String token)? onToken,
    List<Map<String, dynamic>>? tools,
  }) async {
    try {
      if (onToken != null && _provider == 'anthropic') {
        return await _streamAnthropic(
            messages, imageBase64, temperature, maxTokens,
            onToken: onToken, tools: tools);
      }
      if (onToken != null && _provider == 'google') {
        return await _streamGoogle(
            messages, imageBase64, temperature, maxTokens,
            onToken: onToken, tools: tools);
      }
      if (onToken != null && _supportsStreaming) {
        return await _streamOpenAICompatible(
          endpoint: _openAICompatibleEndpoint,
          providerLabel: _providerLabel,
          messages: messages,
          imageBase64: imageBase64,
          temperature: temperature,
          maxTokens: maxTokens,
          extraHeaders: _openAICompatibleExtraHeaders,
          onToken: onToken,
          tools: tools,
        );
      }

      switch (_provider) {
        case 'anthropic':
          return await _sendAnthropic(
              messages, imageBase64, temperature, maxTokens,
              tools: tools);
        case 'google':
          return await _sendGoogle(
              messages, imageBase64, temperature, maxTokens,
              tools: tools);
        case 'kimi':
          return await _sendKimi(messages, imageBase64, temperature, maxTokens,
              tools: tools);
        case 'stability':
          return await _sendStability(messages);
        case 'nvidia':
          return await _sendNvidia(
              messages, imageBase64, temperature, maxTokens,
              tools: tools);
        case 'openrouter':
          return await _sendOpenRouter(
              messages, imageBase64, temperature, maxTokens,
              tools: tools);
        case 'deepseek':
          return await _sendDeepSeek(
              messages, imageBase64, temperature, maxTokens,
              tools: tools);
        case 'groq':
          return await _sendGroq(messages, imageBase64, temperature, maxTokens,
              tools: tools);
        case 'cerebras':
          return await _sendCerebras(
              messages, imageBase64, temperature, maxTokens,
              tools: tools);
        case 'mistral':
          return await _sendMistral(
              messages, imageBase64, temperature, maxTokens,
              tools: tools);
        case 'custom':
          return await _sendCustomOpenAICompatible(
              messages, imageBase64, temperature, maxTokens,
              tools: tools);
        default:
          return await _sendOpenAI(
              messages, imageBase64, temperature, maxTokens,
              tools: tools);
      }
    } on TimeoutException {
      Get.find<AppLogService>().warning('Cloud API request timed out');
      return "ERROR: $_providerLabel didn't respond in time. Check your "
          'connection and try again.';
    } catch (e) {
      Get.find<AppLogService>().error('Cloud API request failed', details: e);
      return 'ERROR: Cloud API request failed — $e';
    }
  }

  bool get _supportsStreaming =>
      _provider == 'openai' ||
      _provider == 'nvidia' ||
      _provider == 'openrouter' ||
      _provider == 'deepseek' ||
      _provider == 'groq' ||
      _provider == 'cerebras' ||
      _provider == 'mistral' ||
      _provider == 'custom' ||
      _provider == 'kimi';

  String get _openAICompatibleEndpoint {
    switch (_provider) {
      case 'nvidia':
        return '${AppConstants.nvidiaEndpoint}/chat/completions';
      case 'openrouter':
        return '${AppConstants.openRouterEndpoint}/chat/completions';
      case 'deepseek':
        return '${AppConstants.deepSeekEndpoint}/chat/completions';
      case 'groq':
        return '${AppConstants.groqEndpoint}/chat/completions';
      case 'cerebras':
        return '${AppConstants.cerebrasEndpoint}/chat/completions';
      case 'mistral':
        return '${AppConstants.mistralEndpoint}/chat/completions';
      case 'custom':
        final baseUrl =
            (_hive.getSetting(AppConstants.keyCustomCloudBaseUrl) ?? '')
                .toString()
                .replaceAll(RegExp(r'/+$'), '');
        return '$baseUrl/chat/completions';
      case 'kimi':
        return AppConstants.kimiEndpoint;
      default:
        return AppConstants.openaiEndpoint;
    }
  }

  String get _providerLabel {
    switch (_provider) {
      case 'nvidia':
        return 'NVIDIA NIM';
      case 'openrouter':
        return 'OpenRouter';
      case 'deepseek':
        return 'DeepSeek';
      case 'groq':
        return 'Groq';
      case 'cerebras':
        return 'Cerebras';
      case 'mistral':
        return 'Mistral';
      case 'custom':
        return _hive.getSetting(AppConstants.keyCustomCloudName) ??
            'Custom API';
      case 'kimi':
        return 'Kimi';
      case 'anthropic':
        return 'Anthropic';
      case 'google':
        return 'Gemini';
      default:
        return 'OpenAI';
    }
  }

  Map<String, String> get _openAICompatibleExtraHeaders {
    if (_provider == 'openrouter') {
      return const {
        'HTTP-Referer': 'https://ai-chat.local',
        'X-Title': 'AI Chat',
      };
    }
    return const {};
  }

  // ─── OpenAI ─────────────────────────────────────

  Future<String> _sendOpenAI(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens, {
    List<Map<String, dynamic>>? tools,
  }) async {
    final apiMessages = <Map<String, dynamic>>[];

    for (final msg in messages) {
      if (msg['role'] == 'user' &&
          imageBase64 != null &&
          msg == messages.last) {
        apiMessages.add({
          'role': 'user',
          'content': [
            {'type': 'text', 'text': msg['content']},
            {
              'type': 'image_url',
              'image_url': {'url': 'data:image/jpeg;base64,$imageBase64'}
            },
          ],
        });
      } else {
        apiMessages.add({'role': msg['role'], 'content': msg['content']});
      }
    }

    final response = await _post(
      Uri.parse(_endpointFor('openai', AppConstants.openaiEndpoint)),
      headers: {
        'Authorization': 'Bearer $_apiKey',
        'Content-Type': 'application/json',
      },
      body: jsonEncode(buildOpenAICompatibleBody(
        model: _model,
        messages: apiMessages,
        temperature: temperature ?? AppConstants.defaultTemperature,
        maxTokens: maxTokens ?? AppConstants.defaultMaxTokens,
        tools: tools,
      )),
    );

    if (response.statusCode != 200) {
      return 'ERROR: OpenAI returned ${response.statusCode} — ${response.body}';
    }

    final data = jsonDecode(response.body);
    if (data is Map) _captureOpenAIUsage(data);
    return extractOpenAICompatibleReply(data as Map);
  }

  // ─── Anthropic ──────────────────────────────────

  /// OpenAI-format tool specs → Anthropic tools
  /// ({name, description, input_schema}).
  static List<Map<String, dynamic>> anthropicTools(
      List<Map<String, dynamic>>? tools) {
    if (tools == null || tools.isEmpty) return const [];
    return [
      for (final tool in tools)
        if (tool['function'] is Map)
          {
            'name': (tool['function'] as Map)['name'],
            'description': (tool['function'] as Map)['description'] ?? '',
            'input_schema': (tool['function'] as Map)['parameters'] ??
                {'type': 'object', 'properties': <String, dynamic>{}},
          },
    ];
  }

  /// Anthropic content blocks → reply text, with tool_use blocks as
  /// the JSON lines the agent parser reads (same shape as the
  /// OpenAI-compatible extractor).
  static String extractAnthropicReply(Map data) {
    final content = data['content'];
    if (content is! List) return '';
    final lines = <String>[];
    for (final block in content) {
      if (block is! Map) continue;
      if (block['type'] == 'tool_use') {
        final name = block['name']?.toString() ?? '';
        if (name.isEmpty) continue;
        final input = block['input'];
        lines.add(jsonEncode({
          'name': name,
          'arguments': input is Map
              ? Map<String, dynamic>.from(input)
              : <String, dynamic>{},
        }));
      } else if (block['type'] == 'text') {
        final text = block['text']?.toString() ?? '';
        if (text.isNotEmpty) lines.add(text);
      }
    }
    return lines.join('\n');
  }

  Map<String, dynamic> _anthropicBody(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens, {
    List<Map<String, dynamic>>? tools,
    bool stream = false,
  }) {
    String? systemMsg;
    final apiMessages = <Map<String, dynamic>>[];
    for (final msg in messages) {
      if (msg['role'] == 'system') {
        systemMsg = msg['content'];
        continue;
      }
      if (msg['role'] == 'user' &&
          imageBase64 != null &&
          msg == messages.last) {
        apiMessages.add({
          'role': 'user',
          'content': [
            {
              'type': 'image',
              'source': {
                'type': 'base64',
                'media_type': 'image/jpeg',
                'data': imageBase64,
              }
            },
            {'type': 'text', 'text': msg['content']},
          ],
        });
      } else {
        apiMessages.add({
          'role': msg['role'] == 'assistant' ? 'assistant' : 'user',
          'content': msg['content'],
        });
      }
    }
    final body = <String, dynamic>{
      'model': _model,
      'messages': apiMessages,
      'max_tokens': maxTokens ?? AppConstants.defaultMaxTokens,
      'temperature': temperature ?? AppConstants.defaultTemperature,
    };
    if (systemMsg != null) body['system'] = systemMsg;
    final converted = anthropicTools(tools);
    if (converted.isNotEmpty) body['tools'] = converted;
    if (stream) body['stream'] = true;
    return body;
  }

  void _captureAnthropicUsage(Map data) {
    final usage = data['usage'];
    if (usage is Map) {
      _attemptTokensIn =
          (usage['input_tokens'] as num?)?.toInt() ?? _attemptTokensIn;
      _attemptTokensOut =
          (usage['output_tokens'] as num?)?.toInt() ?? _attemptTokensOut;
    }
  }

  Future<String> _sendAnthropic(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens, {
    List<Map<String, dynamic>>? tools,
  }) async {
    final response = await _post(
      Uri.parse(_endpointFor('anthropic', AppConstants.anthropicEndpoint)),
      headers: {
        'x-api-key': _apiKey,
        'anthropic-version': '2023-06-01',
        'Content-Type': 'application/json',
      },
      body: jsonEncode(_anthropicBody(
          messages, imageBase64, temperature, maxTokens,
          tools: tools)),
    );
    if (response.statusCode != 200) {
      return 'ERROR: Anthropic returned ${response.statusCode} — ${response.body}';
    }
    final data = jsonDecode(response.body);
    if (data is Map) _captureAnthropicUsage(data);
    return data is Map ? extractAnthropicReply(data) : '';
  }

  /// Anthropic SSE streaming: text deltas stream to [onToken];
  /// tool_use blocks accumulate and return as JSON lines at the end
  /// (the agent parser's shape), exactly like the one-shot path.
  Future<String> _streamAnthropic(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens, {
    required void Function(String token) onToken,
    List<Map<String, dynamic>>? tools,
  }) async {
    for (var attempt = 0;; attempt++) {
      final client = http.Client();
      _activeStreamClient = client;
      try {
        final request = http.Request(
            'POST',
            Uri.parse(
                _endpointFor('anthropic', AppConstants.anthropicEndpoint)));
        request.headers.addAll({
          'x-api-key': _apiKey,
          'anthropic-version': '2023-06-01',
          'Content-Type': 'application/json',
          'Accept': 'text/event-stream',
        });
        request.body = jsonEncode(_anthropicBody(
            messages, imageBase64, temperature, maxTokens,
            tools: tools, stream: true));
        final response = await client.send(request).timeout(_connectTimeout);
        if (response.statusCode == 429 && attempt == 0) {
          final wait = retryDelayFor429Headers(response.headers);
          await response.stream.bytesToString();
          await Future.delayed(wait);
          continue;
        }
        if (response.statusCode != 200) {
          final body = await response.stream.bytesToString();
          return 'ERROR: Anthropic returned ${response.statusCode} — $body';
        }
        final buffer = StringBuffer();
        final toolCalls = <int, ({String name, StringBuffer json})>{};
        var finished = false;
        String? streamError;
        final lines = response.stream
            .timeout(streamIdleTimeout)
            .transform(utf8.decoder)
            .transform(const LineSplitter());
        await for (final line in lines) {
          final trimmed = line.trim();
          if (!trimmed.startsWith('data:')) continue;
          Map? data;
          try {
            final decoded = jsonDecode(trimmed.substring(5).trim());
            if (decoded is Map) data = decoded;
          } catch (_) {
            continue;
          }
          if (data == null) continue;
          switch (data['type']) {
            case 'message_start':
              final message = data['message'];
              if (message is Map) _captureAnthropicUsage(message);
            case 'message_delta':
              _captureAnthropicUsage(data);
            case 'content_block_start':
              final block = data['content_block'];
              final index = (data['index'] as num?)?.toInt() ?? 0;
              if (block is Map && block['type'] == 'tool_use') {
                toolCalls[index] = (
                  name: block['name']?.toString() ?? '',
                  json: StringBuffer(),
                );
              }
            case 'content_block_delta':
              final delta = data['delta'];
              final index = (data['index'] as num?)?.toInt() ?? 0;
              if (delta is Map && delta['type'] == 'text_delta') {
                final token = delta['text']?.toString() ?? '';
                if (token.isNotEmpty) {
                  buffer.write(token);
                  onToken(token);
                }
              } else if (delta is Map && delta['type'] == 'input_json_delta') {
                toolCalls[index]
                    ?.json
                    .write(delta['partial_json']?.toString() ?? '');
              }
            case 'message_stop':
              finished = true;
            case 'error':
              final error = data['error'];
              streamError =
                  error is Map ? '${error['message'] ?? error}' : '$error';
          }
        }
        final text = buffer.toString();
        if (streamError != null) {
          return text.isEmpty
              ? 'ERROR: Anthropic returned an error — $streamError'
              : '$text\n\n⚠️ Anthropic stopped with an error: $streamError';
        }
        final callLines = <String>[];
        for (final call in toolCalls.values) {
          if (call.name.isEmpty) continue;
          dynamic args;
          try {
            args = jsonDecode(call.json.toString());
          } catch (_) {
            args = <String, dynamic>{};
          }
          callLines.add(jsonEncode({
            'name': call.name,
            'arguments': args is Map ? Map<String, dynamic>.from(args) : {},
          }));
        }
        if (callLines.isNotEmpty) {
          return [if (text.isNotEmpty) text, ...callLines].join('\n');
        }
        if (text.isEmpty) {
          return 'ERROR: Anthropic returned an empty response.';
        }
        if (!finished) {
          return '$text\n\n⚠️ The response was cut off before it finished.';
        }
        return text;
      } finally {
        if (identical(_activeStreamClient, client)) {
          _activeStreamClient = null;
        }
        client.close();
      }
    }
  }

  // ─── Google Gemini ──────────────────────────────

  /// OpenAI-format tool specs → Gemini functionDeclarations.
  static List<Map<String, dynamic>> geminiTools(
      List<Map<String, dynamic>>? tools) {
    if (tools == null || tools.isEmpty) return const [];
    final declarations = [
      for (final tool in tools)
        if (tool['function'] is Map)
          {
            'name': (tool['function'] as Map)['name'],
            'description': (tool['function'] as Map)['description'] ?? '',
            'parameters': (tool['function'] as Map)['parameters'] ??
                {'type': 'object', 'properties': <String, dynamic>{}},
          },
    ];
    if (declarations.isEmpty) return const [];
    return [
      {'functionDeclarations': declarations}
    ];
  }

  /// Gemini candidate parts → reply text, with functionCall parts
  /// as the JSON lines the agent parser reads.
  static String extractGeminiReply(Map data) {
    final candidates = data['candidates'];
    if (candidates is! List || candidates.isEmpty) return '';
    final content = (candidates.first as Map?)?['content'];
    final parts = content is Map ? content['parts'] : null;
    if (parts is! List) return '';
    final lines = <String>[];
    for (final part in parts) {
      if (part is! Map) continue;
      final call = part['functionCall'];
      if (call is Map) {
        final name = call['name']?.toString() ?? '';
        if (name.isEmpty) continue;
        final args = call['args'];
        lines.add(jsonEncode({
          'name': name,
          'arguments': args is Map
              ? Map<String, dynamic>.from(args)
              : <String, dynamic>{},
        }));
      } else {
        final text = part['text']?.toString() ?? '';
        if (text.isNotEmpty) lines.add(text);
      }
    }
    return lines.join('\n');
  }

  Map<String, dynamic> _geminiBody(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens, {
    List<Map<String, dynamic>>? tools,
  }) {
    String? systemMsg;
    final contents = <Map<String, dynamic>>[];
    for (final msg in messages) {
      if (msg['role'] == 'system') {
        systemMsg = msg['content'];
        continue;
      }
      final parts = <Map<String, dynamic>>[
        {'text': msg['content'] ?? ''},
      ];
      if (msg['role'] == 'user' &&
          imageBase64 != null &&
          msg == messages.last) {
        parts.add({
          'inline_data': {
            'mime_type': 'image/jpeg',
            'data': imageBase64,
          }
        });
      }
      contents.add({
        'role': msg['role'] == 'assistant' ? 'model' : 'user',
        'parts': parts,
      });
    }
    final body = <String, dynamic>{
      'contents': contents,
      'generationConfig': {
        'temperature': temperature ?? AppConstants.defaultTemperature,
        'maxOutputTokens': maxTokens ?? AppConstants.defaultMaxTokens,
      },
    };
    if (systemMsg != null && systemMsg.isNotEmpty) {
      body['systemInstruction'] = {
        'parts': [
          {'text': systemMsg}
        ]
      };
    }
    final converted = geminiTools(tools);
    if (converted.isNotEmpty) body['tools'] = converted;
    return body;
  }

  void _captureGeminiUsage(Map data) {
    final usage = data['usageMetadata'];
    if (usage is Map) {
      _attemptTokensIn =
          (usage['promptTokenCount'] as num?)?.toInt() ?? _attemptTokensIn;
      _attemptTokensOut =
          (usage['candidatesTokenCount'] as num?)?.toInt() ?? _attemptTokensOut;
    }
  }

  String get _geminiUrl {
    final override = testEndpointOverrides['google'];
    if (override != null) return override;
    return '${AppConstants.googleEndpoint}/$_model:generateContent';
  }

  Future<String> _sendGoogle(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens, {
    List<Map<String, dynamic>>? tools,
  }) async {
    // Key goes in a header, not the URL, so it can't leak via exception
    // messages (http's ClientException includes the full URI).
    final response = await _post(
      Uri.parse(_geminiUrl),
      headers: {
        'Content-Type': 'application/json',
        'x-goog-api-key': _apiKey,
      },
      body: jsonEncode(_geminiBody(
          messages, imageBase64, temperature, maxTokens,
          tools: tools)),
    );
    if (response.statusCode != 200) {
      return 'ERROR: Google returned ${response.statusCode} — ${response.body}';
    }
    final data = jsonDecode(response.body);
    if (data is Map) _captureGeminiUsage(data);
    return data is Map ? extractGeminiReply(data) : '';
  }

  /// Gemini SSE streaming (streamGenerateContent?alt=sse): text
  /// parts stream to [onToken]; functionCall parts return as JSON
  /// lines at the end, like the one-shot path.
  Future<String> _streamGoogle(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens, {
    required void Function(String token) onToken,
    List<Map<String, dynamic>>? tools,
  }) async {
    final url = testEndpointOverrides['google'] ??
        '${AppConstants.googleEndpoint}/$_model:streamGenerateContent?alt=sse';
    for (var attempt = 0;; attempt++) {
      final client = http.Client();
      _activeStreamClient = client;
      try {
        final request = http.Request('POST', Uri.parse(url));
        request.headers.addAll({
          'Content-Type': 'application/json',
          'x-goog-api-key': _apiKey,
          'Accept': 'text/event-stream',
        });
        request.body = jsonEncode(_geminiBody(
            messages, imageBase64, temperature, maxTokens,
            tools: tools));
        final response = await client.send(request).timeout(_connectTimeout);
        if (response.statusCode == 429 && attempt == 0) {
          final wait = retryDelayFor429Headers(response.headers);
          await response.stream.bytesToString();
          await Future.delayed(wait);
          continue;
        }
        if (response.statusCode != 200) {
          final body = await response.stream.bytesToString();
          return 'ERROR: Google returned ${response.statusCode} — $body';
        }
        final buffer = StringBuffer();
        final callLines = <String>[];
        String? streamError;
        final lines = response.stream
            .timeout(streamIdleTimeout)
            .transform(utf8.decoder)
            .transform(const LineSplitter());
        await for (final line in lines) {
          final trimmed = line.trim();
          if (!trimmed.startsWith('data:')) continue;
          Map? data;
          try {
            final decoded = jsonDecode(trimmed.substring(5).trim());
            if (decoded is Map) data = decoded;
          } catch (_) {
            continue;
          }
          if (data == null) continue;
          if (data['error'] != null) {
            final error = data['error'];
            streamError =
                error is Map ? '${error['message'] ?? error}' : '$error';
            break;
          }
          _captureGeminiUsage(data);
          final reply = extractGeminiReply(data);
          for (final part in reply.split('\n')) {
            if (part.startsWith('{"name"')) {
              callLines.add(part);
            } else if (part.isNotEmpty) {
              buffer.write(part);
              onToken(part);
            }
          }
        }
        final text = buffer.toString();
        if (streamError != null) {
          return text.isEmpty
              ? 'ERROR: Google returned an error — $streamError'
              : '$text\n\n⚠️ Google stopped with an error: $streamError';
        }
        if (callLines.isNotEmpty) {
          return [if (text.isNotEmpty) text, ...callLines].join('\n');
        }
        if (text.isEmpty) {
          return 'ERROR: Google returned an empty response.';
        }
        return text;
      } finally {
        if (identical(_activeStreamClient, client)) {
          _activeStreamClient = null;
        }
        client.close();
      }
    }
  }

  // ─── Kimi (Moonshot AI — OpenAI-compatible) ─────

  Future<String> _sendKimi(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens, {
    List<Map<String, dynamic>>? tools,
  }) async {
    final apiMessages = <Map<String, dynamic>>[];

    for (final msg in messages) {
      apiMessages.add({'role': msg['role'], 'content': msg['content']});
    }

    final response = await _post(
      Uri.parse(_endpointFor('kimi', AppConstants.kimiEndpoint)),
      headers: {
        'Authorization': 'Bearer $_apiKey',
        'Content-Type': 'application/json',
      },
      body: jsonEncode(buildOpenAICompatibleBody(
        model: _model,
        messages: apiMessages,
        temperature: temperature ?? AppConstants.defaultTemperature,
        maxTokens: maxTokens ?? AppConstants.defaultMaxTokens,
        tools: tools,
      )),
    );

    if (response.statusCode != 200) {
      return 'ERROR: Kimi returned ${response.statusCode} — ${response.body}';
    }

    final data = jsonDecode(response.body);
    if (data is Map) _captureOpenAIUsage(data);
    return extractOpenAICompatibleReply(data as Map);
  }

  Future<String> _sendNvidia(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens, {
    List<Map<String, dynamic>>? tools,
  }) async {
    final apiMessages = <Map<String, dynamic>>[];

    for (final msg in messages) {
      if (msg['role'] == 'user' &&
          imageBase64 != null &&
          msg == messages.last) {
        apiMessages.add({
          'role': 'user',
          'content': [
            {'type': 'text', 'text': msg['content']},
            {
              'type': 'image_url',
              'image_url': {'url': 'data:image/jpeg;base64,$imageBase64'}
            },
          ],
        });
      } else {
        apiMessages.add({'role': msg['role'], 'content': msg['content']});
      }
    }

    final response = await _post(
      Uri.parse(_endpointFor(
          'nvidia', '${AppConstants.nvidiaEndpoint}/chat/completions')),
      headers: {
        'Authorization': 'Bearer $_apiKey',
        'Content-Type': 'application/json',
      },
      body: jsonEncode(buildOpenAICompatibleBody(
        model: _model,
        messages: apiMessages,
        temperature: temperature ?? AppConstants.defaultTemperature,
        maxTokens: maxTokens ?? AppConstants.defaultMaxTokens,
        tools: tools,
      )),
    );

    if (response.statusCode != 200) {
      return 'ERROR: NVIDIA NIM returned ${response.statusCode} — ${response.body}';
    }

    final data = jsonDecode(response.body);
    if (data is Map) _captureOpenAIUsage(data);
    return extractOpenAICompatibleReply(data as Map);
  }

  Future<String> _sendOpenRouter(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens, {
    List<Map<String, dynamic>>? tools,
  }) async {
    return _sendOpenAICompatible(
      endpoint: '${AppConstants.openRouterEndpoint}/chat/completions',
      providerLabel: 'OpenRouter',
      messages: messages,
      imageBase64: imageBase64,
      temperature: temperature,
      maxTokens: maxTokens,
      extraHeaders: const {
        'HTTP-Referer': 'https://ai-chat.local',
        'X-Title': 'AI Chat',
      },
      tools: tools,
    );
  }

  Future<String> _sendDeepSeek(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens, {
    List<Map<String, dynamic>>? tools,
  }) async {
    return _sendOpenAICompatible(
      endpoint: '${AppConstants.deepSeekEndpoint}/chat/completions',
      providerLabel: 'DeepSeek',
      messages: messages,
      imageBase64: imageBase64,
      temperature: temperature,
      maxTokens: maxTokens,
      tools: tools,
    );
  }

  // ─── Groq (OpenAI-compatible, free tier) ─────

  Future<String> _sendGroq(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens, {
    List<Map<String, dynamic>>? tools,
  }) async {
    return _sendOpenAICompatible(
      endpoint: '${AppConstants.groqEndpoint}/chat/completions',
      providerLabel: 'Groq',
      messages: messages,
      imageBase64: imageBase64,
      temperature: temperature,
      maxTokens: maxTokens,
      tools: tools,
    );
  }

  // ─── Cerebras (OpenAI-compatible, free trial) ─

  Future<String> _sendCerebras(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens, {
    List<Map<String, dynamic>>? tools,
  }) async {
    return _sendOpenAICompatible(
      endpoint: '${AppConstants.cerebrasEndpoint}/chat/completions',
      providerLabel: 'Cerebras',
      messages: messages,
      imageBase64: imageBase64,
      temperature: temperature,
      maxTokens: maxTokens,
      tools: tools,
    );
  }

  // ─── Mistral (OpenAI-compatible, pay-as-you-go) ─

  Future<String> _sendMistral(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens, {
    List<Map<String, dynamic>>? tools,
  }) async {
    return _sendOpenAICompatible(
      endpoint: '${AppConstants.mistralEndpoint}/chat/completions',
      providerLabel: 'Mistral',
      messages: messages,
      imageBase64: imageBase64,
      temperature: temperature,
      maxTokens: maxTokens,
      tools: tools,
    );
  }

  Future<String> _sendCustomOpenAICompatible(
    List<Map<String, String>> messages,
    String? imageBase64,
    double? temperature,
    int? maxTokens, {
    List<Map<String, dynamic>>? tools,
  }) async {
    final baseUrl = (_hive.getSetting(AppConstants.keyCustomCloudBaseUrl) ?? '')
        .toString()
        .replaceAll(RegExp(r'/+$'), '');
    return _sendOpenAICompatible(
      endpoint: '$baseUrl/chat/completions',
      providerLabel:
          _hive.getSetting(AppConstants.keyCustomCloudName) ?? 'Custom API',
      messages: messages,
      imageBase64: imageBase64,
      temperature: temperature,
      maxTokens: maxTokens,
      tools: tools,
    );
  }

  Future<String> _sendOpenAICompatible({
    required String endpoint,
    required String providerLabel,
    required List<Map<String, String>> messages,
    required String? imageBase64,
    required double? temperature,
    required int? maxTokens,
    Map<String, String> extraHeaders = const {},
    List<Map<String, dynamic>>? tools,
  }) async {
    final apiMessages = <Map<String, dynamic>>[];

    apiMessages.addAll(_buildOpenAICompatibleMessages(messages, imageBase64));

    final body = buildOpenAICompatibleBody(
      model: _model,
      messages: apiMessages,
      temperature: temperature ?? AppConstants.defaultTemperature,
      maxTokens: maxTokens ?? AppConstants.defaultMaxTokens,
      tools: tools,
    );

    final response = await _post(
      Uri.parse(endpoint),
      headers: {
        'Authorization': 'Bearer $_apiKey',
        'Content-Type': 'application/json',
        ...extraHeaders,
      },
      body: jsonEncode(body),
    );

    if (response.statusCode != 200) {
      return 'ERROR: $providerLabel returned ${response.statusCode} — ${response.body}';
    }

    final data = jsonDecode(response.body);
    if (data is Map) _captureOpenAIUsage(data);
    return extractOpenAICompatibleReply(data as Map);
  }

  void _captureOpenAIUsage(Map data) {
    final usage = data['usage'];
    if (usage is Map) {
      _attemptTokensIn =
          (usage['prompt_tokens'] as num?)?.toInt() ?? _attemptTokensIn;
      _attemptTokensOut =
          (usage['completion_tokens'] as num?)?.toInt() ?? _attemptTokensOut;
    }
  }

  /// Builds the OpenAI-compatible request body. When [tools] is
  /// non-empty, adds `tools` and `tool_choice: "auto"`; when absent
  /// the body is identical to the pre-tools shape (no extra keys).
  static Map<String, dynamic> buildOpenAICompatibleBody({
    required String model,
    required List<Map<String, dynamic>> messages,
    required double temperature,
    required int maxTokens,
    List<Map<String, dynamic>>? tools,
    bool stream = false,
  }) {
    final body = <String, dynamic>{
      'model': model,
      'messages': messages,
      'temperature': temperature,
      'max_tokens': maxTokens,
    };
    if (stream) body['stream'] = true;
    if (tools != null && tools.isNotEmpty) {
      body['tools'] = tools;
      body['tool_choice'] = 'auto';
    }
    return body;
  }

  /// Extracts the assistant reply text. When the message carries
  /// `tool_calls`, converts each to the JSON the agent parser reads
  /// (`{"name":"<name>","arguments":{...}}`). Otherwise returns the
  /// text content (or '').
  static String extractOpenAICompatibleReply(Map data) {
    final choices = data['choices'];
    if (choices is! List || choices.isEmpty) return '';
    final choice = choices.first;
    if (choice is! Map) return '';
    final message = choice['message'];
    if (message is! Map) return '';
    final toolCalls = message['tool_calls'];
    if (toolCalls is List && toolCalls.isNotEmpty) {
      final lines = <String>[];
      for (final call in toolCalls) {
        if (call is! Map) continue;
        final function = call['function'];
        if (function is! Map) continue;
        final name = function['name']?.toString() ?? '';
        if (name.isEmpty) continue;
        final rawArgs = function['arguments'];
        dynamic args;
        if (rawArgs is String) {
          try {
            args = jsonDecode(rawArgs);
          } catch (_) {
            args = <String, dynamic>{};
          }
        } else if (rawArgs is Map) {
          args = Map<String, dynamic>.from(rawArgs);
        } else {
          args = <String, dynamic>{};
        }
        lines.add(jsonEncode({'name': name, 'arguments': args}));
      }
      if (lines.isNotEmpty) return lines.join('\n');
    }
    return message['content']?.toString() ?? '';
  }

  Future<String> _streamOpenAICompatible({
    required String endpoint,
    required String providerLabel,
    required List<Map<String, String>> messages,
    required String? imageBase64,
    required double? temperature,
    required int? maxTokens,
    required void Function(String token) onToken,
    Map<String, String> extraHeaders = const {},
    List<Map<String, dynamic>>? tools,
  }) async {
    // Built fresh per attempt: a sent http.Request cannot be re-sent,
    // so the 429 retry below needs a new request each time.
    http.Request buildRequest() {
      final request = http.Request('POST', Uri.parse(endpoint));
      request.headers.addAll({
        'Authorization': 'Bearer $_apiKey',
        'Content-Type': 'application/json',
        'Accept': 'text/event-stream',
        ...extraHeaders,
      });
      request.body = jsonEncode(buildOpenAICompatibleBody(
        model: _model,
        messages: _buildOpenAICompatibleMessages(messages, imageBase64),
        temperature: temperature ?? AppConstants.defaultTemperature,
        maxTokens: maxTokens ?? AppConstants.defaultMaxTokens,
        tools: tools,
        stream: true,
      ));
      return request;
    }

    // Same single-retry rule as the non-streaming [_post]: a 429 means
    // the request was rejected, not processed, so retrying once after
    // the Retry-After backoff is safe. A second 429 is reported
    // honestly. Only the pre-body status is retried — once tokens have
    // streamed, a retry would duplicate them.
    for (var attempt = 0;; attempt++) {
      final client = http.Client();
      _activeStreamClient = client;
      try {
        final response =
            await client.send(buildRequest()).timeout(_connectTimeout);
        if (response.statusCode == 429 && attempt == 0) {
          final wait = retryDelayFor429Headers(response.headers);
          Get.find<AppLogService>().warning(
              'Cloud API rate-limited (429), retrying stream once after ${wait.inSeconds}s');
          await response.stream.bytesToString();
          await Future.delayed(wait);
          continue;
        }
        if (response.statusCode != 200) {
          final body = await response.stream.bytesToString();
          return 'ERROR: $providerLabel returned ${response.statusCode} — $body';
        }

        final buffer = StringBuffer();
        final lines = response.stream
            .timeout(streamIdleTimeout)
            .transform(utf8.decoder)
            .transform(const LineSplitter());

        // Providers can fail after the 200 (rate limits, moderation, upstream
        // errors) by sending an error event, or just drop the connection. Track
        // both so they aren't shown as a normal, complete reply.
        var finished = false;
        String? streamError;

        await for (final line in lines) {
          final trimmed = line.trim();
          if (trimmed.isEmpty || !trimmed.startsWith('data:')) continue;

          final payload = trimmed.substring(5).trim();
          if (payload == '[DONE]') {
            finished = true;
            break;
          }

          Map? data;
          try {
            final decoded = jsonDecode(payload);
            if (decoded is Map) data = decoded;
          } catch (_) {
            continue; // Malformed keep-alive chunk.
          }
          if (data == null) continue;
          _captureOpenAIUsage(data);

          final error = data['error'];
          if (error != null) {
            streamError = error is Map
                ? '${error['message'] ?? error['code'] ?? error}'
                : '$error';
            break;
          }

          final choices = data['choices'];
          final choice =
              choices is List && choices.isNotEmpty ? choices.first : null;
          if (choice is! Map) continue;
          if (choice['finish_reason'] != null) finished = true;
          final delta = choice['delta'];
          final token = delta is Map ? delta['content']?.toString() : null;
          if (token != null && token.isNotEmpty) {
            buffer.write(token);
            onToken(token);
          }
        }

        final text = buffer.toString();
        if (streamError != null) {
          return text.isEmpty
              ? 'ERROR: $providerLabel returned an error — $streamError'
              : '$text\n\n⚠️ $providerLabel stopped with an error: $streamError';
        }
        if (text.isEmpty) {
          return 'ERROR: $providerLabel returned an empty response.';
        }
        if (!finished) {
          return '$text\n\n⚠️ The response was cut off before it finished.';
        }
        return text;
      } finally {
        if (identical(_activeStreamClient, client)) {
          _activeStreamClient = null;
        }
        client.close();
      }
    }
  }

  List<Map<String, dynamic>> _buildOpenAICompatibleMessages(
    List<Map<String, String>> messages,
    String? imageBase64,
  ) {
    final apiMessages = <Map<String, dynamic>>[];

    for (final msg in messages) {
      if (msg['role'] == 'user' &&
          imageBase64 != null &&
          msg == messages.last) {
        apiMessages.add({
          'role': 'user',
          'content': [
            {'type': 'text', 'text': msg['content']},
            {
              'type': 'image_url',
              'image_url': {'url': 'data:image/jpeg;base64,$imageBase64'}
            },
          ],
        });
      } else {
        apiMessages.add({'role': msg['role'], 'content': msg['content']});
      }
    }

    return apiMessages;
  }

  // ─── Stability AI (Image Generation) ────────────

  Future<String> _sendStability(
    List<Map<String, String>> messages,
  ) async {
    // Extract the latest user prompt for the image generation
    final userMessages = messages.where((m) => m['role'] == 'user').toList();
    if (userMessages.isEmpty) {
      return 'ERROR: No user prompt found for image generation.';
    }

    final prompt = userMessages.last['content'] ?? '';

    // Create a multipart request since stability AI v2beta uses multipart/form-data
    var request = http.MultipartRequest(
        'POST', Uri.parse(AppConstants.stabilityEndpoint));
    request.headers.addAll({
      'Authorization': 'Bearer $_apiKey',
      'Accept': 'application/json',
    });

    request.fields['prompt'] = prompt;
    request.fields['model'] = _model;
    request.fields['output_format'] = 'jpeg';

    final response = await request.send().timeout(_responseTimeout);
    final responseBody =
        await response.stream.bytesToString().timeout(_responseTimeout);

    if (response.statusCode != 200) {
      return 'ERROR: Stability AI returned ${response.statusCode} — $responseBody';
    }

    final data = jsonDecode(responseBody);
    final base64Image = data['image'];
    if (base64Image != null) {
      return '[IMAGE_BASE64]$base64Image';
    }

    return 'ERROR: No image generated.';
  }
}
