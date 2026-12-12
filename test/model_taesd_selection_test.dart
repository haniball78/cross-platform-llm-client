import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/controllers/model_controller.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/models/ai_model.dart';

AiModel catalogModel(String filename) {
  final map = AppConstants.availableModels
      .singleWhere((model) => model['filename'] == filename);
  return AiModel.fromMap(map);
}

void main() {
  group('ModelController TAESD selection', () {
    test('SD 1.5 catalog models use the SD 1.5 decoder', () {
      for (final filename in [
        'CyberRealistic_V8_FP16.safetensors',
        'Realistic_Vision_V6.0_NV_B1_fp16.safetensors',
        'realismByStableYogi_sd15V9LCM.safetensors',
        'CyberRealistic_FINAL_FP16.safetensors',
        'epicrealism_naturalSinRC1VAE.safetensors',
        'majicmixRealistic_v7.safetensors',
      ]) {
        final variant = ModelController.taesdVariantForModel(
          catalogModel(filename),
          filename,
        );
        expect(variant, TaesdVariant.sd15, reason: filename);
        expect(variant.filename, 'taesd.safetensors', reason: filename);
      }
    });

    test('new SDXL catalog models use TAESDXL', () {
      for (final filename in [
        'realvisxl-v40-lightning-q8_0.gguf',
        'CyberRealisticPony_V12.7-vae_f16-q4_0.gguf',
      ]) {
        final variant = ModelController.taesdVariantForModel(
          catalogModel(filename),
          filename,
        );
        expect(variant, TaesdVariant.sdxl, reason: filename);
        expect(
          variant.filename,
          'taesdxl_decoder_f16.safetensors',
          reason: filename,
        );
        expect(
          variant.url,
          'https://huggingface.co/darkmaniac7/TokForge-RealVisXL-Lightning-GGUF/resolve/main/taesdxl_decoder_f16.safetensors',
          reason: filename,
        );
      }
    });

    test('SDXL signals work for imported filenames without catalog data', () {
      expect(
        ModelController.taesdVariantForModel(
          null,
          'my-sdxl-checkpoint.gguf',
        ),
        TaesdVariant.sdxl,
      );
      expect(
        ModelController.taesdVariantForModel(
          null,
          'CyberRealisticPony_custom.gguf',
        ),
        TaesdVariant.sdxl,
      );
    });

    test('unknown imported models keep historical SD 1.5 behaviour', () {
      expect(
        ModelController.taesdVariantForModel(
            null, 'my-photo-model.safetensors'),
        TaesdVariant.sd15,
      );
    });

    test('SDXL never falls back to the SD 1.5 decoder path', () {
      expect(
        ModelController.taesdPathForVariant(
          TaesdVariant.sdxl,
          sd15Path: '/models/taesd.safetensors',
        ),
        isNull,
      );
      expect(
        ModelController.taesdPathForVariant(
          TaesdVariant.sdxl,
          sd15Path: '/models/taesd.safetensors',
          sdxlPath: '/models/taesdxl_decoder_f16.safetensors',
        ),
        '/models/taesdxl_decoder_f16.safetensors',
      );
      expect(
        ModelController.taesdPathForVariant(
          TaesdVariant.sd15,
          sd15Path: '/models/taesd.safetensors',
          sdxlPath: '/models/taesdxl_decoder_f16.safetensors',
        ),
        '/models/taesd.safetensors',
      );
    });
  });
}
