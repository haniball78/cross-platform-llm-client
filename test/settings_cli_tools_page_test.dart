import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/services/device_info_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/views/settings_view.dart';

/// The CLI tools Settings page: opening it must render the three key
/// fields, not a red error screen.
///
/// Regression test for the GetX "improper use" crash: the page reads
/// no observables (its fields use plain TextEditingControllers), so
/// it must not be built inside an Obx — GetX throws when an Obx
/// builder registers zero observables. The page is therefore opened
/// with `reactive: false`, like the System prompt page.
void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('settings_cli_tools_test');
    Hive.init(dir.path);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async {
        if (call.method == 'getApplicationDocumentsDirectory' ||
            call.method == 'getApplicationSupportDirectory') {
          return dir.path;
        }
        return null;
      },
    );
    // google_fonts fetches Inter at runtime and rethrows a failed
    // fetch as an uncaught async error. Pre-seed its on-disk cache
    // with a bundled font's bytes, so no fetch is attempted (same
    // approach as model_picker_test).
    final iconBytes =
        (await rootBundle.load('fonts/MaterialIcons-Regular.otf'))
            .buffer
            .asUint8List();
    const fontHashes = <String, String>{
      'regular':
          'ecdb53099b1a68cd24c6900ea5beeafec81bd3c8cb9d0f3c51b9986583ba3982',
      '500':
          '492dec3bc33255f9d81bd5fb18704ad72f96f9b9318e4171bc9f9be9dd4bf44b',
      '600':
          'd7ba633bab7f40576e539a7e934a1301d7618dceea59c743de477c2c493462fc',
      // NB: the hash copied into model_picker_test for '700' is
      // corrupt (76 chars — the w500 tail pasted onto it); the true
      // w700 hash below comes from the google_fonts descriptor.
      '700':
          'b7e339223d56e8c4210c86f1ba87b3d43d6c47e03956ea56f0a7a938ae61b2a3',
    };
    for (final entry in fontHashes.entries) {
      await File('${dir.path}/Inter_${entry.key}_${entry.value}.ttf')
          .writeAsBytes(iconBytes);
    }
    // The key fields render in the mono style (FiraCode regular),
    // so pre-seed that weight too (hash from the google_fonts
    // descriptor for FiraCode w400 normal).
    await File('${dir.path}/FiraCode_regular_'
            '4540c487fc61613210e8c63f1d1bea87c5ee4faa34f41e67d174b9eb40af64f4.ttf')
        .writeAsBytes(iconBytes);

    final hive = await HiveService().init();
    Get.put<HiveService>(hive);
    Get.put<SettingsController>(SettingsController());
    Get.put<DeviceInfoService>(DeviceInfoService());
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
    Get.reset();
    // Same per-box timed delete as model_picker_test: a plain
    // Hive.deleteFromDisk() can hang behind fake-async IO.
    for (final name in [
      AppConstants.settingsBox,
      AppConstants.chatSessionsBox,
      AppConstants.chatMessagesBox,
      AppConstants.tasksBox,
    ]) {
      try {
        await Hive.box(name)
            .deleteFromDisk()
            .timeout(const Duration(seconds: 5));
      } catch (_) {
        // Expected for a box that was never opened; the temp dir
        // below removes its files regardless.
      }
    }
    await dir.delete(recursive: true);
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const GetMaterialApp(home: SettingsView()));
    await tester.pumpAndSettle();
  }

  testWidgets('opening CLI tools renders the three key fields',
      (tester) async {
    await pumpSettings(tester);
    expect(tester.takeException(), isNull);

    // The row title shares its text with the section header above
    // it; the row is the last match.
    final row = find.text('CLI tools').last;
    await tester.ensureVisible(row);
    // ensureVisible jumps the scroll position; the render transforms are
    // only current after a frame, otherwise the tap uses stale offsets
    // (the row can sit just below an 800-logical-pixel viewport).
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('opencode — Groq API key'), findsOneWidget);
    expect(find.text('Claude Code — Anthropic API key'), findsOneWidget);
    expect(find.text('agy — Gemini API key'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(3));
  });

  testWidgets('spaces are off by default: switch shown, no manage row',
      (tester) async {
    await pumpSettings(tester);
    expect(tester.takeException(), isNull);

    // Scroll the section into view — a lazy ListView would otherwise
    // make "Manage spaces" absent simply because it was never built.
    await tester.scrollUntilVisible(find.text('Enable spaces'), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();

    expect(find.text('Enable spaces'), findsOneWidget);
    expect(find.text('Manage spaces'), findsNothing);
    expect(
        find.text('Rules, tools and memory for each kind of chat'), findsOneWidget);
  });

  testWidgets('the Spaces row opens the spaces list', (tester) async {
    // Spaces are opt-in; the row exists only once the user turns them on.
    // Set the flag directly: a real Hive write would stall under the
    // widget test's fake async (the switch's own path is covered in
    // spaces_gate_test.dart with real Hive).
    Get.find<SettingsController>().spacesEnabled.value = true;
    await pumpSettings(tester);
    expect(tester.takeException(), isNull);

    final row = find.text('Manage spaces');
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('General'), findsOneWidget);
    expect(find.text('Coding / Linux'), findsOneWidget);
    expect(find.text('Private'), findsOneWidget);
  });
}
