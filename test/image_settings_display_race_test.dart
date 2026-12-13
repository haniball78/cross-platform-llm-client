import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/ffi/sd_ffi_bindings.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/image_generation_preset.dart';

/// Regression for the stepper display-lag race (device-proven
/// 2026-12-13): the chat chip rebuilds on the settings observable
/// and resolves effective settings from Hive, but the per-model
/// user record was written after awaits — so the display showed
/// the previous edit until the next tap. Every edit must be
/// visible to an immediate Hive resolution, before its future
/// completes, and must bump the revision once persisted.
void main() {
  const pony = 'CyberRealisticPony_V12.7-vae_f16-q4_0.gguf';
  late Directory dir;
  late HiveService hive;
  late SettingsController settings;

  ImageGenerationPreset effectiveFromHive() {
    return resolveImageGenerationSettings(
      loadedModelName: pony,
      presetModelName:
          hive.getSetting<String>(AppConstants.keyImageGenPresetModel),
      // Deliberately stale saved values: only the per-model user
      // record may win, exactly as in LocalImageService.
      saved: imageGenerationPresetForModel(pony),
      userSettings: decodeImageUserSettings(
        hive.getSetting<String>(AppConstants.keyImageGenUserSettings),
      ),
    );
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('image_race_test');
    Hive.init(dir.path);
    hive = await HiveService().init();
    Get.put<HiveService>(hive);
    settings = SettingsController();
    final user = imageGenerationPresetForModel(pony).copyWith(steps: 24);
    await hive.setSetting(AppConstants.keyImageGenPresetModel, pony);
    await hive.setSetting(
      AppConstants.keyImageGenUserSettings,
      encodeImageUserSettings({pony: user}),
    );
    settings.imageGenPresetModel.value = pony;
    settings.imageSteps.value = 24;
    settings.imageGenWidth.value = user.width;
    settings.imageGenHeight.value = user.height;
    settings.imageGenCfg.value = user.cfgScale;
    settings.imageNegativePrompt.value = user.negativePrompt;
    settings.imageSampleMethod.value = user.sampleMethod;
    settings.imageSchedule.value = user.schedule;
  });

  tearDown(() async {
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
  });

  test('stepper edit resolves immediately, not one edit behind', () async {
    final revisionBefore = settings.imageSettingsRevision.value;
    final edit = settings.applyImageGenerationPreset(
      effectiveFromHive().copyWith(steps: 25),
      modelName: pony,
      userEdit: true,
    );
    // No await yet: this is the moment the chip rebuilds.
    expect(effectiveFromHive().steps, 25);
    await edit;
    expect(effectiveFromHive().steps, 25);
    expect(settings.imageSettingsRevision.value,
        greaterThan(revisionBefore));
  });

  test('every sibling edit resolves immediately', () async {
    var edit = settings.setImageSteps(26);
    expect(effectiveFromHive().steps, 26);
    await edit;

    edit = settings.setImageGenDimensions(320, 384);
    expect(effectiveFromHive().width, 320);
    expect(effectiveFromHive().height, 384);
    await edit;

    edit = settings.setImageGenCfg(8.5);
    expect(effectiveFromHive().cfgScale, 8.5);
    await edit;

    edit = settings.setImageNegativePrompt('mine');
    expect(effectiveFromHive().negativePrompt, 'mine');
    await edit;

    edit = settings.setImageSampleMethod(SampleMethod.eulerA);
    expect(effectiveFromHive().sampleMethod, SampleMethod.eulerA);
    expect(effectiveFromHive().schedule, Schedule.discrete);
    await edit;
  });

  test('toggles are in Hive before the observable rebuild reads',
      () async {
    var edit = settings.setImageImproveMoreSteps(true);
    expect(
      hive.getSetting<bool>(AppConstants.keyImageImproveMoreSteps),
      isTrue,
    );
    await edit;

    edit = settings.setImageFaceFixEnabled(true);
    expect(
      hive.getSetting<bool>(AppConstants.keyImageFaceFixEnabled),
      isTrue,
    );
    await edit;
  });
}
