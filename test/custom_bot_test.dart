import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/services/hive_service.dart';

/// Custom bots — the creation slice.
///
/// Plain tests on the real Hive store: a created bot round-trips
/// every field, ids are unique and never reused, deletion refuses
/// built-ins, and a deleted bot falls back to General Bot
/// everywhere (no session migration is needed).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late HiveService hive;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('custom_bot_test');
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

  test('createBot stores a custom bot with a stable custom id', () async {
    final bot = await hive.createBot(
      name: 'My Helper',
      instructions: 'Be helpful and brief.\nSecond line stays out.',
    );

    expect(bot.id, startsWith('bot_custom_'));
    expect(bot.id.length, 'bot_custom_'.length + 8);
    expect(bot.isBuiltIn, isFalse);
    expect(bot.kind, BotKind.general);
    expect(bot.name, 'My Helper');
    expect(bot.description, 'Be helpful and brief.');
    expect(bot.systemCard, 'Be helpful and brief.\nSecond line stays out.');
    expect(bot.icon, 'custom');
    expect(bot.allowedTools, isNull);
    expect(bot.cloud, BotCloudPolicy.allowed);
    expect(bot.preferredBrain, 'local');
    expect(bot.memory.scope, BotMemoryScope.bot);
    expect(bot.memory.longTerm, isTrue);

    // Stored at once, so the picker lists it without a relaunch.
    final stored = hive.getBot(bot.id);
    expect(stored, isNotNull);
    expect(stored!.name, 'My Helper');
    expect(stored.systemCard, bot.systemCard);
    final all = hive.getBots();
    expect(all.length, 4);
    expect(all.sublist(0, 3).map((b) => b.id),
        [Bot.generalBotId, Bot.chatBotId, Bot.phoneBotId]);
    expect(all.last.id, bot.id);
  });

  test('local-only creation refuses the cloud', () async {
    final bot = await hive.createBot(name: 'Secret', localOnly: true);
    expect(bot.cloud, BotCloudPolicy.localOnly);
    expect(bot.promptCard, contains('Secret'));
  });

  test('empty instructions get the default card and Custom description',
      () async {
    final bot = await hive.createBot(name: 'Plain');
    expect(bot.description, 'Custom bot');
    expect(bot.systemCard, contains('helpful assistant'));
  });

  test('every creation gets a unique id; duplicate names are allowed',
      () async {
    final a = await hive.createBot(name: 'Same Name');
    final b = await hive.createBot(name: 'Same Name');
    final c = await hive.createBot(name: 'Same Name');

    expect({a.id, b.id, c.id}.length, 3);
    expect(hive.getBots().where((bot) => bot.name == 'Same Name').length, 3);
  });

  test('a created bot survives a relaunch', () async {
    final created =
        await hive.createBot(name: 'Keeper', instructions: 'Remember me.');

    // A new HiveService on the same boxes re-runs the seeding pass.
    final relaunched = await HiveService().init();
    final again = relaunched.getBot(created.id);
    expect(again, isNotNull);
    expect(again!.name, 'Keeper');
    expect(again.systemCard, 'Remember me.');
    expect(again.id, created.id);
    expect(relaunched.getBots().any((b) => b.id == created.id), isTrue);
  });

  test('deleteBot removes a custom bot and refuses built-ins', () async {
    final custom = await hive.createBot(name: 'Temp');

    expect(await hive.deleteBot(custom.id), isTrue);
    expect(hive.getBot(custom.id), isNull);
    expect(hive.getBots().any((b) => b.id == custom.id), isFalse);

    // Built-ins, unknown ids and empties are refused, not crashes.
    expect(await hive.deleteBot(Bot.generalBotId), isFalse);
    expect(await hive.deleteBot(Bot.chatBotId), isFalse);
    expect(await hive.deleteBot(Bot.phoneBotId), isFalse);
    expect(hive.getBots().length, 3);
    expect(await hive.deleteBot('gone'), isFalse);
    expect(await hive.deleteBot(''), isFalse);
  });

  test('deleting the last-used bot resets the last-bot pointer', () async {
    final custom = await hive.createBot(name: 'Last Used');
    await hive.setSetting(AppConstants.keyLastBotId, custom.id);

    expect(await hive.deleteBot(custom.id), isTrue);
    expect(hive.getSetting<String>(AppConstants.keyLastBotId),
        Bot.generalBotId);
  });

  test('a deleted bot id falls back to General everywhere', () async {
    final custom = await hive.createBot(name: 'Gone');
    await hive.deleteBot(custom.id);

    expect(hive.getBot(custom.id), isNull);
    expect(Bot.byId(custom.id), Bot.generalBot);
  });

  test('a Phone row seeded before the tools reconciliation reads back reconciled', () async {
    // The old seed's 19-entry list: phone tools + browser tools + remember.
    const oldTools = [
      'listTools',
      'tap',
      'clickText',
      'swipe',
      'back',
      'home',
      'recents',
      'dumpScreen',
      'wirelessStatus',
      'wirelessShell',
      'guestBrowserNavigate',
      'guestBrowserClick',
      'guestBrowserType',
      'guestBrowserScroll',
      'guestBrowserDump',
      'guestBrowserBack',
      'guestBrowserForward',
      'guestBrowserScreenshot',
      'remember',
    ];
    const reconciledTools = [
      'listTools',
      'now',
      'tap',
      'clickText',
      'swipe',
      'back',
      'home',
      'recents',
      'dumpScreen',
      'visionScreen',
      'openApp',
      'typeText',
      'prepareMessage',
      'scroll',
      'copyText',
      'setAlarm',
      'createReminder',
      'wirelessStatus',
      'wirelessShell',
    ];
    final box = Hive.box(AppConstants.settingsBox);
    final row = Map<String, dynamic>.from(
      box.get('bot_${Bot.phoneBotId}') as Map,
    );
    row['allowedTools'] = oldTools;
    row.remove('skillIds');
    await box.put('bot_${Bot.phoneBotId}', row);

    final phone = hive.getBot(Bot.phoneBotId)!;
    expect(phone.allowedTools, reconciledTools);
    expect(phone.toolBundleIds, ['skill_phone']);
    expect(
      hive
          .getBots()
          .firstWhere((b) => b.id == Bot.phoneBotId)
          .allowedTools,
      reconciledTools,
    );
  });
}
