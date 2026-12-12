import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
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
import 'package:privatelm/core/ui.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/cloud_service.dart';
import 'package:privatelm/services/download_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/local_image_service.dart';
import 'package:privatelm/views/model_view.dart';

/// The Models page: the CLI tools row sits at the top, directly
/// after the scope tabs (My models / Browse / Cloud) and above the
/// loaded-model card and the "On this phone" list. Same harness as
/// model_picker_test (real ModelView, temp Hive, mocked
/// path_provider, pre-seeded google_fonts cache).
void main() {
  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('model_view_order_test');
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
        case 'agentGuestShell':
          // Probes run from the CLI tools page after navigation;
          // nothing is installed in this test.
          return 'exit=1\n';
        default:
          return null;
      }
    });
    // google_fonts fetches Inter at runtime and rethrows a failed
    // fetch as an uncaught async error. Pre-seed its on-disk cache
    // with a bundled font's bytes, so no fetch is attempted (same
    // approach as model_picker_test).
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
    // Model names render in the mono style (FiraCode regular), so
    // pre-seed that weight too (hash from the google_fonts
    // descriptor for FiraCode w400 normal).
    await File('${dir.path}/FiraCode_regular_'
            '4540c487fc61613210e8c63f1d1bea87c5ee4faa34f41e67d174b9eb40af64f4.ttf')
        .writeAsBytes(iconBytes);

    final hive = await HiveService().init();
    Get.put<HiveService>(hive);
    Get.put<SettingsController>(SettingsController());
    Get.put<CloudModelController>(CloudModelController());
    Get.put<CloudService>(CloudService());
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
    // onInit, but its dart:io work stalls under testWidgets' fake
    // async — await it here in setUp (real async) so the library
    // renders with the two downloaded models.
    await Get.find<ModelController>().refreshDownloaded();
    Get.put<HomeController>(HomeController());
    Get.put<AgentService>(AgentService());
    Get.put<ChatController>(ChatController());

    // A loaded model, so the active-model banner renders too: the
    // CLI tools row must sit above it as well as above the library.
    inf.isModelLoaded.value = true;
    inf.loadedModelName.value = 'gemma-4-E2B-it.litertlm';
    inf.loadedModelRuntime.value = 'litert';
    inf.isGpuAccelerated.value = true;
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
    Get.reset();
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
        // Expected for a box that was never opened; the temp dir
        // below removes its files regardless.
      }
    }
    await dir.delete(recursive: true);
  });

  Future<void> pumpModelView(WidgetTester tester) async {
    // Tall viewport so the tabs, the CLI tools row, the banner and
    // the library all lay out at once (a short viewport would leave
    // the library unbuilt below the fold).
    tester.view.physicalSize = const Size(1440, 4800);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const GetMaterialApp(home: ModelView()));
    await tester.pumpAndSettle();
  }

  testWidgets('CLI tools row sits right after the tabs, above the '
      'loaded model and the library', (tester) async {
    await pumpModelView(tester);
    expect(tester.takeException(), isNull);

    // The caps section header and the row itself.
    expect(find.text('CLI TOOLS'), findsOneWidget);
    expect(find.text('CLI tools'), findsOneWidget);
    // The row's trailing summary (no keys saved in this test).
    expect(find.text('0 of 3 keys set'), findsOneWidget);
    // The library renders with the two downloaded models.
    expect(find.textContaining('On this phone'), findsOneWidget);

    final tabsTop = tester.getTopLeft(find.text('My models')).dy;
    final cliTop = tester.getTopLeft(find.text('0 of 3 keys set')).dy;
    final libraryTop =
        tester.getTopLeft(find.textContaining('On this phone')).dy;
    expect(tabsTop, lessThan(cliTop));
    expect(cliTop, lessThan(libraryTop));
  });

  testWidgets('tapping the CLI tools row still opens the CLI tools '
      'page', (tester) async {
    await pumpModelView(tester);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('CLI tools').last);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('opencode — opencode API key (الأصلي)'),
        findsOneWidget);
    expect(find.text('opencode — Groq API key (optional)'),
        findsOneWidget);
  });

  testWidgets('tapping Unload asks first; cancelling keeps the model '
      'loaded', (tester) async {
    await pumpModelView(tester);
    expect(tester.takeException(), isNull);
    final inf = Get.find<InferenceService>();
    expect(inf.isModelLoaded.value, isTrue);

    await tester.tap(find.widgetWithText(PillButton, 'Unload'));
    await tester.pumpAndSettle();

    // The confirm sheet names the model and says what stops — and
    // nothing has unloaded yet: the sheet only asks.
    expect(find.text('Unload gemma-4-E2B-it?'), findsOneWidget);
    expect(
        find.text(
            'Chat and image generation stop until you load a model again.'),
        findsOneWidget);
    expect(inf.isModelLoaded.value, isTrue);

    await tester.tap(find.widgetWithText(TonalButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(inf.isModelLoaded.value, isTrue);
    expect(find.widgetWithText(PillButton, 'Unload'), findsOneWidget);
    expect(find.text('Unload gemma-4-E2B-it?'), findsNothing);
  });

  testWidgets('confirming Unload invokes the unload with the banner '
      'source', (tester) async {
    await pumpModelView(tester);
    expect(tester.takeException(), isNull);
    final inf = Get.find<InferenceService>();
    expect(inf.isModelLoaded.value, isTrue);

    // The whole flow runs inside one zone so the unload's print —
    // emitted from the confirm sheet's async continuation — is
    // captured with it.
    final printed = <String>[];
    await runZoned(() async {
      await tester.tap(find.widgetWithText(PillButton, 'Unload'));
      await tester.pumpAndSettle();
      expect(find.text('Unload gemma-4-E2B-it?'), findsOneWidget);

      await tester.tap(find.widgetWithText(TonalButton, 'Unload'));
      await tester.pumpAndSettle();
    }, zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) => printed.add(line),
    ));

    expect(tester.takeException(), isNull);
    // The sheet is gone and the unload was invoked with the banner as
    // its source. The unload itself finishes asynchronously — its Hive
    // writes stall under fake-async pumps (same class as the known
    // Hive-write stall in widget tests) — so completion (flag drop +
    // marker clear) is covered by the plain tests in
    // inference_gpu_fallback_test.dart instead of here.
    expect(find.text('Unload gemma-4-E2B-it?'), findsNothing);
    expect(printed,
        contains('[ModelController] unloadModel (source: banner)'));
    expect(printed,
        contains('[InferenceService] unloadModel (source: banner)'));
  });
}
