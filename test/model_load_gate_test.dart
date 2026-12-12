import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/ffi/sd_ffi_bindings.dart';
import 'package:privatelm/services/model_load_gate.dart';

const _gb = 1024 * 1024 * 1024;

void main() {
  group('image weight type selection', () {
    test('native maps to SD_TYPE_COUNT (41) in stable-diffusion.h', () {
      expect(QuantizationType.native.nativeValue, 41);
      expect(QuantizationType.f16.nativeValue, 1);
    });

    test('GGUF image models always load native, whatever was saved', () {
      // The 2026-12-12 LMK kill: saved FP16 forced on a q4_0 SDXL GGUF
      // expanded 2.6 GB of weights to ~6.8 GB in RAM.
      for (final saved in QuantizationType.values) {
        expect(
          effectiveImageQuantization(
              '/models/CyberRealisticPony_V12.7-vae_f16-q4_0.gguf', saved),
          QuantizationType.native,
          reason: 'saved=$saved',
        );
        expect(
          effectiveImageQuantization(
              '/models/realvisxl-v40-lightning-q8_0.GGUF', saved),
          QuantizationType.native,
          reason: 'saved=$saved',
        );
        // Imported/renamed SD 1.5 GGUF gets the same protection.
        expect(
          effectiveImageQuantization('/models/imported-sd15.gguf', saved),
          QuantizationType.native,
          reason: 'saved=$saved',
        );
      }
    });

    test('safetensors keeps the saved preference (proven SD 1.5 path)', () {
      expect(
        effectiveImageQuantization(
            '/models/CyberRealistic_V8_FP16.safetensors', QuantizationType.f16),
        QuantizationType.f16,
      );
      expect(
        effectiveImageQuantization('/models/CyberRealistic_V8_FP16.safetensors',
            QuantizationType.q8_0),
        QuantizationType.q8_0,
      );
    });

    test('native appended last so saved preference indices never shift', () {
      expect(QuantizationType.f16.index, 1);
      expect(QuantizationType.native.index, QuantizationType.values.length - 1);
    });
  });

  group('memory gate decision', () {
    test('allows when estimate plus margin fits available RAM', () {
      final d =
          evaluateLoadGate(estimatedBytes: 3 * _gb, availableBytes: 5 * _gb);
      expect(d.allowed, isTrue);
    });

    test('refuses when estimate exceeds available RAM', () {
      final d =
          evaluateLoadGate(estimatedBytes: 7 * _gb, availableBytes: 5 * _gb);
      expect(d.allowed, isFalse);
    });

    test('refuses a load that only fits by eating the margin', () {
      final d = evaluateLoadGate(
          estimatedBytes: 5 * _gb - 100 * 1024 * 1024, availableBytes: 5 * _gb);
      expect(d.allowed, isFalse);
    });

    test('unmeasured memory allows (sheet already warned)', () {
      expect(
          evaluateLoadGate(estimatedBytes: 7 * _gb, availableBytes: 0).allowed,
          isTrue);
    });
  });

  group('estimates calibrated to the device-proven cases', () {
    // Pony attempt 2026-12-12: 5.1 GB available at app start, Gemma
    // unloaded before the image load.
    const available = 51 * _gb ~/ 10;

    test('Pony native q4 (2.6 GB file) fits', () {
      final est = estimateImageLoadBytes(
          fileBytes: 2598159744, expansionFactor: 1.0, isSdxl: true);
      expect(
          evaluateLoadGate(estimatedBytes: est, availableBytes: available)
              .allowed,
          isTrue);
    });

    test('the old FP16 expansion (~6.8 GB weights) would be refused', () {
      final est = estimateImageLoadBytes(
          fileBytes: 2598159744, expansionFactor: 2.62, isSdxl: true);
      expect(
          evaluateLoadGate(estimatedBytes: est, availableBytes: available)
              .allowed,
          isFalse);
    });

    test('proven SD 1.5 safetensors (2.1 GB) fits with room', () {
      final est = estimateImageLoadBytes(
          fileBytes: 2132651162, expansionFactor: 1.0, isSdxl: false);
      expect(
          evaluateLoadGate(estimatedBytes: est, availableBytes: available)
              .allowed,
          isTrue);
    });

    test('RealVisXL q8 (4.2 GB file) is refused at 5.1 GB available', () {
      final est = estimateImageLoadBytes(
          fileBytes: 42 * _gb ~/ 10, expansionFactor: 1.0, isSdxl: true);
      expect(
          evaluateLoadGate(estimatedBytes: est, availableBytes: available)
              .allowed,
          isFalse);
    });

    test('LiteRT E4B (3.66 GB file) fits; an 8B text GGUF does not', () {
      final litert = estimateLiteRtLoadBytes(fileBytes: 366 * _gb ~/ 100);
      expect(
          evaluateLoadGate(estimatedBytes: litert, availableBytes: available)
              .allowed,
          isTrue);
      final text8b = estimateTextGgufFallbackBytes(fileBytes: 5 * _gb);
      expect(
          evaluateLoadGate(estimatedBytes: text8b, availableBytes: available)
              .allowed,
          isFalse);
    });
  });
}
