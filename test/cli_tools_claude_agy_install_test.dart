import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/cli_tools.dart';

/// The Claude Code and agy installers (Models → CLI tools →
/// Install): the scripts, the probes, and the messages that point
/// the user at the new location. Pure Dart — no guest, no channels.
/// Mirrors cli_tools_install_test.dart (opencode).
void main() {
  group('CliTools.buildClaudeInstallScript', () {
    test('runs the official installer and symlinks the launcher '
        'into /usr/local/bin', () {
      final text = CliTools.buildClaudeInstallScript().join('\n');
      expect(text, contains(CliTools.claudeInstallUrl));
      expect(text, contains('https://claude.ai/install.sh'));
      expect(text, contains('set -e'));
      expect(text, contains('set -o pipefail'));
      expect(text, contains('/usr/local/bin/claude'));
      expect(
          text, contains('echo \$? > ${CliTools.claudeInstallDonePath}'));
    });

    test('carries no key and no secret', () {
      final text = CliTools.buildClaudeInstallScript().join('\n');
      expect(text, isNot(contains('ANTHROPIC_API_KEY')));
      expect(text, isNot(contains('GROQ_API_KEY')));
      expect(text, isNot(contains('sk-ant')));
      expect(text, isNot(contains('gsk_')));
    });

    test('uses no npm route', () {
      final text = CliTools.buildClaudeInstallScript().join('\n');
      expect(text, isNot(contains('npm')));
      expect(text, isNot(contains('@anthropic-ai/claude-code')));
    });
  });

  group('CliTools.buildAgyInstallScript', () {
    test('runs the official installer and symlinks the binary '
        'into /usr/local/bin', () {
      final text = CliTools.buildAgyInstallScript().join('\n');
      expect(text, contains(CliTools.agyInstallUrl));
      expect(text, contains('https://antigravity.google/cli/install.sh'));
      expect(text, contains('set -e'));
      expect(text, contains('set -o pipefail'));
      expect(text, contains('/usr/local/bin/agy'));
      expect(
          text, contains('echo \$? > ${CliTools.agyInstallDonePath}'));
    });

    test('carries no key and no secret', () {
      final text = CliTools.buildAgyInstallScript().join('\n');
      expect(text, isNot(contains('AIza')));
      expect(text, isNot(contains('GOOGLE_GENERATIVE_AI_API_KEY')));
      expect(text, isNot(contains('GROQ_API_KEY')));
    });
  });

  group('CliTools install probes', () {
    test('Claude Code probe finds the binary and proves it runs', () {
      final command = CliTools.buildClaudeProbeCommand();
      expect(command, contains('command -v claude'));
      expect(command, contains('claude --version'));
    });

    test('agy probe finds the binary and proves it runs', () {
      final command = CliTools.buildAgyProbeCommand();
      expect(command, contains('command -v agy'));
      expect(command, contains('agy --version'));
    });
  });

  group('CliTools messages point at Models → CLI tools', () {
    test('Claude Code not-installed message names the new location', () {
      final message =
          CliTools.notInstalledMessage('claudeRun', 'claude');
      expect(message, contains('Models → CLI tools'));
      expect(message, isNot(contains('Terminal tab')));
    });

    test('agy has no chat tool, so it has no run message — the '
        'install card says so instead', () {
      // Deliberate: agy is Terminal-only. The card copy (not a
      // CliTools message) carries that note; there is no
      // buildAgyCommand and no agyRun tool.
      expect(CliTools.agyBinary, 'agy');
    });
  });
}
