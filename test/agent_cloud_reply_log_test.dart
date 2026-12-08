import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/app_log_service.dart';
import 'package:privatelm/services/cloud_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

/// Scripted brain: returns the queued replies in order, whatever the
/// prompt is (same stand-in as cloud_escalation_test.dart).
class _ScriptedBrain extends InferenceService {
  _ScriptedBrain(this.replies);

  final List<String> replies;
  var _next = 0;

  @override
  Future<String> generate({
    required String prompt,
    String? systemPrompt,
    List<Map<String, String>>? conversationHistory,
    String source = 'chat',
    String? imagePath,
    String? audioPath,
    int? maxTokens,
    List<String> stopSequences = const [],
    void Function(String token)? onToken,
  }) async {
    if (_next >= replies.length) return 'Done.';
    return replies[_next++];
  }
}

/// Fake cloud: answers with a canned reply. No network, no provider
/// keys needed beyond the Hive setting that makes
/// [CloudService.agentCloudProvider] non-null.
class _FakeCloud extends CloudService {
  String canned = 'cloud answer';
  List<Map<String, dynamic>>? lastTools;

  @override
  Future<String> sendMessageAs(
    String provider, {
    required List<Map<String, String>> messages,
    String? imageBase64,
    int? maxTokens,
    List<Map<String, dynamic>>? tools,
  }) async {
    lastTools = tools;
    return canned;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AgentService cloud reply logging', () {
    late Directory dir;
    late Directory logDir;
    late _FakeCloud cloud;
    late AppLogService appLog;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('cloud_log_test');
      logDir = await Directory.systemTemp.createTemp('cloud_log_app');
      Hive.init(dir.path);
      final hive = await HiveService().init();
      Get.put(hive);
      await hive.setSetting(AppConstants.keyGroqKey, 'gsk-test-key');
      cloud = _FakeCloud();
      Get.put<CloudService>(cloud);
      appLog = AppLogService(logDirectory: logDir);
      await appLog.init();
      Get.put(appLog);
    });

    tearDown(() async {
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
      await logDir.delete(recursive: true);
    });

    AgentService agentWithBrain(_ScriptedBrain brain) {
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);
      return AgentService();
    }

    Future<List<String>> readLogLines() async {
      await appLog.flushPending();
      final file = File('${logDir.path}/app-log.txt');
      if (!await file.exists()) return <String>[];
      return file.readAsLines();
    }

    test('a successful cloud reply leaves a provider+model line', () async {
      // Two broken local JSON replies escalate to the cloud, exactly
      // like the cloud_escalation_test routing test.
      final agent = agentWithBrain(_ScriptedBrain([
        '{"tool": "guestWrite", "path":',
        '{"tool": "guestWrite", "path":',
      ]));
      cloud.canned = 'cloud fixed it';
      final reply = await agent.askModel(
        prompt: 'do it',
        systemPrompt: 'sys',
      );
      expect(reply.brain, 'cloud');
      expect(reply.text, 'cloud fixed it');
      final lines = await readLogLines();
      expect(
        lines.any((l) => l.contains(
            '[Inference] Cloud reply - groq / openai/gpt-oss-120b, 14 chars')),
        isTrue,
      );
      expect(lines.any((l) => l.contains('cloud fixed it')), isFalse);
    });

    test('cloud brain receives tool specs when provided', () async {
      final agent = agentWithBrain(_ScriptedBrain([]));
      agent.brainMode.value = 'cloud';
      cloud.canned = 'ok';
      final tools = [
        {
          'type': 'function',
          'function': {
            'name': 'local.now',
            'description': 'time',
            'parameters': {'type': 'object', 'properties': <String, dynamic>{}},
          }
        }
      ];
      final reply = await agent.askModel(
        prompt: 'what time is it',
        systemPrompt: 'sys',
        cloudTools: tools,
      );
      expect(reply.brain, 'cloud');
      expect(cloud.lastTools, tools);
    });


    test('an ERROR cloud reply leaves no cloud-reply line', () async {
      final agent = agentWithBrain(_ScriptedBrain([
        '{"tool": "guestWrite", "path":',
        '{"tool": "guestWrite", "path":',
      ]));
      cloud.canned = 'ERROR: Groq is down';
      final reply = await agent.askModel(
        prompt: 'do it',
        systemPrompt: 'sys',
      );
      expect(reply.brain, 'cloud');
      expect(reply.text, startsWith('ERROR'));
      final lines = await readLogLines();
      expect(lines.any((l) => l.contains('Cloud reply')), isFalse);
    });
  });
}
