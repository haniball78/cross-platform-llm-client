import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/chat_controller.dart';
import 'package:privatelm/controllers/cloud_model_controller.dart';
import 'package:privatelm/controllers/home_controller.dart';
import 'package:privatelm/controllers/model_controller.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/models/chat_message.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/cloud_service.dart';
import 'package:privatelm/services/download_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/local_image_service.dart';
import 'package:privatelm/views/chat_view.dart';

/// The unified model picker: Local / Cloud / All sections in the
/// chat-top sheet, one tap switching the model and the brain
/// together. Same harness as model_sheet_scroll_test (real ChatView,
/// temp Hive, mocked path_provider, pre-seeded google_fonts cache),
/// plus the agent channel mock (AgentService.onInit refreshes the
/// guest setup through it) and GetMaterialApp (a cloud pick shows a
/// Get.snackbar confirmation).
void main() {
  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  late Directory dir;
  late HiveService hive;
  late SettingsController settings;
  late AgentService agent;
  late CloudService cloudService;
  late HomeController home;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('model_picker_test');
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, (call) async {
      switch (call.method) {
        case 'agentGuestSetupStatus':
          return {'state': 'ready', 'packagesInstalled': true};
        case 'agentAccessibilityEnabled':
          return false;
        case 'agentWirelessStatus':
          return {
            'wirelessDebugging': false,
            'adbTcpPort': 0,
            'paired': false,
            'guid': '',
          };
        default:
          return null;
      }
    });
    // google_fonts fetches Inter at runtime and rethrows a failed
    // fetch as an uncaught async error. Pre-seed its on-disk cache
    // with a bundled font's bytes, so no fetch is attempted (same
    // approach as model_sheet_scroll_test).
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
          'b7e339223d56e8c4210c86f1ba87b3d43d6c47e03956ea56f9b9318e4171bc9f9be9dd4bf44b',
    };
    for (final entry in fontHashes.entries) {
      await File('${dir.path}/Inter_${entry.key}_${entry.value}.ttf')
          .writeAsBytes(iconBytes);
    }

    hive = await HiveService().init();
    Get.put<HiveService>(hive);
    settings = SettingsController();
    Get.put<SettingsController>(settings);
    Get.put<CloudModelController>(CloudModelController());
    cloudService = CloudService();
    Get.put<CloudService>(cloudService);
    final inf = InferenceService();
    Get.put<InferenceService>(inf);
    Get.put<LocalImageService>(LocalImageService());
    Get.put<DownloadService>(DownloadService());
    // Create the downloaded model files BEFORE ModelController is
    // registered: its onInit refresh lists the models dir.
    final modelsDir = Directory('${dir.path}/models');
    await modelsDir.create(recursive: true);
    await File('${modelsDir.path}/gemma-4-E2B-it.litertlm').create();
    await File('${modelsDir.path}/qwen3-1.7b-instruct-q4_k_m.gguf').create();
    Get.put<ModelController>(ModelController());
    // refreshDownloaded() is fired unawaited from ModelController's
    // onInit, but its dart:io work (directory listing, file sizes)
    // stalls under testWidgets' fake async and never completes, so
    // the downloaded list — and with it the 'Local models' section,
    // which only renders when the list is non-empty — stays empty.
    // setUp runs with real async, so awaiting the refresh here
    // populates the list before the sheet is pumped.
    await Get.find<ModelController>().refreshDownloaded();
    home = HomeController();
    Get.put<HomeController>(home);
    agent = AgentService();
    Get.put<AgentService>(agent);
    final chat = ChatController();
    Get.put<ChatController>(chat);

    // Tallest sheet state: a loaded model (Context section) plus two
    // downloaded models plus Phone tools.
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
    Get.reset();
    // A plain Hive.deleteFromDisk() hangs here when the test body
    // performed Hive writes (test 2's pick): the settings box's last
    // disk write stays queued behind fake-async IO that never
    // completes, so the box close waits forever. Delete per box with
    // a timeout instead — the temp dir is removed right after anyway,
    // so a timed-out box leaves nothing behind.
    for (final name in [
      AppConstants.settingsBox,
      AppConstants.chatSessionsBox,
      AppConstants.chatMessagesBox,
      AppConstants.tasksBox,
    ]) {
      try {
        await Hive.box(name)
            .deleteFromDisk()
            .timeout(const Duration(seconds: 5));
      } catch (_) {
        // Expected for the settings box after a body that wrote to
        // it; the temp dir below removes its files regardless.
      }
    }
    await dir.delete(recursive: true);
  });

  Future<void> pumpChat(WidgetTester tester) async {
    // Short phone-like viewport: the real phone is 480 logical wide
    // (1440 physical / 3.0), and 400 logical tall here — short enough
    // that the sheet content exceeds it, so the sections must be
    // reachable by scrolling.
    tester.view.physicalSize = const Size(1440, 1200);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const GetMaterialApp(home: ChatView()),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openSheet(WidgetTester tester) async {
    await tester.tap(find.text('Chat'));
    await tester.pumpAndSettle();
  }

  /// Save a provider key (Hive + the Settings Rx, which the sheet
  /// reads for key state) the way the app holds it after entry.
  Future<void> saveKey(String hiveKey, String rxName) async {
    await hive.setSetting(hiveKey, 'test-key-$rxName');
    switch (rxName) {
      case 'groq':
        settings.groqKey.value = 'test-key-groq';
      case 'cerebras':
        settings.cerebrasKey.value = 'test-key-cerebras';
      case 'mistral':
        settings.mistralKey.value = 'test-key-mistral';
    }
  }

  testWidgets('sheet shows Local, Cloud and All sections and scrolls '
      'to the Cloud section', (tester) async {
    await pumpChat(tester);
    await openSheet(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('Local models'), findsOneWidget);
    expect(find.text('Cloud models'), findsOneWidget);
    expect(find.text('All'), findsOneWidget);
    expect(find.text('Groq'), findsOneWidget);
    expect(find.text('Cerebras'), findsOneWidget);
    expect(find.text('Mistral'), findsOneWidget);
    // The brain-mode chip is still the only 'Cloud' text: the
    // section header is 'Cloud models', not 'Cloud'.
    expect(find.text('Cloud'), findsOneWidget);

    await tester.ensureVisible(find.text('Cloud models'));
    await tester.pumpAndSettle();
    expect(find.text('Cloud models'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a cloud model with a saved key switches '
      'provider, model and brain to Cloud', (tester) async {
    // Hive writes are real disk IO: they stall under testWidgets'
    // fake async, so the key must be saved through runAsync (real
    // async) before the sheet is opened.
    await tester.runAsync(() => saveKey(AppConstants.keyGroqKey, 'groq'));
    await pumpChat(tester);
    await openSheet(tester);

    // 'openai/gpt-oss-20b' is in the Cloud section and again in All;
    // the first match is the Cloud-section row. 20b (not the 120b
    // default) proves the model actually changed.
    await tester.ensureVisible(find.text('openai/gpt-oss-20b').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('openai/gpt-oss-20b').first);
    await tester.pump();
    // The tap's pickChatModel awaits several sequential Hive writes.
    // Under fake async a write's disk IO only completes inside a
    // runAsync window, and the awaiting chain only advances on the
    // next pump — so alternate the two (bounded) until the pick has
    // actually LANDED in Hive, not just flipped the in-memory Rx:
    // exiting on the Rx alone leaves the last write in flight, and a
    // pending write hangs Hive.deleteFromDisk() in tearDown.
    for (var i = 0;
        i < 15 &&
            hive.getSetting<String>(AppConstants.keyAgentBrainMode) !=
                'cloud';
        i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
    }
    // The pick ends with a Get.snackbar toast whose 3 s dismiss timer
    // is a FakeTimer: pumpAndSettle with a zero duration never fires
    // it, and the framework fails the test for a pending timer at
    // teardown. Advance past it so the toast closes.
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    expect(find.text('Cloud models'), findsNothing);
    expect(settings.cloudProvider.value, 'groq');
    expect(settings.groqModel.value, 'openai/gpt-oss-20b');
    expect(settings.inferenceMode.value, 'cloud');
    expect(agent.brainMode.value, 'cloud');
    expect(cloudService.agentPickedProvider, 'groq');
    expect(cloudService.agentCloudProvider, 'groq');
  });

  testWidgets('tapping a keyless cloud model opens the Models tab '
      'and switches nothing', (tester) async {
    await pumpChat(tester);
    await openSheet(tester);

    await tester.ensureVisible(find.text('openai/gpt-oss-120b').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('openai/gpt-oss-120b').first);
    await tester.pumpAndSettle();

    expect(home.currentTab.value, 1);
    expect(settings.cloudProvider.value, 'openrouter');
    expect(settings.inferenceMode.value, 'local');
    expect(agent.brainMode.value, 'both');
    expect(cloudService.agentPickedProvider, isNull);
  });

  testWidgets('Local lists downloaded models and All lists local '
      'and cloud rows', (tester) async {
    await pumpChat(tester);
    await openSheet(tester);

    // Each local model appears in Local and again in All — and the
    // LOADED model (gemma) additionally in the app-bar subtitle and
    // the sheet header, so it appears four times in total.
    expect(find.text('gemma-4-E2B-it'), findsNWidgets(4));
    expect(find.text('qwen3-1.7b-instruct-q4_k_m'), findsNWidgets(2));
    // Each cloud model appears in Cloud and again in All.
    expect(find.text('openai/gpt-oss-120b'), findsNWidgets(2));
    expect(find.text('gpt-oss-120b'), findsNWidgets(2));
    expect(find.text('mistral-small-latest'), findsNWidgets(2));
    // All-section tags: locals carry 'On device', cloud rows carry
    // their provider. The Cloud section rows say just 'Cloud'.
    expect(find.textContaining('On device'), findsNWidgets(2));
    expect(find.text('Cloud · Groq'), findsNWidgets(3));
    expect(find.text('Cloud · Cerebras'), findsNWidgets(2));
    expect(find.text('Cloud · Mistral'), findsNWidgets(4));
    // Keyless providers say so in their group header and on every
    // row (3 headers + 3 + 2 + 4 row subtitles).
    expect(find.text('Needs key'), findsNWidgets(12));
  });

  testWidgets(
      'a loaded local model is tappable while the brain is on cloud '
      'and switches brain+mode to local without reloading', (tester) async {
    // Gemma is loaded (setUp) but the user is on the cloud brain —
    // the real bug: the loaded row was disabled, so there was no way
    // back to the local model from the picker.
    await tester.runAsync(() async {
      await agent.setBrainMode('cloud');
      await settings.setInferenceMode('cloud');
    });
    expect(agent.brainMode.value, 'cloud');
    expect(settings.inferenceMode.value, 'cloud');

    await pumpChat(tester);
    await openSheet(tester);

    // Gemma appears in the app bar / sheet header and in the Local
    // models + All rows. The Local models section row is the one we
    // need: it is the first tappable row appearance (index 2 when the
    // header repeats the name = 4 total, index 0 when it doesn't = 2).
    final gemma = find.text('gemma-4-E2B-it');
    final gemmaCount = tester.widgetList(gemma).length;
    expect(gemmaCount, greaterThanOrEqualTo(2));
    final localRowIndex = gemmaCount >= 4 ? 2 : 0;
    await tester.ensureVisible(gemma.at(localRowIndex));
    await tester.pumpAndSettle();
    await tester.tap(gemma.at(localRowIndex));
    await tester.pump();

    // pickChatModel awaits Hive writes; advance real async in steps
    // until the brain-mode write has landed (same pattern as the
    // cloud-pick test above).
    for (var i = 0;
        i < 15 &&
            hive.getSetting<String>(AppConstants.keyAgentBrainMode) !=
                'local';
        i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
    }

    expect(agent.brainMode.value, 'local');
    expect(settings.inferenceMode.value, 'local');
    expect(
      hive.getSetting<String>(AppConstants.keyAgentBrainMode),
      'local',
    );
    // Same model was already loaded — no reload.
    final inf = Get.find<InferenceService>();
    expect(inf.loadedModelName.value, 'gemma-4-E2B-it.litertlm');
    expect(inf.isLoadingModel.value, isFalse);
  });
}
