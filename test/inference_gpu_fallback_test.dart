import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/services/app_log_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_android.dart' as platform;
import 'package:privatelm/services/inference_service.dart';

/// A scripted engine: it never touches native plugins, and it mirrors
/// the real engine's GPU/CPU decision — a GGUF load uses the GPU only
/// when [allowGgufGpu] is true, a LiteRT load only when
/// [forceLiteRtCpu] is false — so the tests observe what the service
/// actually asked for, not what a stub claims.
class _FakeEngine extends platform.InferenceEngine {
  /// allowGgufGpu / forceLiteRtCpu seen by each loadModel call.
  final loadAllowGgufGpu = <bool>[];
  final loadForceLiteRtCpu = <bool>[];

  /// Throw from the next loadModel call only, then behave normally.
  Object? throwOnLoadOnce;

  /// Throw from the next generate call only, then behave normally.
  Object? throwOnGenerateOnce;

  var generateCalls = 0;

  @override
  Future<platform.LoadResult> loadModel({
    required String modelPath,
    String? modelRuntime,
    required int contextSize,
    required String deviceTier,
    bool isTensorSoC = false,
    String liteRtPerformanceMode = 'auto_fast',
    bool forceLiteRtCpu = false,
    bool clearLiteRtCache = false,
    bool enableLiteRtVision = false,
    bool allowGgufGpu = true,
    String? mmprojPath,
    void Function(double)? onProgress,
  }) async {
    loadAllowGgufGpu.add(allowGgufGpu);
    loadForceLiteRtCpu.add(forceLiteRtCpu);
    if (throwOnLoadOnce != null) {
      final error = throwOnLoadOnce!;
      throwOnLoadOnce = null;
      throw error;
    }
    final isLiteRt = modelPath.toLowerCase().endsWith('.litertlm');
    final useGpu = isLiteRt ? !forceLiteRtCpu : allowGgufGpu;
    return platform.LoadResult(
      success: true,
      message: useGpu
          ? 'Model loaded (GPU (99 layers, Fake GPU)).'
          : 'Model loaded (CPU (4 threads)).',
      gpuName: useGpu ? 'Fake GPU' : '',
      gpuLayers: useGpu ? 99 : 0,
      runtime: isLiteRt ? 'litert' : 'llama',
      backend: useGpu ? 'gpu' : 'cpu',
    );
  }

  @override
  Future<String> generate({
    required String prompt,
    List<Map<String, String>>? conversationHistory,
    required String systemPrompt,
    required String modelName,
    required int maxTokens,
    required double temperature,
    String? imagePath,
    String? audioPath,
    String source = 'chat',
    void Function(String token)? onToken,
  }) async {
    generateCalls++;
    if (throwOnGenerateOnce != null) {
      final error = throwOnGenerateOnce!;
      throwOnGenerateOnce = null;
      throw error;
    }
    return 'fake reply';
  }
}

/// The real [InferenceService] with the two host-only seams overridden:
/// local inference is "supported" on the test host, and the scripted
/// engine stands in for the native one. Everything else — the marker
/// read/clear, the CPU forcing, the note, the retry — is the real code.
class _TestInferenceService extends InferenceService {
  final _FakeEngine fake;
  _TestInferenceService(this.fake);

  @override
  bool get supportsLocalInference => true;

  @override
  platform.InferenceEngine createEngine() => fake;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late HiveService hive;
  late _FakeEngine fake;
  late _TestInferenceService inference;

