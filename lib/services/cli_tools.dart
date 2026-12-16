/// Headless CLI coding tools (opencode, Claude Code) in the Linux guest.
/// Pure Dart — no Flutter, no GetX — unit-testable on its own.
///
/// The agent tools `opencodeRun` and `claudeRun` are thin wrappers
/// around these helpers: the key is read from Hive settings at call
/// time ([AgentService] passes it in), sent to the guest as an
/// environment variable for that one command only, and never written
/// to a file, never persisted, and never logged — the command string
/// itself never reaches the app log (see [AgentService._runCliTool],
/// which sends it straight to the native channel instead of the
/// logging `guestShell` path). A missing key or a missing binary is
/// an honest failure string, never a crash and never a fake success.
///
/// agy has no tool here on purpose: no documented headless/print
/// mode was found for it (its Gemini CLI lineage suggests a
/// possible -p flag, UNCONFIRMED), so the app offers only its
/// Gemini key field in Models → CLI tools and the guest terminal
/// for running it — never a chat tool that would pretend to drive it.
library;

import 'dart:convert';

import 'guest_tools.dart';

/// Argument handling and result parsing for the opencode / Claude
/// Code agent tools.
class CliTools {
  /// Run budget for one headless CLI task. A coding agent run is
  /// not a shell one-liner: it plans, calls tools, and (opencode)
  /// generates a session title — device-proven 2026-12-12 that a
  /// legitimate run exceeded the old 120s ceiling and was killed
  /// with its output discarded. 300s is the native guest session's
  /// own cap, so the Dart side never promises more than the guest
  /// can honour; the model may still ask for less per call.
  static const int defaultTimeoutSeconds = 300;
  static const int maxTimeoutSeconds = 300;

  /// The timeout actually used for a run: the model's request
  /// clamped to [1, maxTimeoutSeconds], defaulting to
  /// [defaultTimeoutSeconds].
  static int clampTimeout(int? requested) =>
      (requested ?? defaultTimeoutSeconds).clamp(1, maxTimeoutSeconds);

  /// Binaries, as installed in the Linux guest.
  static const String opencodeBinary = 'opencode';
  static const String claudeBinary = 'claude';
  static const String agyBinary = 'agy';

  /// The opencode release the Models → CLI tools install button
  /// installs in the guest (verified present 2026-12-08: the glibc
  /// ARM64 tarball, ~79 MB). Pinned: a floating "latest" would let
  /// a release rename break the installer silently. glibc, not
  /// musl: device-proven 2026-12-08 (test t23) that the musl
  /// binary cannot run in the Ubuntu 22.04 guest — it needs the
  /// musl loader (/lib/ld-musl-aarch64.so.1), which the guest does
  /// not have, while the glibc loader is present.
  static const String opencodeVersion = 'v1.19.6';
  static const String opencodeReleaseUrl =
      'https://github.com/anomalyco/opencode/releases/download/'
      'v1.19.6/opencode-linux-arm64.tar.gz';

  /// The official Claude Code and agy installers the Models → CLI
  /// tools install buttons run in the guest. Both verified
  /// 2026-12-06: each script fetched and read, manifests checked
  /// live (Claude Code 2.1.337, linux-arm64 in the manifest,
  /// 411,100,672 B; agy 1.5.25, linux_arm64 tarball, 99,467,579
  /// B). No npm anywhere: the npm route fails on this guest (the
  /// linux-arm64-android package was never published, 404) — both
  /// installers are self-contained native binaries. Neither URL is
  /// pinned to a version: both installers resolve "latest"
  /// themselves (Claude Code via downloads.claude.ai/latest, agy
  /// via its manifest), and both verify checksums (SHA256 / SHA512)
  /// before installing. Both put their launcher at ~/.local/bin
  /// (claude / agy) — NOT on PATH in the guest shell — so each
  /// install script also symlinks it into /usr/local/bin (root's
  /// PATH, same as opencode), which is what the probes below rely
  /// on.
  static const String claudeInstallUrl = 'https://claude.ai/install.sh';
  static const String agyInstallUrl =
      'https://antigravity.google/cli/install.sh';

