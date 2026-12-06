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

/// The chat model sheet must stay usable when its content is taller
/// than the screen. On the phone it rendered "BOTTOM OVERFLOWED BY
/// 161 PIXELS" and the "Phone tools" section — the Both / Local /
/// Cloud brain-mode chips — sat below the bottom edge, unreachable,
/// because the sheet was a plain Column with no scroll view and the
/// bottom sheet was not scroll-controlled. The fix wraps the sheet
/// content in a SingleChildScrollView and passes isScrollControlled:
/// true, so the sheet scrolls whenever its content exceeds the
/// viewport. This test pumps the REAL ChatView and opens the REAL
/// sheet (via the app-bar title tap) in a short phone-like viewport.
void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('model_sheet_scroll_test');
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

    final hive = await HiveService().init();
    Get.put<HiveService>(hive);
    Get.put<SettingsController>(SettingsController());
    final inf = InferenceService();
    Get.put<InferenceService>(inf);
    Get.put<LocalImageService>(LocalImageService());
    Get.put<DownloadService>(DownloadService());
    // Create the downloaded model files BEFORE ModelController is
    // registered: its onInit refresh lists the models dir, so the
    // files must already be there for the sheet's downloaded-models
    // list to show them.
    final modelsDir = Directory('${dir.path}/models');
    await modelsDir.create(recursive: true);
    await File('${modelsDir.path}/gemma-4-E2B-it.litertlm').create();
    await File('${modelsDir.path}/qwen3-1.7b-instruct-q4_k_m.gguf').create();
    Get.put<ModelController>(ModelController());
    // ModelController.onInit fires refreshDownloaded() unawaited, and
    // its getModelsDir() re-creates the models/ dir. Await a refresh
    // here so no stray refresh is still alive at tearDown to
    // re-create models/ mid-delete — that race fails tearDown with
    // "Directory not empty" (ENOTEMPTY) about one run in three.
    await Get.find<ModelController>().refreshDownloaded();
    Get.put<HomeController>(HomeController());
    final chat = ChatController();
    Get.put<ChatController>(chat);

    // Tallest sheet state: a loaded model (Context section) plus two
    // downloaded models (list section) plus Phone tools.
    inf.isModelLoaded.value = true;
    inf.loadedModelName.value = 'gemma-4-E2B-it.litertlm';
    inf.loadedModelRuntime.value = 'litert';
    inf.isGpuAccelerated.value = true;
    inf.contextTokensTotal.value = 4096;
    inf.contextTokensUsed.value = 1000;

    // A message + session id so the app-bar title is tappable and
    // opens the sheet.
    chat.currentSessionId.value = 'test-session';
    chat.messages.add(ChatMessage(
      id: 'm1',
      chatId: 'test-session',
      role: 'user',
      content: 'hi',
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
    // Short phone-like viewport: the real phone is 480 logical wide
    // (1440 physical / 3.0), and 400 logical tall here — short enough
    // that the ~500px-tall sheet content exceeds it, so a
    // non-scrollable sheet overflows.
    tester.view.physicalSize = const Size(1440, 1200);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(home: ChatView()),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openSheet(WidgetTester tester) async {
    await tester.tap(find.text('Chat'));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'model sheet opens without overflow on a short screen and the '
      'Cloud chip is reachable by scrolling', (tester) async {
    await pumpChat(tester);
    await openSheet(tester);

    // No RenderFlex overflow while the sheet is open.
    expect(tester.takeException(), isNull);

    // The brain-mode chips sit at the bottom of the sheet; they must
    // be reachable by scrolling, not cut off below the screen edge.
    // ensureVisible scrolls the nearest scrollable ancestor of the
    // chip — the sheet's own scroll view, not the downloaded-models
    // list nested inside it.
    await tester.ensureVisible(find.text('Cloud'));
    await tester.pumpAndSettle();
    expect(find.text('Cloud'), findsOneWidget);
    // 'Phone tools' appears twice: the section header and the row label.
    expect(find.text('Phone tools'), findsNWidgets(2));
  });
}
