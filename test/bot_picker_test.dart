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
import 'package:privatelm/models/chat_message.dart';
import 'package:privatelm/services/download_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/local_image_service.dart';
import 'package:privatelm/views/chat_view.dart';

/// Bots, slice 2 — the picker itself, against the REAL ChatView:
/// the bot chip opens the sheet, every bot is listed, and picking
/// one on a chat with history starts a new chat with that bot.
/// Unlike spaces, the bot chip is always visible — bots are on by
/// default and there is no off state.
void main() {
  late Directory dir;
  late ChatController chat;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('bot_picker_test');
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
    // already populated; seed it exactly like the other ChatView tests.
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
    // Spaces stay off (the default): the bot chip must show anyway.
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

    // A chat with one message: the bot rule only starts a fresh chat
    // when there is history to protect.
    chat.createNewChat();
    chat.messages.add(ChatMessage(
      id: 'm1',
      chatId: chat.currentSessionId.value,
      role: 'user',
      content: 'hello',
    ));
  });

  tearDown(() async {
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
  });

  Future<void> pumpChat(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: ChatView()));
    await tester.pumpAndSettle();
  }

  testWidgets('the chip opens the sheet with all three bots',
      (tester) async {
    await pumpChat(tester);

    expect(find.text('General Bot'), findsOneWidget);
    await tester.tap(find.text('General Bot'));
    await tester.pumpAndSettle();

    expect(find.text('Bot'), findsOneWidget);
    for (final name in ['General Bot', 'Chat Bot', 'Phone Bot']) {
      expect(find.text(name), findsWidgets, reason: name);
    }
    expect(find.text('Who you talk to in this chat'), findsOneWidget);
  });

  testWidgets('the bot chip shows while spaces are off', (tester) async {
    await pumpChat(tester);
    expect(Get.find<SettingsController>().spacesEnabled.value, isFalse);
    expect(find.text('General Bot'), findsOneWidget);
    // And no space chip at all.
    expect(find.text('General'), findsNothing);
  });

  testWidgets('picking a bot on a chat with history starts a new chat',
      (tester) async {
    final oldId = chat.currentSessionId.value;
    await pumpChat(tester);

    await tester.tap(find.text('General Bot'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chat Bot'));
    await tester.pumpAndSettle();

    expect(chat.activeBotId.value, Bot.chatBotId);
    expect(chat.currentSessionId.value, isNot(oldId));
    expect(chat.sessions.first.id, chat.currentSessionId.value);
    expect(chat.sessions.first.botId, Bot.chatBotId);
    // The old chat keeps the bot it actually ran with.
    final old = chat.sessions.firstWhere((s) => s.id == oldId);
    expect(old.botId, Bot.generalBotId);
  });

  testWidgets('picking a bot on an empty chat rebinds it in place',
      (tester) async {
    await pumpChat(tester);
    // A fresh, empty chat: no history to protect.
    chat.createNewChat();
    await tester.pumpAndSettle();
    final emptyId = chat.currentSessionId.value;
    expect(chat.messages, isEmpty);

    await tester.tap(find.text('General Bot'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Phone Bot'));
    await tester.pumpAndSettle();

    expect(chat.activeBotId.value, Bot.phoneBotId);
    expect(chat.currentSessionId.value, emptyId);
    expect(
        chat.sessions.firstWhere((s) => s.id == emptyId).botId,
        Bot.phoneBotId);
  });

  testWidgets('opening an old chat restores its bot', (tester) async {
    final firstId = chat.currentSessionId.value;
    await pumpChat(tester);

    // Switch to Chat Bot: history forces a new chat.
    await tester.tap(find.text('General Bot'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chat Bot'));
    await tester.pumpAndSettle();
    expect(chat.activeBotId.value, Bot.chatBotId);

    // Back to the first chat: its bot comes back with it.
    chat.openChat(firstId);
    await tester.pumpAndSettle();
    expect(chat.activeBotId.value, Bot.generalBotId);
  });

  testWidgets('creating a bot from the picker switches to it',
      (tester) async {
    await pumpChat(tester);

    await tester.tap(find.text('General Bot'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create bot'));
    await tester.pumpAndSettle();

    expect(find.text('Create bot'), findsWidgets);
    await tester.enterText(
        find.byKey(const Key('bot_name_field')), 'My Helper');
    await tester.enterText(find.byKey(const Key('bot_instructions_field')),
        'Be helpful and brief.');
    await tester.ensureVisible(find.byKey(const Key('create_bot_submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('create_bot_submit')));
    await tester.pumpAndSettle();

    expect(chat.activeBotId.value, startsWith('bot_custom_'));
    expect(find.text('My Helper'), findsOneWidget);
    final hive = Get.find<HiveService>();
    expect(hive.getBots().any((b) => b.name == 'My Helper'), isTrue);
    expect(hive.getBot(chat.activeBotId.value)?.systemCard,
        'Be helpful and brief.');

    // Reopening the picker marks it as a custom bot.
    await tester.tap(find.text('My Helper'));
    await tester.pumpAndSettle();
    expect(find.text('Custom'), findsOneWidget);
  });

  testWidgets('an empty name is blocked with an inline error',
      (tester) async {
    await pumpChat(tester);

    await tester.tap(find.text('General Bot'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create bot'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('create_bot_submit')));
    await tester.pumpAndSettle();

    expect(find.text('Enter a name for your bot.'), findsOneWidget);
    // The sheet stays open and nothing was created.
    expect(find.text('Create bot'), findsWidgets);
    expect(Get.find<HiveService>().getBots().length, 3);
    expect(chat.activeBotId.value, Bot.generalBotId);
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