  /// Paths the detached opencode installer uses in the guest
  /// (same shape as the Chromium installer: script + log + done
  /// marker the UI polls for).
  static const String installScriptPath = '/tmp/opencode-install.sh';
  static const String installLogPath = '/tmp/opencode-install.log';
  static const String installDonePath = '/tmp/opencode-install.done';

  /// Same shape for the Claude Code installer.
  static const String claudeInstallScriptPath = '/tmp/claude-install.sh';
  static const String claudeInstallLogPath = '/tmp/claude-install.log';
  static const String claudeInstallDonePath = '/tmp/claude-install.done';

  /// Same shape for the agy installer.
  static const String agyInstallScriptPath = '/tmp/agy-install.sh';
  static const String agyInstallLogPath = '/tmp/agy-install.log';
  static const String agyInstallDonePath = '/tmp/agy-install.done';

  /// Environment variables the CLIs read their key from, set for one
  /// command only (never exported, never written to a file).
  static const String groqEnvVar = 'GROQ_API_KEY';
  static const String anthropicEnvVar = 'ANTHROPIC_API_KEY';

  /// The env var opencode reads for its OWN API key (opencode.ai/
  /// zen, e.g. opencode/big-pickle) — verified against opencode's
  /// docs (aisdk.rs, Mastra, Docker Agent): the provider reads
  /// OPENCODE_API_KEY with base URL https://opencode.ai/zen/v1.
  /// This is the primary key opencode runs with; the Groq key is
  /// only ever sent when a Groq model is explicitly chosen (t28g —
  /// sending this key to api.groq.com was the t28f 401).
  static const String opencodeEnvVar = 'OPENCODE_API_KEY';

  /// Providers opencode can use besides its own key, in the order
  /// the picker offers them. Each maps to the env var opencode
  /// reads for that provider — passing the key as an env var is
  /// how opencode "sees" the provider. Groq itself is not listed:
  /// it has its own (optional) key slot, and its key is passed as
  /// the primary env var only on a Groq run, or as an extra env var
  /// on an opencode run so opencode still sees Groq too.
  static const List<String> opencodeExtraProviderIds = [
    'google',
    'mistral',
    'openai',
    'anthropic',
    'deepseek',
    'openrouter',
  ];

  static const Map<String, String> opencodeProviderEnvVars = {
    'google': 'GOOGLE_GENERATIVE_AI_API_KEY',
    'mistral': 'MISTRAL_API_KEY',
    'openai': 'OPENAI_API_KEY',
    'anthropic': 'ANTHROPIC_API_KEY',
    'deepseek': 'DEEPSEEK_API_KEY',
    'openrouter': 'OPENROUTER_API_KEY',
  };

  static const Map<String, String> opencodeProviderNames = {
    'google': 'Google',
    'mistral': 'Mistral',
    'openai': 'OpenAI',
    'anthropic': 'Anthropic',
    'deepseek': 'DeepSeek',
    'openrouter': 'OpenRouter',
  };

  /// The env var opencode reads for [provider], or null when
  /// opencode has no such provider (or it is Groq, the primary).
  static String? opencodeProviderEnvVar(String provider) =>
      opencodeProviderEnvVars[provider];

  static String opencodeProviderName(String provider) =>
      opencodeProviderNames[provider] ?? provider;

  /// Longest task the model may send in one call.
  static const int maxTaskChars = 4000;

  /// Longest CLI output handed back to the model: a streamed
  /// `--format json` run is long, and the final answer is at the end.
  static const int maxOutputChars = 3000;

  /// Marker printed by the install probe when the binary is absent.
  /// Only the probe prints it, and only on stdout before the binary
  /// could run.
  static const String notInstalledMarker = 'CLI_NOT_INSTALLED';

  /// Validates [task] for [tool]; returns the full failure string,
  /// or null when the task is fine. The message starts with
  /// "<tool> failed:" so [AgentPlan.looksFailed] marks the step
  /// failed instead of done.
  static String? validateTask(String tool, String task) {
    if (task.trim().isEmpty) return '$tool failed: task is required';
    if (task.length > maxTaskChars) {
      return '$tool failed: task is too long (max $maxTaskChars '
          'characters)';
    }
    return null;
  }

