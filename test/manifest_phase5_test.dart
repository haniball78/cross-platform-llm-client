import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Phase 3/5 manifest guards: heavy permissions gone or capped,
/// correct FGS type, no boot auto-open, session entry points
/// (QS tile / widget / shortcut) registered, one merged service.
void main() {
  late String manifest;
  setUpAll(() async {
    manifest =
        await File('android/app/src/main/AndroidManifest.xml').readAsString();
  });

  test('heavy permissions removed or capped', () {
    // Permission declarations only — comments name what was removed.
    final perms = RegExp(r'uses-permission android:name="([^"]+)"')
        .allMatches(manifest)
        .map((m) => m.group(1))
        .toSet();
    expect(
        perms, isNot(contains('android.permission.MANAGE_EXTERNAL_STORAGE')));
    expect(
        perms,
        isNot(contains(
            'android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS')));
    expect(perms, isNot(contains('android.permission.RECEIVE_BOOT_COMPLETED')));
    expect(perms,
        isNot(contains('android.permission.FOREGROUND_SERVICE_DATA_SYNC')));
    expect(manifest, contains('android:maxSdkVersion="32"'));
    expect(manifest, contains('android:maxSdkVersion="28"'));
    // Install permission stays for the update function, disclosed.
    expect(manifest, contains('REQUEST_INSTALL_PACKAGES'));
  });

  test('FGS type is specialUse, never dataSync', () {
    expect(manifest, isNot(contains('foregroundServiceType="dataSync"')));
    expect(manifest, contains('FOREGROUND_SERVICE_SPECIAL_USE'));
    expect(manifest, contains('PROPERTY_SPECIAL_USE_FGS_SUBTYPE'));
  });

  test('no boot receiver, one merged bubble/session service', () {
    expect(manifest, isNot(contains('BootReceiver')));
    expect(manifest, isNot(contains('ControlSessionService')));
    expect(manifest, contains('.BubbleService'));
  });

  test('session entry points registered', () {
    expect(manifest, contains('.SessionTileService'));
    expect(manifest, contains('BIND_QUICK_SETTINGS_TILE'));
    expect(manifest, contains('.SessionWidgetProvider'));
    expect(manifest, contains('android.app.shortcuts'));
  });
}
