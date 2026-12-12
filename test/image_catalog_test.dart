import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/models/ai_model.dart';

void main() {
  group('image model catalog entries', () {
    const expected = {
      'realvisxl-v40-lightning-q8_0.gguf':
          'https://huggingface.co/darkmaniac7/TokForge-RealVisXL-Lightning-GGUF/resolve/main/realvisxl-v40-lightning-q8_0.gguf',
      'CyberRealisticPony_V12.7-vae_f16-q4_0.gguf':
          'https://huggingface.co/Green-Sky/CyberRealisticPony-GGUF/resolve/main/CyberRealisticPony_V12.7-vae_f16-q4_0.gguf',
      'Realistic_Vision_V6.0_NV_B1_fp16.safetensors':
          'https://huggingface.co/SG161222/Realistic_Vision_V6.0_B1_noVAE/resolve/main/Realistic_Vision_V6.0_NV_B1_fp16.safetensors',
      'realismByStableYogi_sd15V9LCM.safetensors':
          'https://huggingface.co/Stableyogi/Realism-Checkpoints/resolve/main/realismByStableYogi_sd15V9LCM.safetensors',
      'CyberRealistic_FINAL_FP16.safetensors':
          'https://huggingface.co/cyberdelia/CyberRealistic/resolve/main/CyberRealistic_FINAL_FP16.safetensors',
      'epicrealism_naturalSinRC1VAE.safetensors':
          'https://huggingface.co/mmmilana/epicrealism_naturalSinRC1VAE/resolve/main/epicrealism_naturalSinRC1VAE.safetensors',
      'majicmixRealistic_v7.safetensors':
          'https://huggingface.co/putrachixal/majicmixRealistic/resolve/main/majicmixRealistic_v7.safetensors',
    };

    test('the added models are present with exact download URLs', () {
      for (final entry in expected.entries) {
        final matches = AppConstants.availableModels
            .where((m) => m['filename'] == entry.key)
            .toList();
        expect(matches, hasLength(1), reason: entry.key);
        expect(matches.single['url'], entry.value, reason: entry.key);
        expect(matches.single['template'], 'sd', reason: entry.key);
      }
    });

    test('all classify as SD image models, including the GGUFs', () {
      for (final filename in expected.keys) {
        final map = AppConstants.availableModels
            .singleWhere((m) => m['filename'] == filename);
        final model = AiModel.fromMap(map);
        expect(model.runtime, AiModel.runtimeSd, reason: filename);
      }
    });

    test('every catalog entry has a filename and an https URL', () {
      for (final m in AppConstants.availableModels) {
        expect(m['filename'], isNotEmpty, reason: '${m['name']}');
        expect(m['url'], startsWith('https://'), reason: '${m['name']}');
      }
    });
  });
}