  /// Failure string for a call with no key saved. Names exactly
  /// where to add it — the user enters keys in the app, never sends
  /// them to the agent.
  static String noKeyMessage(String tool, String keyLabel) =>
      '$tool failed: no $keyLabel saved — add it in Models → CLI '
      'tools, then try again.';

  /// Failure string for a call when the binary is not installed in
  /// the guest.
  static String notInstalledMessage(String tool, String binary) =>
      '$tool failed: $binary is not installed in the Linux guest — '
      'install it from Models → CLI tools and try again.';

  /// Markers that mean "this key's usage is exhausted" in a CLI
  /// result (rate limit / quota). The agent retries the same task
  /// with the next saved key only on these — any other failure (bad
  /// task, missing binary, wrong key) fails honestly instead of
  /// burning through the backups. The caller only applies this to
  /// failure results; a successful run that merely mentions a quota
  /// never triggers it.
  static const List<String> _usageExhaustedMarkers = [
    'rate limit',
    'rate_limit',
    'rate-limit',
    'too many requests',
    '429',
    'quota',
    'usage limit',
    'insufficient_quota',
    'exceeded your current quota',
  ];

  /// True when [result] says the key's usage ran out: the signal to
  /// try the next saved key.
  static bool looksLikeUsageExhausted(String result) {
    final lower = result.toLowerCase();
    return _usageExhaustedMarkers.any(lower.contains);
  }

  /// Probe the guest for a working opencode binary: `command -v`
  /// finds it on PATH, `--version` proves it runs (a stale path or
  /// a broken download fails instead of looking installed).
  static String buildOpencodeProbeCommand() =>
      'command -v $opencodeBinary >/dev/null 2>&1 && '
      '$opencodeBinary --version 2>&1';

  /// Probe the guest for a working Claude Code binary, same shape:
  /// the install script symlinks ~/.local/bin/claude into
  /// /usr/local/bin, so `command -v` finds it there.
  static String buildClaudeProbeCommand() =>
      'command -v $claudeBinary >/dev/null 2>&1 && '
      '$claudeBinary --version 2>&1';

  /// Probe the guest for a working agy binary, same shape.
  static String buildAgyProbeCommand() =>
      'command -v $agyBinary >/dev/null 2>&1 && '
      '$agyBinary --version 2>&1';

  /// The detached opencode installer script, one line per entry
  /// (written with printf like the Chromium installer). Downloads
  /// the pinned glibc ARM64 tarball, extracts it, copies the binary
  /// to /usr/local/bin (root's PATH in the guest — the same shell
  /// the `command -v` probe runs in), and leaves its exit code in
  /// the done marker. The copy overwrites any binary already there,
  /// so re-running the installer replaces a stale musl binary left
  /// by the pre-fix installer. Carries no key and no secret of any
  /// kind.
  static List<String> buildOpencodeInstallScript() => [
        '#!/bin/bash',
        'rm -f $installDonePath',
        '( set -e',
        '  cd /tmp',
        '  rm -rf opencode-install opencode.tar.gz',
        '  mkdir -p opencode-install',
        '  curl -fsSL --max-time 600 -o opencode.tar.gz '
            '$opencodeReleaseUrl',
        '  tar -xzf opencode.tar.gz -C opencode-install',
        '  BIN=\$(find opencode-install -name opencode -type f | head -1)',
        '  [ -n "\$BIN" ] || exit 1',
        '  cp "\$BIN" /usr/local/bin/opencode',
        '  chmod +x /usr/local/bin/opencode',
        '  rm -rf opencode-install opencode.tar.gz',
        ') > $installLogPath 2>&1',
        'echo \$? > $installDonePath',
      ];

