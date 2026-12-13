import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/ffi/sd_ffi_bindings.dart';
import 'package:privatelm/services/image_generation_preset.dart';
import 'package:privatelm/services/sd_isolate_processor.dart';

void main() {
  group('catalog presets', () {
    test('every SD catalog entry carries a full preset', () {
      final sdEntries = AppConstants.availableModels
          .where((model) => model['template'] == 'sd')
          .toList();
      expect(sdEntries, isNotEmpty);
      for (final entry in sdEntries) {
        for (final key in [
          'gen_width',
          'gen_height',
          'gen_steps',
          'gen_cfg',
          'gen_sampler',
          'gen_schedule',
        ]) {
          expect(entry[key], isNotNull,
              reason: '${entry['name']} is missing $key');
        }
        final preset = imageGenerationPresetForModel(entry['filename']!);
        if (AppConstants.isSdxlImageModel(entry['filename']!)) {
          expect(preset.width, lessThanOrEqualTo(384), reason: entry['name']);
          expect(preset.height, lessThanOrEqualTo(384), reason: entry['name']);
        } else {
          // SD 1.5 people deform below the native 512px short side.
          expect(preset.width, greaterThanOrEqualTo(512),
              reason: entry['name']);
          expect(preset.height, greaterThanOrEqualTo(512),
              reason: entry['name']);
        }
        expect(preset.steps, inInclusiveRange(1, AppConstants.maxImageSteps),
            reason: entry['name']);
        expect(preset.negativePrompt, contains('deformed'),
            reason: entry['name']);
      }
    });

    test('photoreal SD 1.5 presets use portrait, enough steps, sane CFG', () {
      final v8 =
          imageGenerationPresetForModel('CyberRealistic_V8_FP16.safetensors');
      expect(v8.width, 512);
      expect(v8.height, 768);
      expect(v8.steps, 28);
      expect(v8.cfgScale, 7.5);
      expect(v8.sampleMethod, SampleMethod.dpmpp2m);
      expect(v8.schedule, Schedule.karras);

      final epi = imageGenerationPresetForModel(
          'epicrealism_naturalSinRC1VAE.safetensors');
      expect(epi.steps, 20);
      expect(epi.cfgScale, 5);

      final majic =
          imageGenerationPresetForModel('majicmixRealistic_v7.safetensors');
      expect(majic.steps, 20);
      expect(majic.cfgScale, 6);
    });

    test('LCM presets use few steps, low CFG, LCM sampler', () {
      for (final filename in [
        'DreamShaper8_LCM.safetensors',
        'realismByStableYogi_sd15V9LCM.safetensors',
      ]) {
        final preset = imageGenerationPresetForModel(filename);
        expect(preset.steps, lessThanOrEqualTo(10), reason: filename);
        expect(preset.cfgScale, 1.5, reason: filename);
        expect(preset.sampleMethod, SampleMethod.lcm, reason: filename);
        expect(preset.schedule, Schedule.lcm, reason: filename);
        expect(preset.width, 512, reason: filename);
        expect(preset.height, 768, reason: filename);
      }
    });

    test('SDXL presets stay inside the 384px memory guard', () {
      final pony = imageGenerationPresetForModel(
          'CyberRealisticPony_V12.7-vae_f16-q4_0.gguf');
      expect(pony.width, 384);
      expect(pony.height, 384);
      expect(pony.steps, 12);
      expect(pony.cfgScale, 7);

      final lightning =
          imageGenerationPresetForModel('realvisxl-v40-lightning-q8_0.gguf');
      expect(lightning.width, 384);
      expect(lightning.steps, 6);
      expect(lightning.cfgScale, 1.5);
    });
  });

  group('imported/unknown models', () {
    test('unknown SD 1.5 gets the sane portrait default', () {
      final preset =
          imageGenerationPresetForModel('my-imported-model.safetensors');
      expect(preset.width, 512);
      expect(preset.height, 768);
      expect(preset.steps, 25);
      expect(preset.cfgScale, 7);
      expect(preset.negativePrompt, AppConstants.defaultImageNegativePrompt);
    });

    test('unknown LCM/distilled SD 1.5 gets low CFG and few steps', () {
      final preset =
          imageGenerationPresetForModel('SomeModel_LCM_distilled.safetensors');
      expect(preset.steps, 8);
      expect(preset.cfgScale, 1.5);
      expect(preset.sampleMethod, SampleMethod.lcm);
      expect(preset.width, 512);
      expect(preset.height, 768);
    });

    test('unknown SDXL stays at the guard size', () {
      final preset = imageGenerationPresetForModel('imported-sdxl.gguf');
      expect(preset.width, 384);
      expect(preset.height, 384);
      expect(preset.steps, 20);
    });
  });

  group('resolution and guard precedence', () {
    const userEdit = ImageGenerationPreset(
      width: 512,
      height: 512,
      steps: 40,
      cfgScale: 9,
      sampleMethod: SampleMethod.eulerA,
      schedule: Schedule.discrete,
      negativePrompt: 'my own negative',
    );

    test('user edits win while the preset identity matches', () {
      final resolved = resolveImageGenerationSettings(
        loadedModelName: 'CyberRealistic_V8_FP16.safetensors',
        presetModelName: 'CyberRealistic_V8_FP16.safetensors',
        saved: userEdit,
      );
      expect(resolved, userEdit);
    });

    test('per-model user steps win over preset in display resolution', () {
      // Device-proven 2026-12-13: Pony user steps=24 persisted and
      // generation ran 24, but the chat chip displayed preset 12.
      const pony = 'CyberRealisticPony_V12.7-vae_f16-q4_0.gguf';
      final preset = imageGenerationPresetForModel(pony);
      expect(preset.steps, 12);
      final user = preset.copyWith(steps: 24);
      // Even with stale saved keys (preset values) and a stale
      // preset identity, the per-model user record wins — the same
      // resolution generation and the chip both use.
      for (final presetModel in [pony, 'some-other-model.gguf', null]) {
        final resolved = resolveImageGenerationSettings(
          loadedModelName: pony,
          presetModelName: presetModel,
          saved: preset,
          userSettings: {pony: user},
        );
        expect(resolved.steps, 24, reason: 'presetModel=$presetModel');
      }
      // No user record: toggle-shaped preset, as before.
      final noUser = resolveImageGenerationSettings(
        loadedModelName: pony,
        presetModelName: null,
        saved: preset,
      );
      expect(noUser.steps, 12);
    });

    test('loaded model preset wins over stale settings', () {
      final resolved = resolveImageGenerationSettings(
        loadedModelName: 'realismByStableYogi_sd15V9LCM.safetensors',
        presetModelName: 'CyberRealistic_V8_FP16.safetensors',
        saved: userEdit,
      );
      expect(resolved.steps, 8);
      expect(resolved.cfgScale, 1.5);
      expect(resolved.sampleMethod, SampleMethod.lcm);
    });

    test('SDXL guard scales user dimensions, keeps steps/CFG/negative', () {
      final resolved = resolveImageGenerationSettings(
        loadedModelName: 'CyberRealisticPony_V12.7-vae_f16-q4_0.gguf',
        presetModelName: 'CyberRealisticPony_V12.7-vae_f16-q4_0.gguf',
        saved: const ImageGenerationPreset(
          width: 512,
          height: 768,
          steps: 40,
          cfgScale: 9,
          sampleMethod: SampleMethod.dpmpp2m,
          schedule: Schedule.karras,
          negativePrompt: 'keep me',
        ),
      );
      expect(resolved.width, 256);
      expect(resolved.height, 384);
      expect(resolved.steps, 40);
      expect(resolved.cfgScale, 9);
      expect(resolved.negativePrompt, 'keep me');
    });

    test('OpenCL caps SD 1.5 at proven 512 longest side, CPU keeps portrait',
        () {
      final saved = imageGenerationPresetForModel(
          'CyberRealistic_V8_FP16.safetensors');
      final openCl = resolveImageGenerationSettings(
        loadedModelName: 'CyberRealistic_V8_FP16.safetensors',
        presetModelName: 'CyberRealistic_V8_FP16.safetensors',
        saved: saved,
        backend: Backend.opencl,
      );
      expect(openCl.width, lessThanOrEqualTo(512));
      expect(openCl.height, 512);
      expect(openCl.steps, saved.steps);
      final cpu = resolveImageGenerationSettings(
        loadedModelName: 'CyberRealistic_V8_FP16.safetensors',
        presetModelName: 'CyberRealistic_V8_FP16.safetensors',
        saved: saved,
        backend: Backend.cpu,
      );
      expect(cpu.width, 512);
      expect(cpu.height, 768);
      // Square proven size passes through untouched on OpenCL.
      final square = saved.copyWith(width: 512, height: 512);
      expect(square.guarded(isSdxl: false, backend: Backend.opencl), square);
    });

    test('CPU fallback only for GPU allocation failures', () {
      expect(
        shouldFallbackToCpuAfterGenerationFailure(
          backend: Backend.opencl,
          error: 'Image generation failed (null result): '
              'ggml-opencl: failed to allocate 1152 MiB compute buffer',
        ),
        isTrue,
      );
      expect(
        shouldFallbackToCpuAfterGenerationFailure(
          backend: Backend.vulkan,
          error: 'alloc compute buffer failed',
        ),
        isTrue,
      );
      expect(
        shouldFallbackToCpuAfterGenerationFailure(
          backend: Backend.cpu,
          error: 'failed to allocate compute buffer',
        ),
        isFalse,
      );
      expect(
        shouldFallbackToCpuAfterGenerationFailure(
          backend: Backend.opencl,
          error: 'Image generation cancelled',
        ),
        isFalse,
      );
      expect(
        shouldFallbackToCpuAfterGenerationFailure(
          backend: Backend.opencl,
          error: 'img2img unavailable on this backend',
        ),
        isFalse,
      );
    });

    test('steps clamp to the raised 40 cap, not 20', () {
      expect(AppConstants.maxImageSteps, 40);
      expect(userEdit.copyWith(steps: 99).normalized.steps, 40);
      expect(userEdit.copyWith(steps: 0).normalized.steps, 1);
    });
  });

  group('negative prompt plumbing', () {
    test('default negative targets deformity', () {
      for (final term in [
        'deformed',
        'bad anatomy',
        'bad hands',
        'extra fingers',
        'missing fingers',
        'distorted face',
        'asymmetrical eyes',
        'blurry',
        'lowres',
        'watermark',
        'text',
      ]) {
        expect(AppConstants.defaultImageNegativePrompt, contains(term));
      }
    });

    test('isolate message carries negative, CFG, sampler, size, steps', () {
      final message = SdIsolateProcessor.buildGenerateMessage(
        prompt: 'portrait',
        negativePrompt: 'deformed, bad hands',
        width: 512,
        height: 768,
        steps: 28,
        cfgScale: 7.5,
        sampleMethod: SampleMethod.dpmpp2m,
        schedule: Schedule.karras,
      );
      expect(message['command'], 'generate');
      expect(message['negativePrompt'], 'deformed, bad hands');
      expect(message['width'], 512);
      expect(message['height'], 768);
      expect(message['steps'], 28);
      expect(message['cfgScale'], 7.5);
      expect(message['sampleMethod'], SampleMethod.dpmpp2m.index);
      expect(message['schedule'], Schedule.karras.index);
    });
  });

  group('user edits win over preset (2026-12-13 steps stuck at 12)', () {
    const pony = 'CyberRealisticPony_V12.7-vae_f16-q4_0.gguf';

    test('preset is only the initial default for an unadjusted model', () {
      final resolved = resolveImageSettingsForLoad(
        modelName: pony,
        userSettings: const {},
      );
      expect(resolved.steps, 12);
    });

    test('manual steps/CFG/size/negative survive reload', () {
      final user = imageGenerationPresetForModel(pony).copyWith(
        steps: 28,
        cfgScale: 9,
        width: 512,
        height: 512,
        negativePrompt: 'mine',
      );
      final resolved = resolveImageSettingsForLoad(
        modelName: pony,
        userSettings: {pony: user},
      );
      expect(resolved.steps, 28);
      expect(resolved.cfgScale, 9);
      expect(resolved.negativePrompt, 'mine');
    });

    test('user settings codec round-trips and tolerates junk', () {
      final user = imageGenerationPresetForModel(pony).copyWith(steps: 33);
      final decoded =
          decodeImageUserSettings(encodeImageUserSettings({pony: user}));
      expect(decoded[pony]?.steps, 33);
      expect(decodeImageUserSettings(null), isEmpty);
      expect(decodeImageUserSettings('not json'), isEmpty);
      expect(decodeImageUserSettings('{"x": 5}'), isEmpty);
    });

    test('another model still gets its own preset, not stale edits', () {
      final resolved = resolveImageSettingsForLoad(
        modelName: 'CyberRealistic_V8_FP16.safetensors',
        userSettings: {
          pony: imageGenerationPresetForModel(pony).copyWith(steps: 28),
        },
        toggles: ImageImprovementToggles.allOn,
      );
      expect(resolved.steps, 28); // V8's own preset steps
      expect(resolved.width, 512);
      expect(resolved.height, 768);
    });
  });

  group('backend selection (2026-12-13 CPU could not be changed)', () {
    test('explicit GPU choice is attempted, SDXL included', () {
      // No SDXL veto in the decision: forceCpu false + under the
      // guard means GPU is attempted with CPU fallback.
      final decision = resolveImageBackendUse(
        forceCpu: false,
        modelSizeMb: 2600,
        gpuGuardMb: 4096,
      );
      expect(decision.useGpu, isTrue);
      expect(decision.reason, isNull);
    });

    test('GPU Safety veto carries a plain reason, never silent', () {
      final decision = resolveImageBackendUse(
        forceCpu: false,
        modelSizeMb: 2600,
        gpuGuardMb: 1843,
      );
      expect(decision.useGpu, isFalse);
      expect(decision.reason, contains('GPU Safety'));
      expect(decision.reason, contains('2600MB'));
    });

    test('user CPU choice is honoured without a veto reason', () {
      final decision = resolveImageBackendUse(
        forceCpu: true,
        modelSizeMb: 100,
        gpuGuardMb: 1843,
      );
      expect(decision.useGpu, isFalse);
      expect(decision.reason, isNull);
    });
  });

  group('native padded result (2026-12-13 bad result size)', () {
    test('dimensions sent to native are multiples of 64', () {
      final openCl = imageGenerationPresetForModel(
              'CyberRealistic_V8_FP16.safetensors')
          .guarded(isSdxl: false, backend: Backend.opencl);
      expect(openCl.width, 320);
      expect(openCl.height, 512);
      expect(openCl.width % 64, 0);
      expect(openCl.height % 64, 0);
      const odd = ImageGenerationPreset(
        width: 336,
        height: 500,
        steps: 10,
        cfgScale: 7,
        sampleMethod: SampleMethod.dpmpp2m,
        schedule: Schedule.karras,
      );
      expect(odd.normalized.width % 64, 0);
      expect(odd.normalized.height % 64, 0);
    });

    test('384x512 padded buffer crops to requested 336x512', () {
      // The exact device case: 589824 bytes for 336x512.
      final padded = Uint8List(384 * 512 * 3);
      for (var y = 0; y < 512; y++) {
        for (var x = 0; x < 384; x++) {
          padded[(y * 384 + x) * 3] = x % 256;
          padded[(y * 384 + x) * 3 + 1] = y % 256;
        }
      }
      final cropped = cropPaddedRgb(padded, width: 336, height: 512);
      expect(cropped, isNotNull);
      expect(cropped!.length, 336 * 512 * 3);
      // Row content preserved, padding columns dropped.
      expect(cropped[(100 * 336 + 335) * 3], 335 % 256);
      expect(cropped[(100 * 336 + 335) * 3 + 1], 100);
      expect(cropped[(511 * 336) * 3 + 1], 511 % 256);
    });

    test('exact size passes through, garbage size rejected', () {
      final exact = Uint8List(320 * 512 * 3);
      expect(cropPaddedRgb(exact, width: 320, height: 512), exact);
      expect(cropPaddedRgb(Uint8List(12345), width: 320, height: 512),
          isNull);
      // Smaller than requested is never a padded image.
      expect(
          cropPaddedRgb(Uint8List(256 * 512 * 3), width: 320, height: 512),
          isNull);
    });
  });
}
