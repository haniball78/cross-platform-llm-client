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
}