  /// The detached Claude Code installer script, same shape as
  /// opencode's. Runs Anthropic's official installer (it downloads
  /// the linux-arm64 binary, ~411 MB, verifies its SHA256, and
  /// puts the launcher at ~/.local/bin/claude), then symlinks the
  /// launcher into /usr/local/bin so `command -v` finds it. The
  /// pipe needs pipefail: without it a failed curl would still
  /// exit 0 through the pipe and the install would look done.
  /// Carries no key and no secret of any kind.
  static List<String> buildClaudeInstallScript() => [
        '#!/bin/bash',
        'rm -f $claudeInstallDonePath',
        '( set -e; set -o pipefail',
        '  curl -fsSL --max-time 900 $claudeInstallUrl | bash',
        '  ln -sf "\$HOME/.local/bin/claude" /usr/local/bin/claude',
        ') > $claudeInstallLogPath 2>&1',
        'echo \$? > $claudeInstallDonePath',
      ];

  /// The detached agy installer script, same shape as opencode's.
  /// Runs Google's official installer (it fetches its manifest,
  /// downloads the linux_arm64 tarball, ~95 MB, verifies its
  /// SHA512, and puts the binary at ~/.local/bin/agy), then
  /// symlinks it into /usr/local/bin so `command -v` finds it.
  /// agy has no chat tool by design — this installs the binary
  /// for the Terminal tab only. Carries no key and no secret of
  /// any kind.
  static List<String> buildAgyInstallScript() => [
        '#!/bin/bash',
        'rm -f $agyInstallDonePath',
        '( set -e; set -o pipefail',
        '  curl -fsSL --max-time 600 $agyInstallUrl | bash',
        '  ln -sf "\$HOME/.local/bin/agy" /usr/local/bin/agy',
        ') > $agyInstallLogPath 2>&1',
        'echo \$? > $agyInstallDonePath',
      ];

  /// The model opencode uses for small jobs (session titles):
  /// pinned to its own free hosted model. Left unset, opencode
  /// 1.19.6 defaults the title job to a paid model
  /// (gpt-5.4-nano) and every title fails on a $0 balance —
  /// sessions stay "New session" (device-proven 2026-12-11).
  static const String opencodeSmallModel = defaultOpencodeModel;

