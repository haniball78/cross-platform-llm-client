import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/controllers/model_controller.dart';
import 'package:privatelm/models/ai_model.dart';

void main() {
  group('ModelController.shouldAutoLoad', () {
    test('loads only when nothing is loaded or loading, a last model '
        'exists, and local may be used', () {
      expect(
        ModelController.shouldAutoLoad(
          isLoaded: false,
          isLoading: false,
          canLoadLast: true,
          localMayBeUsed: true,
        ),
        isTrue,
      );
    });

    test('never loads when any single condition fails', () {
      // Every combination except the one true case above.
      for (final isLoaded in [false, true]) {
        for (final isLoading in [false, true]) {
          for (final canLoadLast in [false, true]) {
            for (final localMayBeUsed in [false, true]) {
              if (!isLoaded &&
                  !isLoading &&
                  canLoadLast &&
                  localMayBeUsed) {
                continue;
              }
              expect(
                ModelController.shouldAutoLoad(
                  isLoaded: isLoaded,
                  isLoading: isLoading,
                  canLoadLast: canLoadLast,
                  localMayBeUsed: localMayBeUsed,
                ),
                isFalse,
                reason: 'isLoaded=$isLoaded isLoading=$isLoading '
                    'canLoadLast=$canLoadLast '
                    'localMayBeUsed=$localMayBeUsed',
              );
            }
          }
        }
      }
    });

    test('cloud-only never auto-loads', () {
      expect(
        ModelController.shouldAutoLoad(
          isLoaded: false,
          isLoading: false,
          canLoadLast: true,
          localMayBeUsed: false,
        ),
        isFalse,
      );
    });
  });

  group('ModelController.shouldLoadSilently', () {
    test('silent only when it fits and memory is not critically low', () {
      expect(
          ModelController.shouldLoadSilently(
              fits: true, isCriticallyLow: false),
          isTrue);
      expect(
          ModelController.shouldLoadSilently(
              fits: true, isCriticallyLow: true),
          isFalse);
      expect(
          ModelController.shouldLoadSilently(
              fits: false, isCriticallyLow: false),
          isFalse);
      expect(
          ModelController.shouldLoadSilently(
              fits: false, isCriticallyLow: true),
          isFalse);
    });
  });

  group('ModelController.switchableTextModels', () {
    AiModel model(String filename) => AiModel(
          name: filename,
          filename: filename,
          url: '',
          size: '1 GB',
          description: '',
          template: 'chatml',
        );

    test('offers downloaded GGUF and LiteRT models only', () {
      final models = [
        model('qwen3-1.7b.gguf'),
        model('gemma-4-e2b.litertlm'),
        model('qwen3-8b.gguf'), // not downloaded
        model('flux.safetensors'), // image model
        model('qwen2-vl-2b-mmproj.gguf'), // vision projector
        model('taesd.safetensors'), // helper file
      ];
      final downloaded = {
        'qwen3-1.7b.gguf',
        'gemma-4-e2b.litertlm',
        'flux.safetensors',
        'qwen2-vl-2b-mmproj.gguf',
        'taesd.safetensors',
      };
      final result = ModelController.switchableTextModels(
        models: models,
        downloadedFiles: downloaded,
      );
      expect(
        result.map((m) => m.filename).toList(),
        ['qwen3-1.7b.gguf', 'gemma-4-e2b.litertlm'],
      );
    });

    test('never offers SDXL image GGUFs (template sd) as text models', () {
      final imageGguf = AiModel(
        name: 'RealVisXL V4.0 Lightning (SDXL GGUF)',
        filename: 'realvisxl-v40-lightning-q8_0.gguf',
        url: '',
        size: '4.2 GB',
        description: '',
        template: 'sd',
      );
      final result = ModelController.switchableTextModels(
        models: [model('qwen3-1.7b.gguf'), imageGguf],
        downloadedFiles: {
          'qwen3-1.7b.gguf',
          'realvisxl-v40-lightning-q8_0.gguf',
        },
      );
      expect(result.map((m) => m.filename).toList(), ['qwen3-1.7b.gguf']);
    });

    test('empty when nothing downloaded', () {
      final result = ModelController.switchableTextModels(
        models: [model('qwen3-1.7b.gguf')],
        downloadedFiles: {},
      );
      expect(result, isEmpty);
    });
  });
}
