import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/services/agent_plan.dart';
import 'package:privatelm/services/cli_tools.dart';

void main() {
  group('CLI run timeout budget', () {
    test('defaults to 300s and clamps requests to the guest cap', () {
      expect(CliTools.clampTimeout(null), 300);
      expect(CliTools.clampTimeout(60), 60);
      expect(CliTools.clampTimeout(9999), CliTools.maxTimeoutSeconds);
      expect(CliTools.clampTimeout(0), 1);
    });

    test('timeout returns partial output instead of bare failure', () {
      final out = CliTools.formatResult(
        tool: 'opencodeRun',
        binary: 'opencode',
        raw: 'error: command timed out after 300s — session restarted\n'
            '{"type":"text","part":{"text":"the answer is 4"}}',
      );
      expect(out, contains('opencodeRun timed out'));
      expect(out, contains('the answer is 4'));
      // Still a failed step for the plan machinery.
      expect(AgentPlan.looksFailed(out), isTrue);
    });
  });

  group('catalog CPU-only marking', () {
    test('qwen35 entries are CPU-only by filename', () {
      expect(AppConstants.catalogCpuOnly('qwen3.5-4b-abliterated-q4_k_m.gguf'),
          isTrue);
      expect(
          AppConstants.catalogCpuOnly(
              '/data/models/qwen3.5-4b-instruct-q4_k_m.gguf'),
          isTrue);
    });

    test('qwen35 architecture is CPU-only even when renamed', () {
      expect(AppConstants.cpuOnlyArchitecture('qwen35'), isTrue);
      expect(AppConstants.cpuOnlyArchitecture('qwen35moe'), isTrue);
      expect(AppConstants.cpuOnlyArchitecture('qwen3'), isFalse);
      expect(AppConstants.cpuOnlyArchitecture(null), isFalse);
    });

    test('other catalog models are not CPU-only', () {
      expect(AppConstants.catalogCpuOnly('qwen3-4b-instruct-q4_k_m.gguf'),
          isFalse);
      expect(AppConstants.catalogCpuOnly('unknown-model.gguf'), isFalse);
    });
  });

  group('SDXL heavy-model guard', () {
    test('SDXL catalog entries warn heavy, native weights, memory check',
        () {
      for (final name in ['RealVisXL', 'CyberRealistic Pony']) {
        final entry = AppConstants.availableModels
            .firstWhere((m) => m['name']!.contains(name));
        expect(entry['description'], contains('Very heavy'), reason: name);
        expect(entry['description'], contains('native quantized weights'),
            reason: name);
        expect(entry['description'], contains('memory check'), reason: name);
        expect(entry['description'], contains('CPU-only'), reason: name);
        expect(entry['description'], contains('not yet proven'),
            reason: name);
      }
    });

    test('SDXL detection covers catalog filenames, not SD 1.5', () {
      expect(AppConstants.isSdxlImageModel('realvisxl-v40-lightning-q8_0.gguf'),
          isTrue);
      expect(
          AppConstants.isSdxlImageModel(
              'CyberRealisticPony_V12.7-vae_f16-q4_0.gguf'),
          isTrue);
      expect(
          AppConstants.isSdxlImageModel('CyberRealistic_V8_FP16.safetensors'),
          isFalse);
      expect(
          AppConstants.isSdxlImageModel(
              'Realistic_Vision_V6.0_NV_B1_fp16.safetensors'),
          isFalse);
    });
  });
}
