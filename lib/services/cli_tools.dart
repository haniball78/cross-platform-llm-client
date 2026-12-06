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

import 'guest_tools.dart';

/// Argument handling and result parsing for the opencode / Claude
/// Code agent tools.
class CliTools {
  /// Binaries, as installed in the Linux guest.
  static const String opencodeBinary = 'opencode';
  static const String claudeBinary = 'claude';

  /// The opencode release the Models → CLI tools install button
  /// installs in the guest (verified present 2026-12-06: the musl
  /// ARM64 tarball, ~78 MB). Pinned: a floating "latest" would let
  /// a release rename break the installer silently.
  static const String opencodeVersion = 'v1.19.6';
  static const String opencodeReleaseUrl =
      'https://github.com/anomalyco/opencode/releases/download/'
      'v1.19.6/opencode-linux-arm64-musl.tar.gz';

  /// Paths the detached opencode installer uses in the guest
  /// (same shape as the Chromium installer: script + log + done
  /// marker the UI polls for).
  static const String installScriptPath = '/tmp/opencode-install.sh';
  static const String installLogPath = '/tmp/opencode-install.log';
  static const String installDonePath = '/tmp/opencode-install.done';

  /// Environment variables the CLIs read their key from, set for one
  /// command only (never exported, never written to a file).
  static const String groqEnvVar = 'GROQ_API_KEY';
  static const String anthropicEnvVar = 'ANTHROPIC_API_KEY';

  /// Providers opencode can use besides Groq, in the order the
  /// picker offers them. Each maps to the env var opencode reads
  /// for that provider — passing the key as an env var is how
  /// opencode "sees" the provider. Groq itself is not listed: it
  /// is opencode's primary key, and its backups live in the
  /// backup-keys list instead.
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

  /// The detached opencode installer script, one line per entry
  /// (written with printf like the Chromium installer). Downloads
  /// the pinned musl ARM64 tarball, extracts it, copies the binary
  /// to /usr/local/bin (root's PATH in the guest — the same shell
  /// the `command -v` probe runs in), and leaves its exit code in
  /// the done marker. Carries no key and no secret of any kind.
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

  /// Builds the guest bash command for `opencode run <task>
  /// --format json` with [key] as an env var for this command only.
  /// The probe first: when the binary is absent the command prints
  /// the marker and exits 127 instead of failing with a bare
  /// "command not found".
  static String buildOpencodeCommand(String task, String key,
          {Map<String, String> extraEnv = const {}}) =>
      _buildCommand(
        binary: opencodeBinary,
        envVar: groqEnvVar,
        key: key,
        args: 'run ${shellQuote(task)} --format json',
        extraEnv: extraEnv,
      );

  /// Builds the guest bash command for `claude -p <task>
  /// --output-format json` with [key] as an env var for this
  /// command only.
  static String buildClaudeCommand(String task, String key) =>
      _buildCommand(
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
    return 'command -v $binary >/dev/null 2>&1 || '
        '{ echo $notInstalledMarker; exit 127; }; '
        '$envPrefix $binary $args';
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
    if (output
        .split('\n')
        .any((line) => line.trim() == notInstalledMarker)) {
      return notInstalledMessage(tool, binary);
    }
    if (parsed.exitCode != 0) {
      final tail = output.trim().isEmpty
          ? 'the command printed nothing'
          : _tailText(output.trim(), 500);
      return '$tool failed (exit ${parsed.exitCode}): $tail';
    }
    final trimmed = output.trim();
    if (trimmed.isEmpty) return '$tool finished — the command printed nothing.';
    return _tailText(trimmed, maxOutputChars);
  }

  /// The last [max] characters of [text] (the whole text when it
  /// already fits).
  static String _tailText(String text, int max) =>
      text.length <= max ? text : text.substring(text.length - max);
}
