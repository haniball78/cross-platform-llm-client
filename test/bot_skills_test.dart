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
import 'package:privatelm/models/skill.dart';
import 'package:privatelm/services/device_info_service.dart';
import 'package:privatelm/services/download_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/local_image_service.dart';
import 'package:privatelm/views/chat_view.dart';
import 'package:privatelm/views/settings_view.dart';

/// Skills slice 3 — per-bot assignment.
///
/// Plain tests: the model round-trips skillIds, the built-in
/// defaults match today's behaviour, and a row written before
/// skills existed reads back correctly with no Hive migration.
/// Widget tests: the picker shows each bot's skills as chips, and
/// the Settings assignment sheet saves a new assignment.
void main() {
  group('model and store', () {
    late Directory dir;
    late HiveService hive;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('bot_skills_test');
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

    test('skillIds round-trips through toMap/fromMap', () {
      final cases = <Bot>[
        Bot.generalBot, // null
        Bot.byId(Bot.chatBotId), // []
        Bot.byId(Bot.phoneBotId), // ['skill_phone']
        Bot.builtIns[0]
            .copyWith(skillIds: ['skill_browser', 'skill_cli']),
      ];
      for (final bot in cases) {
        final again = Bot.fromMap(bot.toMap());
        expect(again.skillIds, bot.skillIds, reason: bot.id);
        expect(again.id, bot.id);
      }
    });

    test('a map without skillIds reads as null (all skills)', () {
      final map = Bot.builtIns[0].toMap()..remove('skillIds');
      expect(Bot.fromMap(map).skillIds, isNull);
      final custom = {'id': 'bot_custom_ab12cd34', 'name': 'Old'};
      expect(Bot.fromMap(custom).skillIds, isNull);
    });

    test('built-in defaults: General all, Chat none, Phone phone skill',
        () {
      expect(Bot.generalBot.skillIds, isNull);
      expect(Bot.byId(Bot.chatBotId).skillIds, isEmpty);
      expect(Bot.byId(Bot.phoneBotId).skillIds, [Skill.phoneSkillId]);
    });

    test('a custom bot defaults to all skills', () async {
      final bot = await hive.createBot(name: 'Helper');
      expect(bot.skillIds, isNull);
      expect(hive.getBot(bot.id)?.skillIds, isNull);
    });

    test('a pre-slice-3 stored row keeps today\'s behaviour', () async {
      // Simulate rows written before skills existed: the same maps
      // minus the skillIds key.
      for (final builtIn in Bot.builtIns) {
        final map = builtIn.toMap()..remove('skillIds');
        await hive.setSetting('bot_${builtIn.id}', map);
      }
      expect(hive.getBot(Bot.generalBotId)?.skillIds, isNull);
      expect(hive.getBot(Bot.chatBotId)?.skillIds, isEmpty);
      expect(hive.getBot(Bot.phoneBotId)?.skillIds, [Skill.phoneSkillId]);
      // A custom bot row without the key keeps all skills.
      final custom = await hive.createBot(name: 'Old');
      final map = custom.toMap()..remove('skillIds');
      await hive.setSetting('bot_${custom.id}', map);
      expect(hive.getBot(custom.id)?.skillIds, isNull);
    });

    test('an explicitly assigned row is never overridden by the default',
        () async {
      final map = Bot.builtIns[1].toMap()
        ..['skillIds'] = ['skill_browser'];
      await hive.setSetting('bot_${Bot.chatBotId}', map);
      expect(hive.getBot(Bot.chatBotId)?.skillIds, ['skill_browser']);
    });

    test('saveBot stores an assignment and getBots returns it', () async {
      await hive.saveBot(
          Bot.byId(Bot.chatBotId).copyWith(skillIds: [Skill.memorySkillId]));
      expect(hive.getBot(Bot.chatBotId)?.skillIds, [Skill.memorySkillId]);
      expect(
          hive
              .getBots()
              .firstWhere((b) => b.id == Bot.chatBotId)
              .skillIds,
          [Skill.memorySkillId]);
    });

    test('skillLabels: all / none / names with +N / unknown skipped', () {
      const skills = Skill.builtIns;
      expect(Bot.generalBot.skillLabels(skills), ['All skills']);
      expect(Bot.byId(Bot.chatBotId).skillLabels(skills), ['No skills']);
      expect(Bot.byId(Bot.phoneBotId).skillLabels(skills), ['Phone Control']);
      final four = Bot.builtIns[0].copyWith(skillIds: [
        Skill.phoneSkillId,
        Skill.browserSkillId,
        Skill.filesSkillId,
        Skill.memorySkillId,
      ]);
      expect(four.skillLabels(skills),
          ['Phone Control', 'Browser', 'Files & Linux', '+1']);
      final unknown = Bot.builtIns[0]
          .copyWith(skillIds: ['skill_gone', Skill.cliSkillId]);
      expect(unknown.skillLabels(skills), ['CLI Coders']);
    });

    test('allowsSkill / skillsFrom / skillPolicyLine mirror the tools',
        () {
      expect(Bot.generalBot.allowsSkill('skill_phone'), isTrue);
      expect(Bot.byId(Bot.chatBotId).allowsSkill('skill_phone'), isFalse);
      expect(Bot.byId(Bot.phoneBotId).allowsSkill('skill_phone'), isTrue);
      expect(Bot.byId(Bot.phoneBotId).allowsSkill('skill_browser'), isFalse);
      expect(
          Bot.byId(Bot.phoneBotId).skillsFrom(Skill.builtIns.map((s) => s.id)),
          ['skill_phone']);
      expect(Bot.generalBot.skillsFrom(Skill.builtIns.map((s) => s.id)),
          Skill.builtIns.map((s) => s.id).toList());
      expect(Bot.generalBot.skillPolicyLine, 'Skills: all');
      expect(Bot.byId(Bot.phoneBotId).skillPolicyLine, 'Skills: skill_phone');
    });
  });

  group('picker chips', () {
    late Directory dir;
    late ChatController chat;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('bot_skills_picker_test');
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

    testWidgets('each picker row shows its skills as chips',
        (tester) async {
      tester.view.physicalSize = const Size(1440, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const MaterialApp(home: ChatView()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('General Bot'));
      await tester.pumpAndSettle();

      expect(find.text('All skills'), findsOneWidget);
      expect(find.text('No skills'), findsOneWidget);
      expect(find.text('Phone Control'), findsOneWidget);
    });
  });

  group('assignment sheet', () {
    late Directory dir;
    late HiveService hive;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('bot_skills_sheet_test');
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
      await tester.tap(find.text(botName));
      await tester.pumpAndSettle();
      expect(find.text('Skills for $botName'), findsOneWidget);
    }

    Future<void> saveSheet(WidgetTester tester) async {
      await tester.ensureVisible(find.byKey(const Key('save_bot_skills')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('save_bot_skills')));
      await tester.pumpAndSettle();
    }

    testWidgets('the Bots list shows each bot\'s skill summary',
        (tester) async {
      await pumpSettings(tester);

      expect(find.textContaining('Skills: All skills'), findsOneWidget);
      expect(find.textContaining('Skills: No skills'), findsOneWidget);
      expect(find.textContaining('Skills: Phone Control'), findsOneWidget);
    });

    testWidgets('unchecking a skill saves the assignment', (tester) async {
      await openSheet(tester, 'General Bot');

      // Null means all: every box starts checked.
      expect(find.byKey(const Key('bot_skill_skill_browser')), findsOneWidget);
      await tester.tap(find.byKey(const Key('bot_skill_skill_browser')));
      await tester.pumpAndSettle();
      await saveSheet(tester);

      expect(
          hive.getBot(Bot.generalBotId)?.skillIds,
          [
            Skill.phoneSkillId,
            Skill.filesSkillId,
            Skill.memorySkillId,
            Skill.cliSkillId,
          ]);
    });

    testWidgets('checking a skill assigns it to a bot with none',
        (tester) async {
      await openSheet(tester, 'Chat Bot');

      await tester.tap(find.byKey(const Key('bot_skill_skill_memory')));
      await tester.pumpAndSettle();
      await saveSheet(tester);

      expect(hive.getBot(Bot.chatBotId)?.skillIds, [Skill.memorySkillId]);
    });

    testWidgets('saving without changes keeps all-skills as null',
        (tester) async {
      await openSheet(tester, 'General Bot');
      await saveSheet(tester);

      expect(hive.getBot(Bot.generalBotId)?.skillIds, isNull);
    });

    testWidgets('a disabled skill is marked off but still checkable',
        (tester) async {
      // Switch the Browser skill off in Skills: the assignment sheet
      // must grey it and mark it, yet still let it be assigned.
      final browser = Skill.builtIns
          .firstWhere((s) => s.id == Skill.browserSkillId);
      await hive.saveSkill(browser.copyWith(enabled: false));

      await openSheet(tester, 'General Bot');

      expect(find.textContaining('· Off'), findsOneWidget);
      await tester.tap(find.byKey(const Key('bot_skill_skill_browser')));
      await tester.pumpAndSettle();
      await saveSheet(tester);

      expect(hive.getBot(Bot.generalBotId)?.skillIds,
          isNot(contains(Skill.browserSkillId)));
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

/// A HiveService whose bot and skill writes complete immediately (same
/// reason as [_NoWriteHive]). Skill overrides live in memory too, so a
/// test can switch a skill off without a real Hive write; bot saves
/// replace the matching built-in row instead of only appending customs.
class _RecordingHive extends HiveService {
  final _bots = <String, Bot>{};
  final _skillOverrides = <String, Skill>{};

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
  Future<void> saveSkill(Skill skill) async {
    _skillOverrides[skill.id] = skill;
    skillsVersion.value++;
  }

  @override
  Skill? getSkill(String id) => _skillOverrides[id] ?? super.getSkill(id);

  @override
  List<Skill> getSkills() {
    final result = super.getSkills();
    return [for (final s in result) _skillOverrides[s.id] ?? s];
  }
}
