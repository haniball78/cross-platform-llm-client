import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/chat_controller.dart';
import 'package:privatelm/controllers/home_controller.dart';
import 'package:privatelm/controllers/model_controller.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/models/tool_bundle.dart';
import 'package:privatelm/services/device_info_service.dart';
import 'package:privatelm/services/download_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/local_image_service.dart';
import 'package:privatelm/views/chat_view.dart';
import 'package:privatelm/views/settings_view.dart';

/// Tools slice 3 — per-bot assignment.
///
/// Plain tests: the model round-trips toolBundleIds, the built-in
/// defaults match today's behaviour, and a row written before
/// tool bundles existed reads back correctly with no Hive migration.
/// Widget tests: the picker shows each bot's tool bundles as chips, and
/// the Settings assignment sheet saves a new assignment.
void main() {
  group('model and store', () {
    late Directory dir;
    late HiveService hive;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('bot_tools_test');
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
      hive = await HiveService().init();
    });

    tearDown(() async {
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'), null);
    });

    test('toolBundleIds round-trips through toMap/fromMap', () {
      final cases = <Bot>[
        Bot.generalBot, // null
        Bot.byId(Bot.chatBotId), // []
        Bot.byId(Bot.phoneBotId), // ['skill_phone']
        Bot.builtIns[0]
            .copyWith(toolBundleIds: ['skill_browser', 'skill_cli']),
      ];
      for (final bot in cases) {
        final again = Bot.fromMap(bot.toMap());
        expect(again.toolBundleIds, bot.toolBundleIds, reason: bot.id);
        expect(again.id, bot.id);
      }
    });

    test('a map without the stored skillIds key reads as null (all tool bundles)', () {
      final map = Bot.builtIns[0].toMap()..remove('skillIds');
      expect(Bot.fromMap(map).toolBundleIds, isNull);
      final custom = {'id': 'bot_custom_ab12cd34', 'name': 'Old'};
      expect(Bot.fromMap(custom).toolBundleIds, isNull);
    });

    test('built-in defaults: General all, Chat none, Phone phone tool bundle',
        () {
      expect(Bot.generalBot.toolBundleIds, isNull);
      expect(Bot.byId(Bot.chatBotId).toolBundleIds, isEmpty);
      expect(Bot.byId(Bot.phoneBotId).toolBundleIds, [ToolBundle.phoneToolBundleId]);
    });

    test('a custom bot defaults to all tool bundles', () async {
      final bot = await hive.createBot(name: 'Helper');
      expect(bot.toolBundleIds, isNull);
      expect(hive.getBot(bot.id)?.toolBundleIds, isNull);
    });

    test('a pre-slice-3 stored row keeps today\'s behaviour', () async {
      // Simulate rows written before tool bundles existed: the same maps
      // minus the stored 'skillIds' key.
      for (final builtIn in Bot.builtIns) {
        final map = builtIn.toMap()..remove('skillIds');
        await hive.setSetting('bot_${builtIn.id}', map);
      }
      expect(hive.getBot(Bot.generalBotId)?.toolBundleIds, isNull);
      expect(hive.getBot(Bot.chatBotId)?.toolBundleIds, isEmpty);
      expect(hive.getBot(Bot.phoneBotId)?.toolBundleIds, [ToolBundle.phoneToolBundleId]);
      // A custom bot row without the key keeps all tool bundles.
      final custom = await hive.createBot(name: 'Old');
      final map = custom.toMap()..remove('skillIds');
      await hive.setSetting('bot_${custom.id}', map);
      expect(hive.getBot(custom.id)?.toolBundleIds, isNull);
    });

    test('an explicitly assigned row is never overridden by the default',
        () async {
      final map = Bot.builtIns[1].toMap()
        ..['skillIds'] = ['skill_browser'];
      await hive.setSetting('bot_${Bot.chatBotId}', map);
      expect(hive.getBot(Bot.chatBotId)?.toolBundleIds, ['skill_browser']);
    });

    test('saveBot stores an assignment and getBots returns it', () async {
      await hive.saveBot(
          Bot.byId(Bot.chatBotId).copyWith(toolBundleIds: [ToolBundle.memoryToolBundleId]));
      expect(hive.getBot(Bot.chatBotId)?.toolBundleIds, [ToolBundle.memoryToolBundleId]);
      expect(
          hive
              .getBots()
              .firstWhere((b) => b.id == Bot.chatBotId)
              .toolBundleIds,
          [ToolBundle.memoryToolBundleId]);
    });

    test('toolBundleLabels: all / none / names with +N / unknown skipped', () {
      const toolBundles = ToolBundle.builtIns;
      expect(Bot.generalBot.toolBundleLabels(toolBundles), ['All tool bundles']);
      expect(Bot.byId(Bot.chatBotId).toolBundleLabels(toolBundles), ['No tool bundles']);
      expect(Bot.byId(Bot.phoneBotId).toolBundleLabels(toolBundles), ['Phone Control']);
      final four = Bot.builtIns[0].copyWith(toolBundleIds: [
        ToolBundle.phoneToolBundleId,
        ToolBundle.browserToolBundleId,
        ToolBundle.filesToolBundleId,
        ToolBundle.memoryToolBundleId,
      ]);
      expect(four.toolBundleLabels(toolBundles),
          ['Phone Control', 'Browser', 'Files & Linux', '+1']);
      final unknown = Bot.builtIns[0]
          .copyWith(toolBundleIds: ['skill_gone', ToolBundle.cliToolBundleId]);
      expect(unknown.toolBundleLabels(toolBundles), ['CLI Coders']);
    });

    test('allowsToolBundle / toolBundlesFrom / toolBundlePolicyLine mirror the tools',
        () {
      expect(Bot.generalBot.allowsToolBundle('skill_phone'), isTrue);
      expect(Bot.byId(Bot.chatBotId).allowsToolBundle('skill_phone'), isFalse);
      expect(Bot.byId(Bot.phoneBotId).allowsToolBundle('skill_phone'), isTrue);
      expect(Bot.byId(Bot.phoneBotId).allowsToolBundle('skill_browser'), isFalse);
      expect(
          Bot.byId(Bot.phoneBotId).toolBundlesFrom(ToolBundle.builtIns.map((s) => s.id)),
          ['skill_phone']);
      expect(Bot.generalBot.toolBundlesFrom(ToolBundle.builtIns.map((s) => s.id)),
          ToolBundle.builtIns.map((s) => s.id).toList());
      expect(Bot.generalBot.toolBundlePolicyLine, 'Tools: all');
      expect(Bot.byId(Bot.phoneBotId).toolBundlePolicyLine, 'Tools: skill_phone');
    });
  });

  group('picker chips', () {
    late Directory dir;
    late ChatController chat;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('bot_tools_picker_test');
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
      // google_fonts fetches Inter at runtime unless its on-disk cache
      // is already populated; seed it exactly like bot_picker_test.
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

      final hive = await _NoWriteHive().init();
      Get.put<HiveService>(hive);
      Get.put<SettingsController>(SettingsController());
      Get.put<InferenceService>(InferenceService());
      Get.put<LocalImageService>(LocalImageService());
      Get.put<DownloadService>(DownloadService());
      final modelsDir = Directory('${dir.path}/models');
      await modelsDir.create(recursive: true);
      Get.put<ModelController>(ModelController());
      await Get.find<ModelController>().refreshDownloaded();
      Get.put<HomeController>(HomeController());
      chat = ChatController();
      Get.put<ChatController>(chat);
      chat.createNewChat();
    });

    tearDown(() async {
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'), null);
    });

    testWidgets('each picker row shows its tool bundles as chips',
        (tester) async {
      tester.view.physicalSize = const Size(1440, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const MaterialApp(home: ChatView()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('General Bot'));
      await tester.pumpAndSettle();

      expect(find.text('All tool bundles'), findsOneWidget);
      expect(find.text('No tool bundles'), findsOneWidget);
      expect(find.text('Phone Control'), findsOneWidget);
    });
  });

  group('assignment sheet', () {
    late Directory dir;
    late HiveService hive;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('bot_tools_sheet_test');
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
      // google_fonts fetches Inter at runtime unless its on-disk cache
      // is already populated; seed it exactly like bot_settings_test.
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

    Future<void> pumpSettings(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const GetMaterialApp(home: SettingsView()));
      await tester.pumpAndSettle();
    }

    Future<void> openSheet(WidgetTester tester, String botName) async {
      await pumpSettings(tester);
      await tester.scrollUntilVisible(find.text(botName), 200,
          scrollable: find.byType(Scrollable).last);
      await tester.ensureVisible(find.text(botName));
      await tester.pumpAndSettle();
      await tester.tap(find.text(botName));
      await tester.pumpAndSettle();
      expect(find.text('Tools for $botName'), findsOneWidget);
    }

    Future<void> saveSheet(WidgetTester tester) async {
      await tester.ensureVisible(find.byKey(const Key('save_bot_tools')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('save_bot_tools')));
      await tester.pumpAndSettle();
    }

    testWidgets('the Bots list shows each bot\'s tool bundle summary',
        (tester) async {
      await pumpSettings(tester);

      expect(find.textContaining('Tools: All tool bundles'), findsOneWidget);
      expect(find.textContaining('Tools: No tool bundles'), findsOneWidget);
      expect(find.textContaining('Tools: Phone Control'), findsOneWidget);
    });

    testWidgets('unchecking a tool bundle saves the assignment', (tester) async {
      await openSheet(tester, 'General Bot');

      // Null means all: every box starts checked.
      expect(find.byKey(const Key('bot_tool_skill_browser')), findsOneWidget);
      await tester.tap(find.byKey(const Key('bot_tool_skill_browser')));
      await tester.pumpAndSettle();
      await saveSheet(tester);

      expect(
          hive.getBot(Bot.generalBotId)?.toolBundleIds,
          [
            ToolBundle.phoneToolBundleId,
            ToolBundle.filesToolBundleId,
            ToolBundle.memoryToolBundleId,
            ToolBundle.cliToolBundleId,
          ]);
    });

    testWidgets('checking a tool bundle assigns it to a bot with none',
        (tester) async {
      await openSheet(tester, 'Chat Bot');

      await tester.tap(find.byKey(const Key('bot_tool_skill_memory')));
      await tester.pumpAndSettle();
      await saveSheet(tester);

      expect(hive.getBot(Bot.chatBotId)?.toolBundleIds, [ToolBundle.memoryToolBundleId]);
    });

    testWidgets('saving without changes keeps all-tool bundles as null',
        (tester) async {
      await openSheet(tester, 'General Bot');
      await saveSheet(tester);

      expect(hive.getBot(Bot.generalBotId)?.toolBundleIds, isNull);
    });

    testWidgets('a disabled tool bundle is marked off but still checkable',
        (tester) async {
      // Switch the Browser tool bundle off in Tools: the assignment sheet
      // must grey it and mark it, yet still let it be assigned.
      final browser = ToolBundle.builtIns
          .firstWhere((s) => s.id == ToolBundle.browserToolBundleId);
      await hive.saveToolBundle(browser.copyWith(enabled: false));

      await openSheet(tester, 'General Bot');

      expect(find.textContaining('· Off'), findsOneWidget);
      await tester.tap(find.byKey(const Key('bot_tool_skill_browser')));
      await tester.pumpAndSettle();
      await saveSheet(tester);

      expect(hive.getBot(Bot.generalBotId)?.toolBundleIds,
          isNot(contains(ToolBundle.browserToolBundleId)));
    });
  });
}

