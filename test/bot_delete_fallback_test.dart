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
import 'package:privatelm/services/device_info_service.dart';
import 'package:privatelm/services/download_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/local_image_service.dart';
import 'package:privatelm/views/chat_view.dart';
import 'package:privatelm/views/settings_view.dart';

/// Device test #14, G.5 — deleting the ACTIVE custom bot from
/// Settings must rebind the live chat to General Bot (chip + picker
/// check), not just remove the bot from the lists. The stored
/// last-bot pointer was reset by deleteBot, but the live session's
/// activeBotId Rx was not, so the chip kept the deleted name and the
/// picker showed no bot checked until General was picked by hand.
///
/// Both views are pumped in one tree (chat above settings, no
/// navigation): the chat stays mounted across the delete, so its chip
/// Obx only rebuilds when activeBotId actually changes — exactly the
/// live-tree property the device case had. (Driving the delete through
/// Get.to navigation instead left the next test's Get registrations
/// gone by body time — see the probe history in the commit message.)
void main() {
  late Directory dir;
  late HiveService hive;
  late ChatController chat;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('bot_delete_fallback_test');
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

    hive = await _NoWriteHive().init();
    Get.put<HiveService>(hive);
    Get.put<SettingsController>(SettingsController());
    Get.put<DeviceInfoService>(DeviceInfoService());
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

  /// Chat above settings in one tree: the chat stays mounted across
  /// the delete, so a stale chip can only be hidden by a real rebind.
  /// 4800 px tall so each half gets the same 800 logical px the
  /// Settings tests use — otherwise the Bots rows below the fold are
  /// never built by the ListView and the name counts below are wrong.
  Future<void> pumpBoth(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 4800);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const GetMaterialApp(
      home: Scaffold(
        body: Column(children: [
          Expanded(child: ChatView()),
          Expanded(child: SettingsView()),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
  }

  /// Creates a custom bot, switches the live chat to it, and gives
  /// that chat history too — the device case: the user chatted with
  /// the bot, then deleted it from Settings.
  Future<Bot> openCustomBotChat(String name) async {
    final bot = await hive.createBot(
      name: name,
      instructions: 'You are a test bot. Answer in one short sentence.',
    );
    await chat.setActiveBot(bot.id);
    chat.messages.add(ChatMessage(
      id: 'm-$name',
      chatId: chat.currentSessionId.value,
      role: 'user',
      content: 'hello',
    ));
    return bot;
  }

  /// Deletes [bot] through its Settings row and confirms.
  Future<void> deleteBotFromSettings(
      WidgetTester tester, Bot bot) async {
    final deleteButton = find.byKey(Key('delete_bot_${bot.id}'));
    final scrollable =
        find.ancestor(of: deleteButton, matching: find.byType(Scrollable));
    await tester.scrollUntilVisible(deleteButton, 200,
        scrollable: scrollable);
    await tester.ensureVisible(deleteButton);
    await tester.pumpAndSettle();
    await tester.tap(deleteButton);
    await tester.pumpAndSettle();
    expect(find.text('Delete ${bot.name}?'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
  }

  testWidgets('deleting the active custom bot rebinds the live chat '
      'to General Bot', (tester) async {
    final night = await openCustomBotChat('Night Bot');
    final liveId = chat.currentSessionId.value;
    await pumpBoth(tester);

    // The name shows twice: the chat chip and the Settings row.
    expect(find.text('Night Bot'), findsNWidgets(2));
    expect(find.text('General Bot'), findsOneWidget);
    await deleteBotFromSettings(tester, night);

    // The live session follows the confirm sheet's promise without
    // a manual switch: a fresh General chat, chip and picker agree.
    expect(chat.activeBotId.value, Bot.generalBotId);
    expect(chat.currentSessionId.value, isNot(liveId));
    expect(find.text('Night Bot'), findsNothing);
    expect(find.text('General Bot'), findsNWidgets(2));

    // The delete toast runs a 3 s timer and carries its own green
    // check icon: let it dismiss first, or the picker check below
    // is not the only check_circle_rounded on screen.
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    // The chip is the first 'General Bot' in tree order (chat first).
    await tester.tap(find.text('General Bot').first);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    expect(find.text('Night Bot'), findsNothing);
  });

  testWidgets('deleting a non-active custom bot leaves the live chat '
      'alone', (tester) async {
    final night = await openCustomBotChat('Night Bot');
    final other = await hive.createBot(name: 'Other Bot');
    final liveId = chat.currentSessionId.value;
    await pumpBoth(tester);

    expect(find.text('Night Bot'), findsNWidgets(2));
    await deleteBotFromSettings(tester, other);

    expect(chat.activeBotId.value, night.id);
    expect(chat.currentSessionId.value, liveId);
    expect(find.text('Night Bot'), findsNWidgets(2));
    expect(find.text('Other Bot'), findsNothing);

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });
}

/// A HiveService whose writes complete immediately: Hive's real
/// writes can stall under testWidgets' fake async and keep the test
/// alive past its body. Reads still come from the real seeded boxes,
/// except bots, which live in memory here — the real bot store is
/// covered by the plain tests in custom_bot_test.dart.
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

  @override
  Future<bool> deleteBot(String id) async {
    if (Bot.builtIns.any((b) => b.id == id)) return false;
    final removed = _bots.remove(id) != null;
    if (removed) botsVersion.value++;
    return removed;
  }
}