  // Deliberately generic filenames: the mechanism must not depend on
  // any model name — the trigger is backend==GPU plus process death,
  // for any model on either runtime.
  const ggufModel = 'alpha-model.gguf';
  const otherGgufModel = 'beta-model.gguf';
  const liteRtModel = 'alpha-model.litertlm';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('inference_gpu_fallback');
    Hive.init(dir.path);
    hive = await HiveService().init();
    Get.put<HiveService>(hive);
    final log = AppLogService(logDirectory: dir);
    await log.init();
    Get.put<AppLogService>(log);
    fake = _FakeEngine();
    inference = _TestInferenceService(fake);
    Get.put<InferenceService>(inference);
  });

  tearDown(() async {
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

  Future<void> setGgufPending(String model) async {
    await hive.setSetting(AppConstants.keyGgufGpuPending, true);
    await hive.setSetting(AppConstants.keyGgufGpuPendingModel, model);
  }

  Future<void> setLiteRtPending(String model) async {
    await hive.setSetting(AppConstants.keyLiteRtGpuLoadPending, true);
    await hive.setSetting(AppConstants.keyLiteRtGpuPendingModel, model);
  }

  bool? ggufPending() =>
      hive.getSetting<bool>(AppConstants.keyGgufGpuPending);
  String? ggufPendingModel() =>
      hive.getSetting<String>(AppConstants.keyGgufGpuPendingModel);
  bool? liteRtPending() =>
      hive.getSetting<bool>(AppConstants.keyLiteRtGpuLoadPending);

  group('GPU crash recovery (restart detection)', () {
    test('pending marker for the same GGUF model forces a CPU load + note',
        () async {
      await setGgufPending(ggufModel);

      final message = await inference.loadModel(
        '/models/$ggufModel',
        modelName: ggufModel,
      );

      // The load itself was forced onto the CPU…
      expect(fake.loadAllowGgufGpu, [false]);
      expect(inference.loadedBackend.value, 'cpu');
      expect(inference.isModelLoaded.value, isTrue);
      // …and the user is told why, honestly.
      expect(message, contains('previous GPU session'));
      expect(message, contains('CPU'));
      // The marker was consumed: the next load tries the GPU again.
      expect(ggufPending(), isFalse);
      expect(ggufPendingModel(), isEmpty);
    });

    test('pending marker for a different model is stale: normal GPU load',
        () async {
      await setGgufPending(ggufModel);

      final message = await inference.loadModel(
        '/models/$otherGgufModel',
        modelName: otherGgufModel,
      );

      expect(fake.loadAllowGgufGpu, [true]);
      expect(inference.loadedBackend.value, 'gpu');
      expect(message, isNot(contains('previous GPU session')));
      // The new GPU session is now the pending one.
      expect(ggufPending(), isTrue);
      expect(ggufPendingModel(), otherGgufModel);
    });

    test('cpu_safe setting: pending marker changes nothing, no note',
        () async {
      await hive.setSetting(
          AppConstants.keyLiteRtPerformanceMode, 'cpu_safe');
      await setGgufPending(ggufModel);

      final message = await inference.loadModel(
        '/models/$ggufModel',
        modelName: ggufModel,
      );

      expect(fake.loadAllowGgufGpu, [false]);
      expect(inference.loadedBackend.value, 'cpu');
      // CPU safe was already the choice: no recovery note, no surprise.
      expect(message, isNot(contains('previous GPU session')));
      expect(ggufPending(), isFalse);
    });

    test('pending marker for the same LiteRT model forces LiteRT CPU',
        () async {
      await setLiteRtPending(liteRtModel);

      final message = await inference.loadModel(
        '/models/$liteRtModel',
        modelName: liteRtModel,
      );

      expect(fake.loadForceLiteRtCpu, [true]);
      expect(inference.loadedBackend.value, 'cpu');
      expect(inference.loadedModelRuntime.value, 'litert');
      expect(message, contains('previous GPU session'));
      expect(liteRtPending(), isFalse);
    });
  });

  group('GPU-pending marker lifecycle', () {
    test('marker is set by a GPU load and cleared after a generation',
        () async {
      final message = await inference.loadModel(
        '/models/$ggufModel',
        modelName: ggufModel,
      );
      expect(message, isNot(contains('ERROR')));
      expect(inference.loadedBackend.value, 'gpu');
      // A live GPU session is pending until its first reply succeeds.
      expect(ggufPending(), isTrue);
      expect(ggufPendingModel(), ggufModel);

      final reply = await inference.generate(prompt: 'hello');
      expect(reply, 'fake reply');
      expect(fake.generateCalls, 1);
      // The process lived through the generation: not a crash.
      expect(ggufPending(), isFalse);
      expect(ggufPendingModel(), isEmpty);
    });

    test('marker is cleared when generation throws in Dart', () async {
      await inference.loadModel('/models/$ggufModel', modelName: ggufModel);
      expect(ggufPending(), isTrue);
      fake.throwOnGenerateOnce = StateError('native call failed');

      final reply = await inference.generate(prompt: 'hello');

      expect(reply, contains('ERROR'));
      expect(ggufPending(), isFalse);
    });

    test('clean unload clears the marker', () async {
      await inference.loadModel('/models/$ggufModel', modelName: ggufModel);
      expect(ggufPending(), isTrue);

      await inference.unloadModel();

      expect(ggufPending(), isFalse);
      expect(ggufPendingModel(), isEmpty);
      expect(inference.isModelLoaded.value, isFalse);
    });
  });

  group('GGUF Dart load failure retries once on CPU', () {
    test('GPU load throw -> CPU retry succeeds', () async {
      fake.throwOnLoadOnce = StateError('GPU load failed');

      final message = await inference.loadModel(
        '/models/$ggufModel',
        modelName: ggufModel,
      );

      expect(fake.loadAllowGgufGpu, [true, false]);
      expect(inference.isModelLoaded.value, isTrue);
      expect(inference.loadedBackend.value, 'cpu');
      expect(message, contains('CPU'));
      // The retry landed on the CPU: no live GPU session to protect.
      expect(ggufPending(), isFalse);
    });
  });

  group('unload attribution logging (test #12)', () {
    test('unloadModel logs the caller source', () async {
      await inference.loadModel('/models/$ggufModel', modelName: ggufModel);
      expect(inference.isModelLoaded.value, isTrue);

      final printed = <String>[];
      await runZoned(() async {
        await inference.unloadModel(source: 'banner');
      }, zoneSpecification: ZoneSpecification(
        print: (self, parent, zone, line) => printed.add(line),
      ));

      expect(printed,
          contains('[InferenceService] unloadModel (source: banner)'));
      expect(inference.isModelLoaded.value, isFalse);
    });

    test('unloadModel without a source logs unknown', () async {
      await inference.loadModel('/models/$ggufModel', modelName: ggufModel);

      final printed = <String>[];
      await runZoned(() async {
        await inference.unloadModel();
      }, zoneSpecification: ZoneSpecification(
        print: (self, parent, zone, line) => printed.add(line),
      ));

      expect(printed,
          contains('[InferenceService] unloadModel (source: unknown)'));
    });
  });
}
