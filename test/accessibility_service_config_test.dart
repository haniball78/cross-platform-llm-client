import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The accessibility service config is a build input, so the guard
/// pins its content: the service must NOT be restricted to one
/// package — Phone Bot has to see every app's window (dump the
/// screen, tap, click text on any app) — and it must keep
/// window-content retrieval on, which the screen tools need.
///
/// `flutter test` runs from the package root, so the config is
/// read by its repo-relative path; the existence check fails loudly
/// if the working directory is ever wrong instead of silently
/// passing on an empty string.
void main() {
  const configPath =
      'android/app/src/main/res/xml/accessibility_service_config.xml';

  Future<String> readConfig() async {
    final file = File(configPath);
    expect(await file.exists(), isTrue,
        reason: '$configPath not found — run flutter test from the repo root');
    return file.readAsString();
  }

  test('service config has no packageNames restriction', () async {
    final config = await readConfig();
    // The attribute, not the bare word: the comment above the element
    // names it while explaining why it must stay absent.
    expect(config, isNot(contains('android:packageNames')),
        reason:
            'packageNames restricts the service to one app, so dumpScreen / '
            'clickText / foregroundPackage return nothing on any other app '
            'and Phone Bot cannot work there');
  });

  test('service config keeps window-content retrieval and events', () async {
    final config = await readConfig();
    expect(config, contains('android:canRetrieveWindowContent="true"'));
    expect(config, contains('android:accessibilityEventTypes="typeAllMask"'));
    expect(config, contains('android:accessibilityFlags="flagDefault"'));
  });
}
