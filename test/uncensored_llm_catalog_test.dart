import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/models/ai_model.dart';

void main() {
  group('uncensored LLM catalog entries', () {
    const expected = {
      'qwen3-8b-abliterated-v2-q4_k_m.gguf': (
        'https://huggingface.co/mradermacher/Huihui-Qwen3-8B-abliterated-v2-GGUF/resolve/main/Huihui-Qwen3-8B-abliterated-v2.Q4_K_M.gguf',
        'chatml',
      ),
      'dolphin3.0-llama3.1-8b-q4_k_m.gguf': (
        'https://huggingface.co/dphn/Dolphin3.0-Llama3.1-8B-GGUF/resolve/main/Dolphin3.0-Llama3.1-8B-Q4_K_M.gguf',
        'llama3',
      ),
      'qwen3.5-4b-abliterated-q4_k_m.gguf': (
        'https://huggingface.co/mradermacher/Huihui-Qwen3.5-4B-abliterated-GGUF/resolve/main/Huihui-Qwen3.5-4B-abliterated.Q4_K_M.gguf',
        'chatml',
      ),
    };

    test('the three added models are present with exact download URLs', () {
      for (final entry in expected.entries) {
        final matches = AppConstants.availableModels
            .where((m) => m['filename'] == entry.key)
            .toList();
        expect(matches, hasLength(1), reason: entry.key);
        expect(matches.single['url'], entry.value.$1, reason: entry.key);
        expect(matches.single['template'], entry.value.$2, reason: entry.key);
      }
    });

    test('all three classify as llama text models, not image models', () {
      for (final filename in expected.keys) {
        final map = AppConstants.availableModels
            .singleWhere((m) => m['filename'] == filename);
        final model = AiModel.fromMap(map);
        expect(model.runtime, AiModel.runtimeLlama, reason: filename);
      }
    });
  });

  group('uncensored Gemma LiteRT catalog entries', () {
    const expected = {
      'gemma-4-E4B-it-abliterated.litertlm':
          'https://huggingface.co/olekk/gemma-4-E4B-it-abliterated-litert-lm/resolve/main/gemma-4-E4B-it-abliterated.litertlm',
      'gemma-4-E2B-it-Uncensored-MAX.litertlm':
          'https://huggingface.co/PeppX/gemma-4-e2b-uncensored-litertlm/resolve/main/gemma-4-E2B-it-Uncensored-MAX.litertlm',
    };

    test('both models are present with exact download URLs', () {
      for (final entry in expected.entries) {
        final matches = AppConstants.availableModels
            .where((m) => m['filename'] == entry.key)
            .toList();
        expect(matches, hasLength(1), reason: entry.key);
        expect(matches.single['url'], entry.value, reason: entry.key);
        expect(matches.single['template'], 'litert', reason: entry.key);
        expect(matches.single['runtime'], 'litert', reason: entry.key);
      }
    });

    test('both classify as LiteRT text models, not image models', () {
      for (final filename in expected.keys) {
        final map = AppConstants.availableModels
            .singleWhere((m) => m['filename'] == filename);
        final model = AiModel.fromMap(map);
        expect(model.runtime, AiModel.runtimeLiteRt, reason: filename);
      }
    });
  });
}
