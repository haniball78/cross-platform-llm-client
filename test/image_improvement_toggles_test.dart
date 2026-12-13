import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/ffi/sd_ffi_bindings.dart';
import 'package:privatelm/services/image_generation_preset.dart';

void main() {
  const v8 = 'CyberRealistic_V8_FP16.safetensors';
  const pony = 'CyberRealisticPony_V12.7-vae_f16-q4_0.gguf';

  group('original image settings reset resolution', () {
    test('all toggles off + no user records = exact original', () {
      const allOff = ImageImprovementToggles(
        negativePrompt: false,
        presetQuality: false,
        faceFix: false,
        largeDimensions: false,
        moreSteps: false,
      );
      for (final model in [v8, pony]) {
        final resolved = resolveImageSettingsForLoad(
          modelName: model,
          userSettings: const {},
          toggles: allOff,
        );
        expect(resolved.width, 384, reason: model);
        expect(resolved.height, 384, reason: model);
        expect(resolved.steps, model == pony ? 12 : 15, reason: model);
        expect(resolved.cfgScale, 7, reason: model);
        expect(resolved.sampleMethod, SampleMethod.eulerA, reason: model);
        expect(resolved.schedule, Schedule.discrete, reason: model);
        expect(resolved.negativePrompt, isEmpty, reason: model);
      }
    });
  });

  group('defaults and migration', () {
    test('light ON, heavy OFF by default', () {
      const toggles = ImageImprovementToggles();
      expect(toggles.negativePrompt, isTrue);
      expect(toggles.presetQuality, isTrue);
      expect(toggles.faceFix, isFalse);
      expect(toggles.largeDimensions, isFalse);
      expect(toggles.moreSteps, isFalse);
      expect(toggles.anyHeavyOn, isFalse);
    });

    test('unmigrated existing user: face fix ON becomes OFF', () {
      final toggles = ImageImprovementToggles.fromStored(
        migrated: false,
        faceFix: true,
        largeDimensions: true,
        moreSteps: true,
        negativePrompt: false,
      );
      expect(toggles, const ImageImprovementToggles());
    });

    test('migration writes defaults once, then nothing', () {
      final writes = ImageImprovementToggles.migrationWrites(migrated: false);
      expect(writes[AppConstants.keyImageFaceFixEnabled], isFalse);
      expect(writes[AppConstants.keyImageImproveNegativePrompt], isTrue);
      expect(writes[AppConstants.keyImageImprovePresetQuality], isTrue);
      expect(writes[AppConstants.keyImageImproveLargeDimensions], isFalse);
      expect(writes[AppConstants.keyImageImproveMoreSteps], isFalse);
      expect(writes[AppConstants.keyImageImprovementsMigrated], isTrue);
      // Strength/margin are never touched by the migration.
      expect(writes.containsKey(AppConstants.keyImageFaceFixStrength),
          isFalse);
      expect(
          writes.containsKey(AppConstants.keyImageFaceFixMargin), isFalse);
      expect(ImageImprovementToggles.migrationWrites(migrated: true),
          isEmpty);
    });

    test('migrated stored choices are respected', () {
      final toggles = ImageImprovementToggles.fromStored(
        migrated: true,
        faceFix: true,
        negativePrompt: false,
      );
      expect(toggles.faceFix, isTrue);
      expect(toggles.negativePrompt, isFalse);
      expect(toggles.largeDimensions, isFalse);
    });

    test('original light mode turns every heavy off, keeps light', () {
      final light = ImageImprovementToggles.allOn.originalLight;
      expect(light.anyHeavyOn, isFalse);
      expect(light.negativePrompt, isTrue);
      expect(light.presetQuality, isTrue);
    });
  });

  group('toggle gating of the default settings', () {
    test('defaults: V8 is light size/steps, negative+quality kept', () {
      final resolved = resolveImageSettingsForLoad(
        modelName: v8,
        userSettings: const {},
      );
      // Original square 384x384 auto size.
      expect(resolved.width, 384);
      expect(resolved.height, 384);
      expect(resolved.steps, AppConstants.lightImageSteps);
      expect(resolved.cfgScale, 7.5); // preset quality (light) ON
      expect(resolved.negativePrompt,
          AppConstants.defaultImageNegativePrompt);
    });

    test('all on: full preset, exactly as before toggles', () {
      final resolved = resolveImageSettingsForLoad(
        modelName: v8,
        userSettings: const {},
        toggles: ImageImprovementToggles.allOn,
      );
      expect(resolved, imageGenerationPresetForModel(v8));
      expect(resolved.width, 512);
      expect(resolved.height, 768);
      expect(resolved.steps, 28);
    });

    test('negative OFF empties the default negative prompt', () {
      final resolved = applyImageImprovementToggles(
        imageGenerationPresetForModel(v8),
        const ImageImprovementToggles(negativePrompt: false),
      );
      expect(resolved.negativePrompt, isEmpty);
    });

    test('preset quality OFF returns plain CFG/sampler/schedule', () {
      final lcm = imageGenerationPresetForModel(
          'realismByStableYogi_sd15V9LCM.safetensors');
      expect(lcm.cfgScale, 1.5);
      final resolved = applyImageImprovementToggles(
        lcm,
        const ImageImprovementToggles(presetQuality: false),
      );
      expect(resolved.cfgScale, AppConstants.defaultImageGenCfg);
      expect(resolved.sampleMethod, SampleMethod.eulerA);
      expect(resolved.schedule, Schedule.discrete);
      // Steps are the heavy toggle's business, not quality's:
      // the distilled 8 is never raised by light mode.
      expect(resolved.steps, 8);
    });

    test('more steps ON alone keeps preset steps at light size', () {
      final resolved = resolveImageSettingsForLoad(
        modelName: v8,
        userSettings: const {},
        toggles: const ImageImprovementToggles(moreSteps: true),
      );
      expect(resolved.steps, 28);
      expect(resolved.height, 384);
    });

    test('large dimensions ON alone keeps portrait at light steps', () {
      final resolved = resolveImageSettingsForLoad(
        modelName: v8,
        userSettings: const {},
        toggles: const ImageImprovementToggles(largeDimensions: true),
      );
      expect(resolved.width, 512);
      expect(resolved.height, 768);
      expect(resolved.steps, AppConstants.lightImageSteps);
    });

    test('SDXL preset is already light: defaults change nothing heavy',
        () {
      final resolved = resolveImageSettingsForLoad(
        modelName: pony,
        userSettings: const {},
      );
      expect(resolved.width, 384);
      expect(resolved.height, 384);
      expect(resolved.steps, 12); // below the light cap, untouched
    });
  });

  group('user edits always win over toggles', () {
    test('manual settings survive heavy OFF defaults', () {
      final user = imageGenerationPresetForModel(v8).copyWith(
        width: 512,
        height: 768,
        steps: 33,
        negativePrompt: 'mine',
      );
      final resolved = resolveImageSettingsForLoad(
        modelName: v8,
        userSettings: {v8: user},
      );
      expect(resolved, user);
    });

    test('generation resolution: saved edits win, mismatch is shaped',
        () {
      const userEdit = ImageGenerationPreset(
        width: 512,
        height: 512,
        steps: 40,
        cfgScale: 9,
        sampleMethod: SampleMethod.eulerA,
        schedule: Schedule.discrete,
        negativePrompt: 'my own negative',
      );
      final same = resolveImageGenerationSettings(
        loadedModelName: v8,
        presetModelName: v8,
        saved: userEdit,
      );
      expect(same, userEdit);

      final stale = resolveImageGenerationSettings(
        loadedModelName: v8,
        presetModelName: pony,
        saved: userEdit,
      );
      expect(stale.height, 384);
      expect(stale.steps, AppConstants.lightImageSteps);
    });
  });

  group('preset-applied detection (adoption guard)', () {
    test('full heavy preset is not a manual edit', () {
      expect(
        isPresetAppliedImageSettings(
          saved: imageGenerationPresetForModel(v8),
          modelName: v8,
          toggles: const ImageImprovementToggles(),
        ),
        isTrue,
      );
    });

    test('toggle-shaped default is not a manual edit', () {
      final shaped = applyImageImprovementToggles(
        imageGenerationPresetForModel(v8),
        const ImageImprovementToggles(),
      );
      expect(
        isPresetAppliedImageSettings(
          saved: shaped,
          modelName: v8,
          toggles: const ImageImprovementToggles(),
        ),
        isTrue,
      );
    });

    test('a real manual edit is detected as one', () {
      final edited =
          imageGenerationPresetForModel(v8).copyWith(steps: 24);
      expect(
        isPresetAppliedImageSettings(
          saved: edited,
          modelName: v8,
          toggles: const ImageImprovementToggles(),
        ),
        isFalse,
      );
    });
  });
}
