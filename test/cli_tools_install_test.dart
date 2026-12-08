import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/cli_tools.dart';

/// The pinned opencode installer (Models → CLI tools → Install):
/// the script, the probe, and the messages that point the user at
/// the new location. Pure Dart — no guest, no channels.
void main() {
  group('CliTools.buildOpencodeInstallScript', () {
    test('pins the v1.19.6 glibc tarball and installs to /usr/local/bin',
        () {
      final text = CliTools.buildOpencodeInstallScript().join('\n');
      expect(text, contains(CliTools.opencodeReleaseUrl));
      expect(text, contains('v1.19.6'));
      expect(text, contains('opencode-linux-arm64.tar.gz'));
      expect(text, isNot(contains('musl')));
      expect(text, contains('/usr/local/bin/opencode'));
      expect(text, contains('set -e'));
      expect(
          text, contains('echo \$? > ${CliTools.installDonePath}'));
    });

    test('carries no key and no secret', () {
      final text = CliTools.buildOpencodeInstallScript().join('\n');
      expect(text, isNot(contains('GROQ_API_KEY')));
      expect(text, isNot(contains('ANTHROPIC_API_KEY')));
      expect(text, isNot(contains('gsk_')));
      expect(text, isNot(contains('sk-ant')));
    });

    test('fails honestly when the binary is missing from the tarball',
        () {
      final text = CliTools.buildOpencodeInstallScript().join('\n');
      expect(text, contains('[ -n "\$BIN" ] || exit 1'));
    });
  });

  group('CliTools.buildOpencodeProbeCommand', () {
    test('finds the binary and proves it runs', () {
      final command = CliTools.buildOpencodeProbeCommand();
      expect(command, contains('command -v opencode'));
      expect(command, contains('opencode --version'));
    });
  });

  group('CliTools messages point at Models → CLI tools', () {
    test('no-key message names the new location', () {
      expect(CliTools.noKeyMessage('opencodeRun', 'Groq API key'),
          contains('Models → CLI tools'));
    });

    test('not-installed message names the new location, not the '
        'Terminal tab', () {
      final message =
          CliTools.notInstalledMessage('opencodeRun', 'opencode');
      expect(message, contains('Models → CLI tools'));
      expect(message, isNot(contains('Terminal tab')));
    });
  });
}