/// A HiveService whose writes complete immediately: Hive's real writes
/// can stall under testWidgets' fake async and keep the test alive past
/// its body. Reads still come from the real seeded boxes, except bots,
/// which live in memory here — the real bot store is covered by the
/// plain tests in custom_bot_test.dart.
class _NoWriteHive extends HiveService {
  final _bots = <String, Bot>{};

  @override
  Future<void> setSetting(String key, dynamic value) async {}

  @override
  Future<void> saveSession(String id, Map<String, dynamic> data) async {}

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
}

/// A HiveService whose bot and tool bundle writes complete immediately (same
/// reason as [_NoWriteHive]). ToolBundle overrides live in memory too, so a
/// test can switch a tool bundle off without a real Hive write; bot saves
/// replace the matching built-in row instead of only appending customs.
class _RecordingHive extends HiveService {
  final _bots = <String, Bot>{};
  final _toolBundleOverrides = <String, ToolBundle>{};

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
    return [
      for (final b in result) _bots[b.id] ?? b,
      ...customs,
    ];
  }

  @override
  Future<void> saveToolBundle(ToolBundle toolBundle) async {
    _toolBundleOverrides[toolBundle.id] = toolBundle;
    toolBundlesVersion.value++;
  }

  @override
  ToolBundle? getToolBundle(String id) => _toolBundleOverrides[id] ?? super.getToolBundle(id);

  @override
  List<ToolBundle> getToolBundles() {
    final result = super.getToolBundles();
    return [for (final s in result) _toolBundleOverrides[s.id] ?? s];
  }
}
