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
    // Narrowed mask (phase 5): only the window events the handler
    // uses — typeAllMask was pure battery cost.
    expect(
        config,
        contains('android:accessibilityEventTypes='
            '"typeWindowStateChanged|typeWindowsChanged"'));
    expect(config, isNot(contains('"typeAllMask"')));
    // Honest system description, not a generic/wrong one.
    expect(config,
        contains('android:description="@string/accessibility_service_description"'));
    // flagRetrieveInteractiveWindows is load-bearing: without it
    // getWindows() returns nothing and dumpScreen has no fallback
    // when rootInActiveWindow is null/stale right after openApp
    // (cross-app empty dump, device proof 2026-12-17).
    expect(
        config,
        contains('android:accessibilityFlags='
            '"flagDefault|flagRetrieveInteractiveWindows"'));
  });

  test('native dumpScreen polls and falls back to getWindows', () async {
    final service = await File(
            'android/app/src/main/kotlin/com/orailnoor/privatelm/'
            'PrivateLmAccessibilityService.kt')
        .readAsString();
    // Poll, not single-shot; windows fallback; overlay exclusion
    // is by active/focused application windows only.
    expect(service, contains('DUMP_POLL_MS'));
    expect(service, contains('candidateRoots()'));
    expect(service, contains('TYPE_APPLICATION'));
    expect(service, contains('rootInActiveWindow'));
    // openApp package fallback: "Clock" must match
    // com.sec.android.app.clockpackage when the label is Arabic.
    expect(service, contains('packageSubstringMatch'));
    // The poll sleeps, so MainActivity must run it off-main.
    final main = await File(
            'android/app/src/main/kotlin/com/orailnoor/privatelm/'
            'MainActivity.kt')
        .readAsString();
    final dumpCase = main.substring(main.indexOf('"agentDumpScreen"'));
    expect(dumpCase.substring(0, 600), contains('thread {'));
  });
}
