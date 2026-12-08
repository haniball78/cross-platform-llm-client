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
import 'package:privatelm/models/chat_multi_select.dart';
import 'package:privatelm/models/chat_session.dart';
import 'package:privatelm/services/device_info_service.dart';
import 'package:privatelm/services/download_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/local_image_service.dart';
import 'package:privatelm/widgets/chat_drawer.dart';

/// S9 — multi-delete in the chat list.
///
/// The selection state machine is pure Dart (unit-tested on its own);
/// the delete action is tested through the controller and through the
/// drawer UI. Seeded chats are scratch sessions in a temp Hive dir —
/// nothing here touches the user's real chats.
void main() {
  group('ChatMultiSelect', () {
    test('starts idle with an empty selection', () {
      final select = ChatMultiSelect();
      expect(select.isSelecting, isFalse);
      expect(select.count, 0);
      expect(select.selected, isEmpty);
      expect(select.isSelected('s1'), isFalse);
      expect(select.isAllSelected(['s1']), isFalse);
    });

    test('toggle and select-all are no-ops outside selection mode', () {
      final select = ChatMultiSelect();
      select.toggle('s1');
      select.selectAll(['s1', 's2']);
      expect(select.count, 0);
      expect(select.isSelecting, isFalse);
    });

    test('enter, toggle, select-all, deselect, exit', () {
      final select = ChatMultiSelect();
      select.enter();
      expect(select.isSelecting, isTrue);
      expect(select.count, 0);

      select.toggle('s1');
      expect(select.isSelected('s1'), isTrue);
      expect(select.count, 1);
      select.toggle('s1');
      expect(select.isSelected('s1'), isFalse);
      expect(select.count, 0);

      select.selectAll(['s1', 's2', 's3']);
      expect(select.count, 3);
      expect(select.isAllSelected(['s1', 's2', 's3']), isTrue);
      select.toggle('s2');
      expect(select.isAllSelected(['s1', 's2', 's3']), isFalse);
      expect(select.count, 2);

      select.deselectAll();
      expect(select.count, 0);
      expect(select.isSelecting, isTrue);
      expect(select.isAllSelected(['s1']), isFalse);

      select.selectAll(['s1']);
      select.exit();
      expect(select.isSelecting, isFalse);
      expect(select.count, 0);
      expect(select.selected, isEmpty);
    });

    test('isAllSelected is false when there is nothing visible', () {
      final select = ChatMultiSelect()..enter();
      expect(select.isAllSelected([]), isFalse);
    });

    test('selected returns a copy', () {
      final select = ChatMultiSelect()
        ..enter()
        ..toggle('s1');
      final copy = select.selected;
      copy.add('s2');
      expect(select.count, 1);
      expect(select.isSelected('s2'), isFalse);
    });
  });

  group('ChatDrawer multi-delete', () {
    late Directory dir;
    late HiveService hive;
    late ChatController chat;

    Future<void> seedSessions() async {
      final now = DateTime.now();
      final seeds = [
        ChatSession(
            id: 's1',
            title: 'Alpha chat',
            lastMessage: 'hello alpha',
            updatedAt: now),
        ChatSession(
            id: 's2',
            title: 'Beta chat',
            lastMessage: 'hello beta',
            updatedAt: now.subtract(const Duration(days: 1))),
        ChatSession(
            id: 's3',
            title: 'Gamma chat',
            lastMessage: 'hello gamma',
            updatedAt: now.subtract(const Duration(days: 2))),
      ];
      for (final s in seeds) {
        await hive.saveSession(s.id, s.toMap());
      }
      chat.loadSessions();
    }

    setUp(() async {
      // Close boxes left open by the previous test. tearDown cannot await
      // Hive cleanup: UI-triggered deletes leave pending writes that stall
      // in the testWidgets zone, so the close happens here, where real
      // async works. The close may fail (box file already deleted by the
      // previous tearDown) or time out on a pending write that will never
      // land; either way the next openBox reopens fresh, and every test
      // seeds the same three ids, so isolation holds.
      try {
        await Hive.close().timeout(const Duration(seconds: 2));
      } catch (_) {}
      dir = await Directory.systemTemp.createTemp('chat_multi_delete_test');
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
      // is already populated; seed it exactly like the other ChatView
      // tests.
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

      hive = await HiveService().init();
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
      // Seeded here, not in the test bodies: real-async IO awaits stall
      // inside testWidgets bodies, so every test gets its sessions here.
      await seedSessions();
    });

    tearDown(() async {
      Get.reset();
      // Do NOT await Hive.deleteFromDisk() here: after a UI-triggered
      // delete, pending Hive writes never land in the testWidgets zone
      // and deleteFromDisk waits on them forever (runner hangs). The
      // next setUp closes the boxes (real async) and this deletes the
      // files, so nothing leaks between tests.
      await dir.delete(recursive: true);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'), null);
    });

    Future<void> pumpDrawer(WidgetTester tester) async {
      await tester.pumpWidget(const GetMaterialApp(
        home: Scaffold(body: ChatDrawer()),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> enterSelectionMode(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('multi_delete_button')));
      await tester.pumpAndSettle();
      expect(find.text('Select chats'), findsOneWidget);
    }

    Future<void> confirmDelete(WidgetTester tester, int n) async {
      await tester.tap(find.text('Delete ($n)'));
      await tester.pumpAndSettle();
      expect(find.text('Delete $n chats?'), findsOneWidget);
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
    }

    List<String> hiveSessionIds() => hive
        .getAllSessions()
        .map((m) => m['id'] as String)
        .toList();

    test('deleteChats removes only the given ids from list and Hive',
        () async {
      chat.openChat('s1');
      chat.messages.add(ChatMessage(
        id: 'm1',
        chatId: 's1',
        role: 'user',
        content: 'hello',
      ));

      chat.deleteChats(['s1', 's3']);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(chat.sessions.map((s) => s.id).toList(), ['s2']);
      expect(hiveSessionIds(), ['s2']);
      // The open chat was deleted: it is cleared.
      expect(chat.currentSessionId.value, isEmpty);
      expect(chat.messages, isEmpty);
    });

    test('deleteChats with an empty set is a no-op', () async {
      chat.deleteChats([]);
      expect(chat.sessions.map((s) => s.id).toList(),
          ['s1', 's2', 's3']);
      expect(hiveSessionIds(), ['s1', 's2', 's3']);
    });

    testWidgets('select two chats and delete only those', (tester) async {
      await pumpDrawer(tester);
      expect(find.text('Alpha chat'), findsOneWidget);
      expect(find.text('Beta chat'), findsOneWidget);
      expect(find.text('Gamma chat'), findsOneWidget);

      await enterSelectionMode(tester);
      await tester.tap(find.text('Alpha chat'));
      await tester.tap(find.text('Beta chat'));
      await tester.pumpAndSettle();
      expect(find.text('2 selected'), findsOneWidget);
      expect(find.text('Delete (2)'), findsOneWidget);

      await confirmDelete(tester, 2);

      expect(find.text('Alpha chat'), findsNothing);
      expect(find.text('Beta chat'), findsNothing);
      expect(find.text('Gamma chat'), findsOneWidget);
      expect(find.text('Chats'), findsOneWidget);
      expect(chat.sessions.map((s) => s.id).toList(), ['s3']);
      expect(hiveSessionIds(), ['s3']);
    });

    testWidgets('select all, deselect one, delete the rest',
        (tester) async {
      await pumpDrawer(tester);

      await enterSelectionMode(tester);
      await tester.tap(find.byKey(const Key('select_all_button')));
      await tester.pumpAndSettle();
      expect(find.text('3 selected'), findsOneWidget);
      expect(find.text('Deselect all'), findsOneWidget);
      expect(find.text('Delete (3)'), findsOneWidget);

      await tester.tap(find.text('Gamma chat'));
      await tester.pumpAndSettle();
      expect(find.text('2 selected'), findsOneWidget);
      expect(find.text('Select all'), findsOneWidget);

      await confirmDelete(tester, 2);

      expect(find.text('Alpha chat'), findsNothing);
      expect(find.text('Beta chat'), findsNothing);
      expect(find.text('Gamma chat'), findsOneWidget);
      expect(chat.sessions.map((s) => s.id).toList(), ['s3']);
    });

    testWidgets('cancel exits selection mode without deleting',
        (tester) async {
      await pumpDrawer(tester);

      await enterSelectionMode(tester);
      await tester.tap(find.text('Alpha chat'));
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);

      await tester.tap(find.byKey(const Key('cancel_multi_delete')));
      await tester.pumpAndSettle();
      expect(find.text('Chats'), findsOneWidget);
      expect(find.text('Delete (1)'), findsNothing);
      expect(find.text('Alpha chat'), findsOneWidget);
      expect(find.text('Beta chat'), findsOneWidget);
      expect(find.text('Gamma chat'), findsOneWidget);
      expect(chat.sessions.length, 3);
    });

    testWidgets('deleting the open chat clears it', (tester) async {
      chat.openChat('s1');
      chat.messages.add(ChatMessage(
        id: 'm1',
        chatId: 's1',
        role: 'user',
        content: 'hello',
      ));
      await pumpDrawer(tester);

      await enterSelectionMode(tester);
      await tester.tap(find.text('Alpha chat'));
      await tester.pumpAndSettle();
      await confirmDelete(tester, 1);

      expect(chat.currentSessionId.value, isEmpty);
      expect(chat.messages, isEmpty);
      expect(chat.sessions.map((s) => s.id).toList(), ['s2', 's3']);
    });
  });
}
