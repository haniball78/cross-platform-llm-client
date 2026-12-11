import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/services/device_info_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/views/settings_view.dart';

/// Bots, slice 2 — the Settings Bots section lists the three
/// built-in bots, always (bots are on by default; there is no
/// toggle to hide them behind).
void main() {
  late Directory dir;
  late HiveService hive;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('bot_settings_test');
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
    // google_fonts fetches Inter at runtime unless its on-disk cache is
    // already populated; seed it exactly like settings_spaces_test.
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
      '700':
          'b7e339223d56e8c4210c86f1ba87b3d43d6c47e03956ea56f0a7a938ae61b2a3',
    };
    for (final entry in fontHashes.entries) {
      await File('${dir.path}/Inter_${entry.key}_${entry.value}.ttf')
          .writeAsBytes(iconBytes);
    }

    final service = await _RecordingHive().init();
    hive = service;
    Get.put<HiveService>(hive);
    Get.put<SettingsController>(SettingsController());
    Get.put<DeviceInfoService>(DeviceInfoService());
  });

  tearDown(() async {
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
  });

  testWidgets('the Bots section lists the three built-in bots',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: SettingsView()));
    await tester.pumpAndSettle();

    expect(find.text('Bots'), findsOneWidget);
    for (final name in ['General Bot', 'Chat Bot', 'Phone Bot']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    // The subtitle is two lines now: the description plus the tool bundle
    // summary (slice 3), so match the description as a substring.
    expect(find.textContaining('Does everything: plans, tools, files, browser.'),
        findsOneWidget);
  });

  testWidgets('the Bots section offers creation, no delete for built-ins',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: SettingsView()));
    await tester.pumpAndSettle();

    expect(find.text('Create bot'), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);
  });

  testWidgets('deleting a custom bot removes it from the list',
      (tester) async {
    final created = await hive.createBot(name: 'Temp Bot');
    expect(created.id, startsWith('bot_custom_'));

    tester.view.physicalSize = const Size(1440, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // GetMaterialApp, not MaterialApp: the delete flow ends with a
    // Get.snackbar toast, which throws without Get's overlay.
    await tester.pumpWidget(const GetMaterialApp(home: SettingsView()));
    await tester.pumpAndSettle();

    expect(find.text('Temp Bot'), findsOneWidget);
    await tester.scrollUntilVisible(
        find.byIcon(Icons.delete_outline_rounded), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.byIcon(Icons.delete_outline_rounded));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Delete Temp Bot?'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(find.text('Temp Bot'), findsNothing);
    for (final name in ['General Bot', 'Chat Bot', 'Phone Bot']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    // The delete toast runs a 3 s timer: let it dismiss first, or
    // the binding fails the test on a pending timer.
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });
}

/// A HiveService whose bot writes complete immediately: Hive's real
/// writes can stall under testWidgets' fake async and keep the test
/// alive past its body. Reads still come from the real seeded boxes,
/// except custom bots, which live in memory here — the real bot
/// store is covered by the plain tests in custom_bot_test.dart.
class _RecordingHive extends HiveService {
  final _bots = <String, Bot>{};
  final deleteRequests = <String>[];

  @override
  Future<void> saveBot(Bot bot) async {
    _bots[bot.id] = bot;
    botsVersion.value++;
  }

  @override
  Bot? getBot(String id) => _bots[id] ?? super.getBot(id);

  @override
  List<Bot> getBots() {
    final result = super.getBots();
    final customs = _bots.values
        .where((b) => !result.any((r) => r.id == b.id))
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    return [...result, ...customs];
  }

  @override
  Future<bool> deleteBot(String id) async {
    deleteRequests.add(id);
    if (Bot.builtIns.any((b) => b.id == id)) return false;
    final removed = _bots.remove(id) != null;
    if (removed) botsVersion.value++;
    return removed;
  }
}
