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
import 'package:privatelm/services/download_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/local_image_service.dart';
import 'package:privatelm/views/chat_view.dart';

/// The chat's Files button opens a bottom sheet listing every file
/// the agent shared into THIS chat (from the [FILE:…] markers in
/// the messages), newest first, each rendered with the same
/// SharedFileCard the chat bubble uses. A chat with no shared files
/// shows an empty state instead of a blank sheet. This test pumps
/// the REAL ChatView and opens the REAL sheet via the app-bar
/// button, on the same harness as the model-sheet scroll test
/// (google_fonts on-disk cache pre-seeded, path_provider mocked).
void main() {
  late Directory dir;
  late ChatController chat;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('chat_files_sheet_test');
    Hive.init(dir.path);
    // getApplicationDocumentsDirectory() (used by the models-dir
    // lookup in ModelController's refresh) and
    // getApplicationSupportDirectory() (used by google_fonts' on-disk
    // font cache) have no plugin in tests.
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
    // fetch as an uncaught async error, which fails the test even
    // though layout falls back to the test font. Pre-seed its on-disk
    // cache (getApplicationSupportDirectory/<family>_<hash>.ttf,
    // checked before any fetch) with a bundled font's bytes, so no
    // fetch is attempted. The bytes only need to parse as a font;
    // metrics come from the test font either way.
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
    // The assistant bubbles render Markdown with a FiraCode `code`
    // style, so pumping a chat with an assistant message loads
    // FiraCode regular too — seed it the same way, or the fetch
    // fails as an uncaught async error. Hash is the w400
    // expectedFileHash from google_fonts' FiraCode table.
    await File('${dir.path}/FiraCode_regular_'
            '4540c487fc61613210e8c63f1d1bea87c5ee4faa34f41e67d174b9eb40af64f4.ttf')
        .writeAsBytes(iconBytes);

    final hive = await HiveService().init();
    Get.put<HiveService>(hive);
    Get.put<SettingsController>(SettingsController());
    Get.put<InferenceService>(InferenceService());
    Get.put<LocalImageService>(LocalImageService());
    Get.put<DownloadService>(DownloadService());
    final modelsDir = Directory('${dir.path}/models');
    await modelsDir.create(recursive: true);
    Get.put<ModelController>(ModelController());
    // ModelController.onInit fires refreshDownloaded() unawaited, and
    // its getModelsDir() re-creates the models/ dir. Await a refresh
    // here so no stray refresh is still alive at tearDown to
    // re-create models/ mid-delete — that race fails tearDown with
    // "Directory not empty" (ENOTEMPTY) about one run in three.
    await Get.find<ModelController>().refreshDownloaded();
    Get.put<HomeController>(HomeController());
    chat = ChatController();
    Get.put<ChatController>(chat);

    chat.currentSessionId.value = 'test-session';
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
    await tester.pumpWidget(
      const MaterialApp(home: ChatView()),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openFilesSheet(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Files'));
    await tester.pumpAndSettle();
  }

  testWidgets('Files sheet lists the chat files, newest first',
      (tester) async {
    chat.messages.add(ChatMessage(
      id: 'm1',
      chatId: 'test-session',
      role: 'assistant',
      content: 'Shared notes.md\n'
          '[FILE:notes.md|480|/storage/emulated/0/Download/PrivateLM/notes.md|content://media/external/downloads/123|Hello world]',
    ));
    chat.messages.add(ChatMessage(
      id: 'm2',
      chatId: 'test-session',
      role: 'assistant',
      content: 'Shared report.docx\n'
          '[FILE:report.docx|1234|/storage/emulated/0/Download/PrivateLM/report.docx||]',
    ));
    await pumpChat(tester);
    await openFilesSheet(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('Files (2)'), findsOneWidget);
    // Both names appear twice: once in the chat bubble's card, once
    // in the sheet's card.
    expect(find.text('notes.md'), findsWidgets);
    expect(find.text('report.docx'), findsWidgets);
    // The sheet shows the newest file first: report.docx's card sits
    // above notes.md's card inside the sheet.
    final sheet = find.ancestor(
      of: find.text('Files (2)'),
      matching: find.byType(SingleChildScrollView),
    );
    final reportY = tester.getTopLeft(find.descendant(
        of: sheet, matching: find.text('report.docx')).last).dy;
    final notesY = tester.getTopLeft(find.descendant(
        of: sheet, matching: find.text('notes.md')).last).dy;
    expect(reportY, lessThan(notesY));
  });

  testWidgets('Files sheet shows the empty state when no file was shared',
      (tester) async {
    chat.messages.add(ChatMessage(
      id: 'm1',
      chatId: 'test-session',
      role: 'user',
      content: 'hi',
    ));
    await pumpChat(tester);
    await openFilesSheet(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('Files (0)'), findsOneWidget);
    expect(
        find.text(
            'No files in this chat yet — ask the agent to share a file.'),
        findsOneWidget);
  });

  testWidgets('a new empty chat still shows the Files button, and '
      'tapping it shows the empty state (2026-12-04)', (tester) async {
    // No messages at all: the chat exists but is empty.
    await pumpChat(tester);

    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Files'), findsOneWidget);
    await openFilesSheet(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('Files (0)'), findsOneWidget);
    expect(
        find.text(
            'No files in this chat yet — ask the agent to share a file.'),
        findsOneWidget);
  });
}
