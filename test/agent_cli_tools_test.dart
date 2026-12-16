import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/core/redact.dart';
import 'package:privatelm/services/agent_plan.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/cli_tools.dart';
import 'package:privatelm/services/tool_availability.dart';
import 'package:privatelm/services/tool_registry.dart';

/// The CLI coding tools (opencodeRun / claudeRun): the app accepts
/// them with no key configured, the key is read from Hive settings
/// at call time and passed to the guest as an environment variable
/// for one command only — never written to a file, never logged.
/// agy deliberately has no tool: no documented headless mode was
/// found for it, so only its Gemini key field exists in Settings.
void main() {
  group('CliTools.validateTask', () {
    test('empty and blank tasks fail', () {
      expect(CliTools.validateTask('opencodeRun', ''),
          'opencodeRun failed: task is required');
      expect(CliTools.validateTask('claudeRun', '   '),
          'claudeRun failed: task is required');
    });

    test('an over-long task fails, a max-length task passes', () {
      final tooLong = 'x' * (CliTools.maxTaskChars + 1);
      expect(CliTools.validateTask('opencodeRun', tooLong),
          contains('too long'));
      expect(
          CliTools.validateTask(
              'opencodeRun', 'x' * CliTools.maxTaskChars),
          isNull);
      expect(CliTools.validateTask('opencodeRun', 'fix the bug'), isNull);
    });
  });

  group('CliTools.noKeyMessage', () {
    test('names the tool, the key, and where to add it', () {
      final message = CliTools.noKeyMessage('opencodeRun', 'Groq API key');
      expect(message, contains('opencodeRun failed'));
      expect(message, contains('Groq API key'));
      expect(message, contains('Models → CLI tools'));
    });

    test('a no-key result is a failed step, never a done one', () {
      expect(
          AgentPlan.looksFailed(
              CliTools.noKeyMessage('claudeRun', 'Anthropic API key')),
          isTrue);
    });
  });

  group('CliTools command building', () {
    test('opencode command probes the binary, then runs with the '
        'opencode key as a one-command env var (t28g default)', () {
      final command =
          CliTools.buildOpencodeCommand("say 'hi'", 'opencode-testkey123');
      expect(command, startsWith('command -v opencode'));
      expect(command, contains(CliTools.notInstalledMarker));
      expect(
          command,
          contains(
              "OPENCODE_API_KEY='opencode-testkey123' opencode run "));
      expect(command, contains('--format json'));
      // The model is named explicitly (t28: opencode's default
      // resolution hangs with a valid Groq key and picks
      // whisper-large-v3-turbo when it does proceed), and the
      // default is opencode's own model (t28g: the key that used
      // to be sent to Groq was the opencode key — the t28f 401).
      expect(command, contains("--model 'opencode/big-pickle'"));
      // The opencode key is never sent to Groq.
      expect(command, isNot(contains('GROQ_API_KEY')));
      // Stdin is closed (t28b: opencode blocks reading stdin on
      // the agent's never-closing pipe; closed stdin unblocks it).
      expect(command, endsWith(' < /dev/null'));
      // The task's quote is escaped, never left to break out of
      // the quoting; the key is a per-command prefix, never
      // exported into the session.
      expect(command, contains('\'"\'"\''));
      expect(command, isNot(contains('export ')));
    });

    test('opencode command uses the configured Groq model on a '
        'Groq run (explicit env var + model)', () {
      final command = CliTools.buildOpencodeCommand('hi', 'gsk_testkey123',
          envVar: CliTools.groqEnvVar,
          model: 'groq/openai/gpt-oss-20b');
      expect(command, contains("GROQ_API_KEY='gsk_testkey123'"));
      expect(command, contains("--model 'groq/openai/gpt-oss-20b'"));
      expect(command, isNot(contains('OPENCODE_API_KEY')));
      expect(command, endsWith(' < /dev/null'));
    });

    test('opencode command does not double the groq/ prefix on a '
        'Groq run', () {
      final command = CliTools.buildOpencodeCommand('hi', 'gsk_testkey123',
          envVar: CliTools.groqEnvVar,
          model: 'groq/openai/gpt-oss-20b');
      expect(command, contains("--model 'groq/openai/gpt-oss-20b'"));
      expect(command, isNot(contains('groq/groq/')));
    });

    test('claude command probes the binary, then runs with the '
        'Anthropic key as a one-command env var', () {
      final command =
          CliTools.buildClaudeCommand('fix the bug', 'sk-ant-test123');
      expect(command, startsWith('command -v claude'));
      expect(command, contains(CliTools.notInstalledMarker));
      expect(
          command,
          contains(
              "ANTHROPIC_API_KEY='sk-ant-test123' claude -p "));
      expect(command, contains('--output-format json'));
      expect(command, endsWith(' < /dev/null'));
      expect(command, isNot(contains('export ')));
    });

    test('both CLI commands close stdin — the agent bash pipe '
        'never closes, and a CLI left reading it hangs (t28b)', () {
      final opencode =
          CliTools.buildOpencodeCommand('hi', 'opencode-testkey123');
      final claude =
          CliTools.buildClaudeCommand('hi', 'sk-ant-test123');
      expect(opencode, endsWith(' < /dev/null'));
      expect(claude, endsWith(' < /dev/null'));
      // The redirect is the command's own stdin, after its args —
      // never inside the quoted task, never on the probe.
      expect(opencode, contains("--model 'opencode/big-pickle' < /dev/null"));
      expect(claude, contains('--output-format json < /dev/null'));
    });
  });

  group('CliTools.parseGuestResult', () {
    test('splits the exit= envelope from the body', () {
      final parsed = CliTools.parseGuestResult('exit=0\nhello\nworld');
      expect(parsed.exitCode, 0);
      expect(parsed.output, 'hello\nworld');
    });

    test('a non-zero exit keeps its code and body', () {
      final parsed = CliTools.parseGuestResult('exit=3\nerr');
      expect(parsed.exitCode, 3);
      expect(parsed.output, 'err');
    });

    test('a result without the envelope reads as exit -1', () {
      final parsed = CliTools.parseGuestResult('no envelope');
      expect(parsed.exitCode, -1);
      expect(parsed.output, 'no envelope');
    });
  });

  group('CliTools.formatResult', () {
    test('a successful run hands back its output', () {
      expect(
          CliTools.formatResult(
              tool: 'opencodeRun',
              binary: 'opencode',
              raw: 'exit=0\ndone'),
          'done');
    });

    test('a long successful run is capped at the tail', () {
      final body = 'x' * (CliTools.maxOutputChars + 500);
      final out = CliTools.formatResult(
          tool: 'opencodeRun', binary: 'opencode', raw: 'exit=0\n$body');
      expect(out.length, CliTools.maxOutputChars);
      expect(out, body.substring(body.length - CliTools.maxOutputChars));
    });

    test('an empty successful run is a finish, not a failure', () {
      final out = CliTools.formatResult(
          tool: 'opencodeRun', binary: 'opencode', raw: 'exit=0\n');
      expect(out, contains('finished'));
      expect(AgentPlan.looksFailed(out), isFalse);
    });

    test('the install probe turns into the honest not-installed '
        'message', () {
      final out = CliTools.formatResult(
          tool: 'opencodeRun',
          binary: 'opencode',
          raw: 'exit=127\n${CliTools.notInstalledMarker}');
      expect(out, contains('opencodeRun failed'));
      expect(out, contains('opencode is not installed'));
      expect(AgentPlan.looksFailed(out), isTrue);
    });

    test('the install probe turns into the honest not-installed '
        'message even when the native channel drops the envelope',
        () {
      // Device shape (test #9): agentGuestShell returns
      // "error: guest session died (exit=127)" + output instead of
      // the "exit=127\n<body>" envelope, so the marker arrives
      // with exit code -1.
      final out = CliTools.formatResult(
          tool: 'opencodeRun',
          binary: 'opencode',
          raw: 'error: guest session died (exit=127)\n'
              '${CliTools.notInstalledMarker}');
      expect(out, contains('opencodeRun failed'));
      expect(out, contains('opencode is not installed'));
      expect(AgentPlan.looksFailed(out), isTrue);
    });

    test('the marker is found wherever it sits in the output', () {
      final out = CliTools.formatResult(
          tool: 'claudeRun',
          binary: 'claude',
          raw: 'exit=127\nprobe noise\n${CliTools.notInstalledMarker}');
      expect(out, contains('claude is not installed'));
      expect(AgentPlan.looksFailed(out), isTrue);
    });

    test('a non-zero exit is a failure with the tail of the output',
        () {
      final out = CliTools.formatResult(
          tool: 'claudeRun',
          binary: 'claude',
          raw: 'exit=1\n401 Unauthorized');
      expect(out, contains('claudeRun failed (exit 1)'));
      expect(out, contains('401 Unauthorized'));
      expect(AgentPlan.looksFailed(out), isTrue);
    });
  });

  group('registry + availability', () {
    test('both tools are registered with task required, guest-gated',
        () {
      final opencode = ToolRegistry.byName('opencodeRun');
      expect(opencode, isNotNull);
      expect(opencode!.requiredArgs, ['task']);
      expect(opencode.need, ToolNeed.opencodeKey);
      final claude = ToolRegistry.byName('claudeRun');
      expect(claude, isNotNull);
      expect(claude!.requiredArgs, ['task']);
      expect(claude.need, ToolNeed.claudeKey);
    });

    test('required args come from the registry, like every tool', () {
      expect(AgentService.missingToolArgs({'tool': 'opencodeRun'}),
          contains('task'));
      expect(
          AgentService.missingToolArgs(
              {'tool': 'opencodeRun', 'task': 'fix it'}),
          isNull);
      expect(AgentService.missingToolArgs({'tool': 'claudeRun'}),
          contains('task'));
    });

    test('listed with the guest tools, hidden without the guest', () {
      final names = ToolAvailability.all().toolNames;
      expect(names.sublist(names.length - 2),
          ['opencodeRun', 'claudeRun']);
      const noGuest = ToolAvailability();
      expect(noGuest.toolNames, isNot(contains('opencodeRun')));
      expect(noGuest.toolNames, isNot(contains('claudeRun')));
      // Key-gated since 2026-12-16: guest alone is not enough.
      const guestOnly = ToolAvailability(guestReady: true);
      expect(guestOnly.toolNames, isNot(contains('opencodeRun')));
      expect(guestOnly.toolNames, isNot(contains('claudeRun')));
      const ready = ToolAvailability(
          guestReady: true, opencodeKeyReady: true, claudeKeyReady: true);
      expect(ready.toolNames, contains('opencodeRun'));
      expect(ready.toolNames, contains('claudeRun'));
      expect(
          ToolRegistry.available(ready).map((d) => d.name),
          containsAll(['opencodeRun', 'claudeRun']));
      expect(ToolRegistry.render(ready), contains('opencodeRun'));
      expect(ToolRegistry.render(ready), contains('claudeRun'));
      expect(ToolRegistry.render(noGuest), isNot(contains('opencodeRun')));
    });
  });

  group('log redaction — no key value may ever appear in a log line',
      () {
    test('the tool-call audit line carries the task, never a key',
        () {
      final line = AgentService.toolCallLogLine(
          'opencodeRun', {'task': 'fix the login bug'});
      expect(line, contains('opencodeRun'));
      expect(line, contains('fix the login bug'));
    });

    test('a secret-looking call argument is redacted in the audit '
        'line', () {
      final line = AgentService.toolCallLogLine(
          'opencodeRun', {'task': 'x', 'api_key': 'gsk_0123456789abcdef'});
      expect(line, contains('[redacted]'));
      expect(line, isNot(contains('gsk_0123456789abcdef')));
    });

    test('the app-log backstop masks a Groq key even if one ever '
        'reached a log line', () {
      const key = 'gsk_0123456789abcdef';
      final command = CliTools.buildOpencodeCommand('hi', key);
      // The command carries the key by design (env var to the
      // guest only) — the log layer must still mask it.
      expect(command, contains(key));
      final redacted = redactSecrets(command);
      expect(redacted, isNot(contains(key)));
      expect(redacted, contains('gsk_[REDACTED]'));
    });
  });

  group('CliTools.looksLikeUsageExhausted', () {
    test('rate-limit and quota failures are exhaustion', () {
      for (final s in [
        'opencodeRun failed (exit 1): Rate limit reached for model',
        'opencodeRun failed (exit 1): HTTP 429 Too Many Requests',
        'claudeRun failed (exit 1): You have exceeded your quota',
        'opencodeRun failed (exit 1): insufficient_quota',
        'opencodeRun failed (exit 1): usage limit reached',
      ]) {
        expect(CliTools.looksLikeUsageExhausted(s), isTrue, reason: s);
      }
    });

    test('other failures are not exhaustion', () {
      for (final s in [
        'opencodeRun failed (exit 127): opencode is not installed',
        'opencodeRun failed (exit 1): bash: opencode: command not found',
        'opencodeRun failed: task is required',
        'opencodeRun failed (exit 1): the task itself failed',
      ]) {
        expect(CliTools.looksLikeUsageExhausted(s), isFalse, reason: s);
      }
    });

    // The marker check alone is deliberately dumb: the caller
    // (_runCliTool) applies it only to failure results, so a
    // successful run that merely mentions a quota never retries.
  });

  group('CliTools.buildOpencodeCommand extra providers', () {
    test('extra provider keys ride along as env vars', () {
      final command = CliTools.buildOpencodeCommand(
        'hi',
        'opencode-test-primary',
        extraEnv: {
          'GOOGLE_GENERATIVE_AI_API_KEY': 'AIza-test-google',
          'MISTRAL_API_KEY': 'mistral-test-key',
        },
      );
      expect(command, contains("OPENCODE_API_KEY='opencode-test-primary'"));
      expect(command,
          contains("GOOGLE_GENERATIVE_AI_API_KEY='AIza-test-google'"));
      expect(command, contains("MISTRAL_API_KEY='mistral-test-key'"));
      expect(command, contains("opencode run 'hi' --format json"));
    });

    test('no extras leaves the command unchanged', () {
      final command =
          CliTools.buildOpencodeCommand('hi', 'opencode-test-primary');
      expect(command,
          contains("OPENCODE_API_KEY='opencode-test-primary' opencode run 'hi'"));
      expect(command, isNot(contains('GOOGLE_GENERATIVE_AI_API_KEY')));
      expect(command, isNot(contains('MISTRAL_API_KEY')));
    });

    test('provider env var lookup', () {
      expect(CliTools.opencodeProviderEnvVar('google'),
          'GOOGLE_GENERATIVE_AI_API_KEY');
      expect(
          CliTools.opencodeProviderEnvVar('mistral'), 'MISTRAL_API_KEY');
      expect(CliTools.opencodeProviderEnvVar('groq'), isNull);
      expect(CliTools.opencodeProviderEnvVar('nope'), isNull);
      expect(CliTools.opencodeProviderName('google'), 'Google');
      expect(CliTools.opencodeProviderName('mistral'), 'Mistral');
    });
  });

  group('CliTools.resolveOpencodeRun (t28g)', () {
    test('default is opencode/big-pickle with the opencode key', () {
      final target = CliTools.resolveOpencodeRun(
          groqModel: null, hasGroqKey: false);
      expect(target.envVar, CliTools.opencodeEnvVar);
      expect(target.model, 'opencode/big-pickle');
    });

    test('a Groq run needs an explicit Groq model AND a Groq key',
        () {
      final target = CliTools.resolveOpencodeRun(
          groqModel: 'openai/gpt-oss-20b', hasGroqKey: true);
      expect(target.envVar, CliTools.groqEnvVar);
      expect(target.model, 'groq/openai/gpt-oss-20b');
    });

    test('a configured Groq model without a Groq key still runs '
        'opencode/big-pickle', () {
      final target = CliTools.resolveOpencodeRun(
          groqModel: 'openai/gpt-oss-20b', hasGroqKey: false);
      expect(target.envVar, CliTools.opencodeEnvVar);
      expect(target.model, 'opencode/big-pickle');
    });

    test('a Groq key without a configured Groq model still runs '
        'opencode/big-pickle', () {
      final target = CliTools.resolveOpencodeRun(
          groqModel: null, hasGroqKey: true);
      expect(target.envVar, CliTools.opencodeEnvVar);
      expect(target.model, 'opencode/big-pickle');
    });

    test('a blank Groq model is not a configuration', () {
      final target = CliTools.resolveOpencodeRun(
          groqModel: '   ', hasGroqKey: true);
      expect(target.envVar, CliTools.opencodeEnvVar);
      expect(target.model, 'opencode/big-pickle');
    });

    test('an already-prefixed Groq model is not doubled', () {
      final target = CliTools.resolveOpencodeRun(
          groqModel: 'groq/openai/gpt-oss-20b', hasGroqKey: true);
      expect(target.model, 'groq/openai/gpt-oss-20b');
      expect(target.model, isNot(contains('groq/groq/')));
    });

    test('the opencode key never reaches a Groq command', () {
      final target = CliTools.resolveOpencodeRun(
          groqModel: null, hasGroqKey: false);
      final command = CliTools.buildOpencodeCommand(
          'hi', 'opencode-test-key',
          envVar: target.envVar, model: target.model);
      expect(command, contains("OPENCODE_API_KEY='opencode-test-key'"));
      expect(command, isNot(contains('GROQ_API_KEY')));
    });

    test('a Groq command never carries the opencode key', () {
      final target = CliTools.resolveOpencodeRun(
          groqModel: 'openai/gpt-oss-20b', hasGroqKey: true);
      final command = CliTools.buildOpencodeCommand(
          'hi', 'gsk-test-key',
          envVar: target.envVar, model: target.model);
      expect(command, contains("GROQ_API_KEY='gsk-test-key'"));
      expect(command, isNot(contains('OPENCODE_API_KEY')));
    });
  });

  group('CliTools.migrateOpencodeKey (t28g)', () {
    test('moves the Groq-slot value to the opencode slot when the '
        'opencode slot is empty', () {
      final moved = CliTools.migrateOpencodeKey(
          opencodeKey: '', groqKey: 'opencode-test-key');
      expect(moved.opencodeKey, 'opencode-test-key');
      expect(moved.groqKey, '');
    });

    test('a value with surrounding whitespace moves trimmed', () {
      final moved = CliTools.migrateOpencodeKey(
          opencodeKey: '   ', groqKey: '  opencode-test-key  ');
      expect(moved.opencodeKey, 'opencode-test-key');
      expect(moved.groqKey, '');
    });

    test('both keys already saved are untouched', () {
      final moved = CliTools.migrateOpencodeKey(
          opencodeKey: 'opencode-test-key', groqKey: 'gsk-test-key');
      expect(moved.opencodeKey, 'opencode-test-key');
      expect(moved.groqKey, 'gsk-test-key');
    });

    test('both slots empty stay empty', () {
      final moved =
          CliTools.migrateOpencodeKey(opencodeKey: '', groqKey: '');
      expect(moved.opencodeKey, '');
      expect(moved.groqKey, '');
    });

    test('an opencode key with an empty Groq slot is untouched', () {
      final moved = CliTools.migrateOpencodeKey(
          opencodeKey: 'opencode-test-key', groqKey: '');
      expect(moved.opencodeKey, 'opencode-test-key');
      expect(moved.groqKey, '');
    });
  });
}
