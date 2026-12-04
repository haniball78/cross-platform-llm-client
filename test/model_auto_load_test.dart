import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/model_controller.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/services/download_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/local_image_service.dart';

/// The launch race, scripted: [ModelController.onInit] fires
/// [ModelController.refreshDownloaded] unawaited, so at the moment
/// [ChatController] asks for the auto-load the downloaded list is still
/// empty — and the old [ModelController.autoLoadLastModel] decided on
/// that empty list and silently never loaded. The fix awaits the refresh
/// before deciding, so the load must start once the list populates.
///
/// The refresh is scripted through a subclass instead of real disk
/// timing: its gate stays shut until the test opens it, so the test
/// fails on the old code (auto-load returns false with an empty list)
/// and passes on the fixed code (it waits, then loads).
class _RaceModelController extends ModelController {
  final Completer<void> refreshGate = Completer<void>();

  /// Files the scripted refresh "finds" on disk once the gate opens.
  var populatedFiles = <String>['gemma-4-E2B-it.litertlm'];

  var refreshCalls = 0;
  final switched = <String>[];

  /// Fail the scripted refresh / load on demand, to prove the auto-load
  /// degrades to a silent no-op instead of an uncaught error.
  var throwOnRefresh = false;
  var throwOnSwitch = false;

  @override
  Future<void> refreshDownloaded() async {
    // Capture the number at call time: by the time the gate opens the
    // auto-load's call has already incremented it.
    final callNumber = ++refreshCalls;
    await refreshGate.future;
    // Only the auto-load's own call may fail here: onInit's first call
    // is unawaited, so a throw there would be an uncaught error in the
    // test zone instead of the fall-through the test is proving.
    if (throwOnRefresh && callNumber > 1) throw StateError('scan failed');
    downloadedFiles.value = List.of(populatedFiles);
  }

  @override
  Future<void> switchModel(String filename) async {
    if (throwOnSwitch) throw StateError('load failed');
    switched.add(filename);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const lastModel = 'gemma-4-E2B-it.litertlm';

  late Directory dir;
  late HiveService hive;
  late InferenceService inference;
  late _RaceModelController models;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('model_auto_load_test');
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
    Get.put<HiveService>(hive);
    Get.put<SettingsController>(SettingsController());
    inference = InferenceService();
    Get.put<InferenceService>(inference);
    Get.put<LocalImageService>(LocalImageService());
    Get.put<DownloadService>(DownloadService());
    await hive.setSetting(AppConstants.keyLocalModelName, lastModel);

    models = _RaceModelController();
    Get.put<ModelController>(models);
    // The launch precondition: the list is still empty — the onInit
    // refresh is stuck behind the shut gate, exactly like the disk
    // scan still running at launch.
    expect(models.downloadedFiles, isEmpty);
  });

  tearDown(() async {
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
      } catch (_) {}
    }
    await dir.delete(recursive: true);
  });

  group('ModelController.autoLoadLastModel launch race', () {
    test('loads the last model once the list populates asynchronously',
        () async {
      // The auto-load starts while the list is still empty…
      var completed = false;
      final pending =
          models.autoLoadLastModel(localMayBeUsed: true).then((value) {
        completed = true;
        return value;
      });
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      // …and must NOT decide yet: no load started, no answer given.
      expect(completed, isFalse);
      expect(models.switched, isEmpty);
      expect(models.downloadedFiles, isEmpty);

      // The disk scan finishes: the last model is on disk.
      models.refreshGate.complete();
      expect(await pending, isTrue);
      expect(models.switched, [lastModel]);
      expect(models.downloadedFiles, [lastModel]);
    });

    test('no-op when the populated list has no last model', () async {
      models.populatedFiles = ['qwen3-1.7b-instruct-q4_k_m.gguf'];
      final pending = models.autoLoadLastModel(localMayBeUsed: true);
      models.refreshGate.complete();
      expect(await pending, isFalse);
      expect(models.switched, isEmpty);
    });

    test('no-op when a model is already loaded', () async {
      inference.isModelLoaded.value = true;
      inference.loadedModelName.value = lastModel;
      final pending = models.autoLoadLastModel(localMayBeUsed: true);
      models.refreshGate.complete();
      expect(await pending, isFalse);
      expect(models.switched, isEmpty);
    });

    test('no-op when local may not be used', () async {
      final pending = models.autoLoadLastModel(localMayBeUsed: false);
      models.refreshGate.complete();
      expect(await pending, isFalse);
      expect(models.switched, isEmpty);
    });

    test('no-op when already loading', () async {
      inference.isLoadingModel.value = true;
      final pending = models.autoLoadLastModel(localMayBeUsed: true);
      models.refreshGate.complete();
      expect(await pending, isFalse);
      expect(models.switched, isEmpty);
    });

    test('returns false, not an error, when the scan itself fails',
        () async {
      // onInit's first scan finds nothing, so the list is still empty
      // when the auto-load's own scan fails: fall through to the gates
      // on the empty list, not an uncaught error.
      models.populatedFiles = [];
      models.throwOnRefresh = true;
      final pending = models.autoLoadLastModel(localMayBeUsed: true);
      models.refreshGate.complete();
      expect(await pending, isFalse);
      expect(models.switched, isEmpty);
    });

    test('returns false, not an error, when the load throws after '
        'the gates pass', () async {
      models.throwOnSwitch = true;
      final pending = models.autoLoadLastModel(localMayBeUsed: true);
      models.refreshGate.complete();
      expect(await pending, isFalse);
    });
  });

  group('ModelController.refreshDownloaded dedup', () {
    test('concurrent callers share one scan, no duplicate entries',
        () async {
      // Real controller + real files on disk: the onInit scan is still
      // running when a second caller asks for a refresh.
      final modelsDir = Directory('${dir.path}/models');
      await modelsDir.create(recursive: true);
      await File('${modelsDir.path}/$lastModel').create();
      // Drop the scripted controller from setUp (its refresh is still
      // gated shut) and register a real one: its onInit scan is still
      // running when a second caller asks for a refresh.
      Get.delete<ModelController>();
      final real = ModelController();
      Get.put<ModelController>(real);
      final second = real.refreshDownloaded();
      await Future.wait([second, real.refreshDownloaded()]);
      expect(real.downloadedFiles, [lastModel]);
      expect(
        real.availableModels.where((m) => m.filename == lastModel).length,
        1,
      );
    });
  });
}