  /// Merges `"small_model": [opencodeSmallModel]` into an existing
  /// guest opencode config ([existing] is the raw file text, null
  /// when the file is absent). Pure: no IO, no logging.
  ///
  /// Returns the merged JSON text, or null when nothing should be
  /// written: the key is already set (a user edit wins — never
  /// clobbered), or the existing text is not a JSON object (a
  /// hand-edited jsonc with comments must not be destroyed by a
  /// rewrite that would strip them). An absent or empty file
  /// yields a fresh config carrying only the small_model key;
  /// every other existing key is preserved as-is.
  static String? mergeOpencodeSmallModel(String? existing) {
    final trimmed = existing?.trim() ?? '';
    if (trimmed.isEmpty) {
      return '${jsonEncode({'small_model': opencodeSmallModel})}\n';
    }
    Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, dynamic>) return null;
    if (decoded.containsKey('small_model')) return null;
    decoded['small_model'] = opencodeSmallModel;
    return '${jsonEncode(decoded)}\n';
  }

  /// Guest command that applies [mergeOpencodeSmallModel] in place
  /// to the opencode config the guest user actually reads
  /// ($HOME/.config/opencode/opencode.jsonc, or opencode.json when
  /// only that exists). The merge itself runs in python3 (present
  /// in the guest) with the same rules as the Dart function:
  /// add the key only when absent, preserve every other key,
  /// leave a non-JSON file untouched. Best-effort by design —
  /// the caller ignores the result; a missing python3 or an
  /// unwritable config must never fail an install or a page open.
  /// Carries no key and no secret of any kind.
  static String buildOpencodeConfigEnsureCommand() => 'python3 - <<\'PYEOF\'\n'
      'import json, os\n'
      'base = os.path.expanduser("~/.config/opencode")\n'
      'path = os.path.join(base, "opencode.jsonc")\n'
      'alt = os.path.join(base, "opencode.json")\n'
      'if not os.path.exists(path) and os.path.exists(alt):\n'
      '    path = alt\n'
      'cfg = {}\n'
      'if os.path.exists(path):\n'
      '    try:\n'
      '        with open(path) as f:\n'
      '            cfg = json.load(f)\n'
      '    except Exception:\n'
      '        raise SystemExit(0)\n'
      '    if not isinstance(cfg, dict) or "small_model" in cfg:\n'
      '        raise SystemExit(0)\n'
      'cfg["small_model"] = "$opencodeSmallModel"\n'
      'os.makedirs(base, exist_ok=True)\n'
      'with open(path, "w") as f:\n'
      '    json.dump(cfg, f)\n'
      '    f.write("\\n")\n'
      'PYEOF';

  /// The Groq model opencode runs with when the user has picked one
  /// in Settings → Models (matches SettingsController.groqModel).
  /// It is only a fallback inside a Groq run — never the default
  /// for opencode itself (t28g).
  static const String defaultGroqModel = 'openai/gpt-oss-120b';

  /// The model opencode runs with by default: its own hosted model
  /// (the user's standing rule — opencode/big-pickle ALWAYS for
  /// opencode's own runs).
  static const String defaultOpencodeModel = 'opencode/big-pickle';

  /// The opencode model id for a Groq [model]: `groq/<model>`,
  /// unless the setting already carries the provider prefix. A
  /// blank setting falls back to the default instead of producing
  /// `--model groq/`.
  static String _opencodeModelId(String model) {
    final trimmed = model.trim();
    final base = trimmed.isEmpty ? defaultGroqModel : trimmed;
    return base.startsWith('groq/') ? base : 'groq/$base';
  }

  /// Which provider opencode runs with, from what is actually
  /// saved — pure, no Hive, no logging. [groqModel] is the RAW
  /// stored `groq_model` value (null when the user never picked
  /// one: the code default is NOT an explicit configuration).
  /// A Groq run needs BOTH: an explicitly configured Groq model
  /// AND a saved Groq key. Anything else runs opencode's own
  /// model with the opencode key — so the opencode key is never
  /// sent to api.groq.com (the t28f 401).
  static ({String envVar, String model}) resolveOpencodeRun({
    required String? groqModel,
    required bool hasGroqKey,
  }) {
    final configured = groqModel?.trim() ?? '';
    if (hasGroqKey && configured.isNotEmpty) {
      return (envVar: groqEnvVar, model: _opencodeModelId(configured));
    }
    return (envVar: opencodeEnvVar, model: defaultOpencodeModel);
  }

  /// One-time migration (t28g): the key saved in the Groq slot was
  /// actually opencode's own key (the user confirmed 2026-12-10).
  /// When the opencode slot is still empty and the Groq slot holds
  /// a value, the value moves to the opencode slot and the Groq
  /// slot is cleared. Pure: no Hive, no logging — the caller
  /// applies the returned pair and sets the migrated flag. A user
  /// who already has both keys saved is untouched.
  static ({String opencodeKey, String groqKey}) migrateOpencodeKey({
    required String opencodeKey,
    required String groqKey,
  }) {
    if (opencodeKey.trim().isEmpty && groqKey.trim().isNotEmpty) {
      return (opencodeKey: groqKey.trim(), groqKey: '');
    }
    return (opencodeKey: opencodeKey, groqKey: groqKey);
  }

  /// Builds the guest bash command for `opencode run <task>
  /// --format json --model <model>` with [key] as an env var for
  /// this command only ([envVar] names the var: OPENCODE_API_KEY
  /// for opencode's own runs, GROQ_API_KEY for a Groq run — the
  /// caller resolves both with [resolveOpencodeRun]). The probe
  /// first: when the binary is absent the command prints the marker
  /// and exits 127 instead of failing with a bare "command not
  /// found".
  ///
  /// The model is named explicitly, never left to opencode's
  /// default resolution: device-proven 2026-12-09 (t28) that with
  /// a valid Groq key and no --model, opencode hangs in startup
  /// right after its `init` log line — 4/4 agent runs (Gemma F2
  /// twice, Q4 F2 twice), 120s timeout, never creating a session —
  /// while the same binary with no key (big-pickle) or a bad key
  /// (fast 401) proceeds in under a second; and when the default
  /// resolution does proceed it picks whisper-large-v3-turbo, an
  /// audio model, for a coding task. Naming the model removes
  /// that whole step.
  static String buildOpencodeCommand(String task, String key,
          {Map<String, String> extraEnv = const {},
          String envVar = opencodeEnvVar,
          String model = defaultOpencodeModel,
          String? sessionId}) =>
      _buildCommand(
        binary: opencodeBinary,
        envVar: envVar,
        key: key,
        args: 'run ${shellQuote(task)} --format json '
            '--model ${shellQuote(model)}'
            '${sessionId != null && sessionId.trim().isNotEmpty ? ' --session ${shellQuote(sessionId.trim())}' : ''}',
        extraEnv: extraEnv,
      );

  /// The opencode session id carried by a `--format json` run's
  /// events (`sessionID` on the event and/or its part), or null
  /// when none is present. Direct chat stores it so the next
  /// message continues the same opencode session. Pure.
  static String? parseOpencodeSessionId(String output) {
    for (final rawLine in output.split('\n')) {
      final line = rawLine.trim();
      if (!line.startsWith('{')) continue;
      Object? decoded;
      try {
        decoded = jsonDecode(line);
      } catch (_) {
        continue;
      }
      if (decoded is! Map) continue;
      final id = _sessionIdIn(decoded.cast<String, dynamic>());
      if (id != null) return id;
    }
    return null;
  }

  static String? _sessionIdIn(Map<String, dynamic> json) {
    for (final key in ['sessionID', 'sessionId', 'session_id']) {
      final value = json[key];
      if (value is String && value.trim().isNotEmpty) return value.trim();
    }
    final part = json['part'];
    if (part is Map) return _sessionIdIn(part.cast<String, dynamic>());
    return null;
  }

  /// Builds the guest bash command for `claude -p <task>
  /// --output-format json` with [key] as an env var for this
  /// command only.
  static String buildClaudeCommand(String task, String key) => _buildCommand(
        binary: claudeBinary,
        envVar: anthropicEnvVar,
        key: key,
        args: '-p ${shellQuote(task)} --output-format json',
      );

  static String _buildCommand({
    required String binary,
    required String envVar,
    required String key,
    required String args,
    Map<String, String> extraEnv = const {},
  }) {
    // The primary key first, then the extra providers' keys, each
    // as a one-command env var. Names come from our own const map
    // (never user input); values are shell-quoted like the key.
    final envPrefix = [
      '$envVar=${shellQuote(key)}',
      for (final e in extraEnv.entries) '${e.key}=${shellQuote(e.value)}',
    ].join(' ');
    // Close stdin: the command runs in the agent's persistent
    // guest bash, whose stdin is a pipe that never closes — and
    // opencode blocks reading stdin on that pipe (device-proven
    // 2026-12-09/10, t28b: the exact agent command hung after
    // opencode's `init` for 150 s with stdin open, and proceeded
    // to create a session and stream the moment stdin was closed).
    // The CLIs take the task as an argument and never need stdin,
    // so closing it cannot change a result — it only removes the
    // wait. Applies to both CLI wrappers built here.
    return 'command -v $binary >/dev/null 2>&1 || '
        '{ echo $notInstalledMarker; exit 127; }; '
        '$envPrefix $binary $args < /dev/null';
  }

  /// Splits a guest-shell result ("exit=<code>\n<body>") into its
  /// exit code and body. A result without the envelope reads as
  /// exit -1 with the whole text as the body.
  static ({int exitCode, String output}) parseGuestResult(String raw) {
    final lines = raw.split('\n');
    final first = lines.isEmpty ? '' : lines.first.trim();
    if (!first.startsWith('exit=')) return (exitCode: -1, output: raw);
    final code = int.tryParse(first.substring(5).trim()) ?? -1;
    final body = lines.length > 1 ? lines.sublist(1).join('\n') : '';
    return (exitCode: code, output: body);
  }

  /// Turns a raw guest-shell result into the line the model sees:
  /// the honest not-installed message, a failure with the tail of
  /// the CLI output, or the tail of a successful run (capped at
  /// [maxOutputChars] — the final answer is at the end of a
  /// streamed run).
  ///
  /// The install-probe marker is checked FIRST, whatever the exit
  /// code or envelope: the native agentGuestShell channel returns
  /// "error: guest session died (exit=127)" + output instead of the
  /// "exit=127\n<body>" envelope when the guest command exits
  /// non-zero, so the marker can arrive with exit code -1 and the
  /// exit-127 branch would never run.
  static String formatResult({
    required String tool,
    required String binary,
    required String raw,
  }) {
    final parsed = parseGuestResult(raw);
    final output = parsed.output;
    if (output.split('\n').any((line) => line.trim() == notInstalledMarker)) {
      return notInstalledMessage(tool, binary);
    }
    if (parsed.exitCode != 0) {
      // A guest-session timeout returns the partial output after its
      // marker line: surface it (the run may have finished the work
      // and only the final flush was cut) instead of a bare failure
      // that throws away minutes of agent work.
      final trimmedOut = output.trim();
      if (trimmedOut.startsWith('error: command timed out')) {
        final lines = trimmedOut.split('\n');
        final partial = lines.skip(1).join('\n').trim();
        final cleanPartial = cleanCliOutput(partial);
        return '$tool timed out — partial output before the timeout:\n'
            '${cleanPartial.isEmpty ? '(nothing printed)' : _tailText(cleanPartial, maxOutputChars)}';
      }
      final cleanOut = cleanCliOutput(trimmedOut);
      final tail = cleanOut.isEmpty
          ? 'the command printed nothing'
          : _tailText(cleanOut, 500);
      return '$tool failed (exit ${parsed.exitCode}): $tail';
    }
    final cleaned = cleanCliOutput(output);
    if (cleaned.isEmpty) {
      return '$tool finished — the command printed nothing.';
    }
    return _tailText(cleaned, maxOutputChars);
  }

  /// Human text from a CLI run's raw output. opencode runs with
  /// `--format json` and Claude with `--output-format json`, so the
  /// raw stream is JSON events carrying session/part ids — device
  /// proof 2026-12-16: those ids showed verbatim in the chat tool
  /// bubble. This extracts only what a person reads: assistant text,
  /// the names of tools the CLI itself used, and error messages.
  /// Plain (non-JSON) lines pass through unchanged; JSON lines with
  /// no human text (step markers, ids, usage) are dropped. Pure.
  static String cleanCliOutput(String output) {
    final parts = <String>[];
    for (final rawLine in output.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (!line.startsWith('{')) {
        parts.add(line);
        continue;
      }
      Object? decoded;
      try {
        decoded = jsonDecode(line);
      } catch (_) {
        parts.add(line);
        continue;
      }
      if (decoded is! Map) continue;
      final text = _humanTextFromJson(decoded.cast<String, dynamic>());
      if (text != null && text.trim().isNotEmpty) parts.add(text.trim());
    }
    return parts.join('\n').trim();
  }

  /// The human-readable payload of one CLI JSON event/object, or
  /// null when it carries none (ids, step markers, usage counters).
  static String? _humanTextFromJson(Map<String, dynamic> json) {
    // Claude Code --output-format json: one object, `result` is the
    // final answer text.
    final result = json['result'];
    if (result is String && result.trim().isNotEmpty) return result;
    final type = '${json['type'] ?? ''}';
    final part = json['part'];
    if (part is Map) {
      final partMap = part.cast<String, dynamic>();
      // opencode text part: the assistant's words.
      final partText = partMap['text'];
      if (partText is String && partText.trim().isNotEmpty) {
        return partText;
      }
      // opencode tool part: name the tool, never its ids/state.
      final toolName = partMap['tool'];
      if (toolName is String && toolName.trim().isNotEmpty) {
        return 'Used ${toolName.trim()}';
      }
    }
    if (type == 'error' || json.containsKey('error')) {
      final error = json['error'];
      if (error is String && error.trim().isNotEmpty) return error;
      if (error is Map) {
        final message = error['message'] ?? error['data'];
        if (message is String && message.trim().isNotEmpty) {
          return message;
        }
        if (message is Map && message['message'] is String) {
          return message['message'] as String;
        }
      }
    }
    for (final key in ['text', 'message', 'content']) {
      final value = json[key];
      if (value is String && value.trim().isNotEmpty) return value;
    }
    return null;
  }

  /// The last [max] characters of [text] (the whole text when it
  /// already fits).
  static String _tailText(String text, int max) =>
      text.length <= max ? text : text.substring(text.length - max);
}
