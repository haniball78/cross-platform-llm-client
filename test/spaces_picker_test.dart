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
import 'package:privatelm/models/chat_message.dart';
import 'package:privatelm/models/space.dart';
import 'package:privatelm/services/download_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/local_image_service.dart';
import 'package:privatelm/views/chat_view.dart';

/// Phase 4, slice 2 — the picker itself, against the REAL ChatView:
/// the space chip opens the sheet, every space is listed, and picking
/// one on a chat with history starts a new chat in that space.
void main() {
  late Directory dir;
  late ChatController chat;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('spaces_picker_test');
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
    // The picker only exists while spaces are enabled; the off state is
    // covered here by the last test.
    Get.find<SettingsController>().spacesEnabled.value = true;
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

    // A chat with one message: the space rule only starts a fresh chat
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

  testWidgets('the chip opens the sheet with all five spaces', (tester) async {
    await pumpChat(tester);

    expect(find.text('General'), findsOneWidget);
    await tester.tap(find.text('General'));
    await tester.pumpAndSettle();

    expect(find.text('Space'), findsOneWidget);
    for (final name in [
      'General',
      'Coding / Linux',
      'Phone Automation',
      'Writing / Research',
      'Private',
    ]) {
      expect(find.text(name), findsWidgets, reason: name);
    }
    expect(find.text('Rules, tools and memory for this chat'), findsOneWidget);
  });

  testWidgets('picking a space on a chat with history starts a new chat',
      (tester) async {
    final oldId = chat.currentSessionId.value;
    await pumpChat(tester);

    await tester.tap(find.text('General'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Private'));
    await tester.pumpAndSettle();

    expect(chat.activeSpaceId.value, 'private');
    expect(chat.currentSessionId.value, isNot(oldId));
    expect(chat.sessions.first.id, chat.currentSessionId.value);
    expect(chat.sessions.first.spaceId, 'private');
    // The old chat keeps the space it actually ran in.
    final old = chat.sessions.firstWhere((s) => s.id == oldId);
    expect(old.spaceId, 'general');
  });

  group('a newly created space', () {
    late Space created;

    // Runs before the test body's fake-async zone, so the Hive write
    // lands normally; the test itself only reads through the app.
    setUp(() async {
      created = await Get.find<HiveService>()
          .createSpace(kind: SpaceKind.writing);
    });

    testWidgets('appears in the picker without a relaunch', (tester) async {
      expect(created.isBuiltIn, isFalse);
      await pumpChat(tester);

      await tester.tap(find.text('General'));
      await tester.pumpAndSettle();

      // It is offered next to the five built-ins, read live from Hive.
      expect(find.text('New writing space'), findsOneWidget);
      expect(chat.spaces.any((s) => s.id == created.id), isTrue);
    });
  });

  testWidgets('no chip while spaces are off; it returns when enabled',
      (tester) async {
    await pumpChat(tester);
    expect(find.text('General'), findsOneWidget);

    await Get.find<SettingsController>().setSpacesEnabled(false);
    await tester.pumpAndSettle();
    expect(find.text('General'), findsNothing);

    // Re-enabling brings the chip back without a relaunch.
    await Get.find<SettingsController>().setSpacesEnabled(true);
    await tester.pumpAndSettle();
    expect(find.text('General'), findsOneWidget);
  });
}

/// A HiveService whose writes complete immediately: Hive's real writes
/// can stall under testWidgets' fake async and keep the test alive past
/// its body. Reads still come from the real seeded boxes.
class _NoWriteHive extends HiveService {
  @override
  Future<void> setSetting(String key, dynamic value) async {}

  @override
  Future<void> saveSession(String id, Map<String, dynamic> data) async {}
}
