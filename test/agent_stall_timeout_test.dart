import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_plan.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/app_log_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

/// A brain that never answers: the 2026-12-04 A1 stall in miniature.
/// Its generate future never completes, so without a bound the loop
/// would wait forever — exactly what happened live (plan + step-1
/// thought shown, then 5+ min of silence, no log line, no final
/// answer).
class _HangingBrain extends InferenceService {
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
  }) =>
      Completer<String>().future;
}

/// Scripted brain: returns the queued replies in order.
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  group('stall timeouts (2026-12-04 A1 stall)', () {
    late Directory dir;
    late AppLogService appLog;
    late Duration savedToolTimeout;
    late Duration savedBrainTimeout;

    setUp(() async {
      savedToolTimeout = AgentService.toolExecutionTimeout;
      savedBrainTimeout = AgentService.brainReplyTimeout;
      dir = await Directory.systemTemp.createTemp('stall_timeout_test');
      Hive.init(dir.path);
      Get.put(await HiveService().init());
      // The app log is registered so the tests can prove the stall
      // leaves a trail in it — the A1 stall left none.
      appLog = AppLogService(logDirectory: dir);
      await appLog.init();
      Get.put<AppLogService>(appLog);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        switch (call.method) {
          case 'agentGuestSetupStatus':
            return {'state': 'ready', 'packagesInstalled': true};
          case 'agentAccessibilityEnabled':
            return false;
          case 'agentWirelessStatus':
            return {
              'wirelessDebugging': false,
              'adbTcpPort': 0,
              'paired': false,
              'guid': '',
            };
          default:
            return null;
        }
      });
    });

    tearDown(() async {
      AgentService.toolExecutionTimeout = savedToolTimeout;
      AgentService.brainReplyTimeout = savedBrainTimeout;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, null);
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
    });

    test('a brain that never answers ends the run with an honest '
        'ERROR note, not a hang', () async {
      // Shortened bound: the production value is 300s; the test
      // proves the mechanism, not the duration.
      AgentService.brainReplyTimeout = const Duration(seconds: 1);
      final brain = _HangingBrain();
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);

      final started = DateTime.now();
      final result = await AgentService().runToolLoop(
        history: const [
          {'role': 'user', 'content': 'Say hello'},
        ],
        lastUserText: 'Say hello',
        systemPrompt: 'sys',
      );
      final elapsed = DateTime.now().difference(started);

      expect(elapsed.inSeconds, lessThan(10),
          reason: 'the run must end at the timeout, not hang');
      expect(result.finalText, isNotNull);
      expect(result.finalText, startsWith('ERROR'));
      expect(result.finalText, contains('did not answer within 1s'));
      expect(result.finalText, contains('instead of waiting forever'));
      // The loop's ERROR branch logged it: the stall leaves a trail.
      expect(
        appLog.entries.any((e) => e.message.contains('Agent brain error')),
        isTrue,
      );
    });

    test('a native call that never replies fails the step honestly '
        'and the run ends', () async {
      // The mock never answers agentGuestShell: the native side
      // silently dropping the reply, as in the A1 stall.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        switch (call.method) {
          case 'agentGuestSetupStatus':
            return {'state': 'ready', 'packagesInstalled': true};
          case 'agentAccessibilityEnabled':
            return false;
          case 'agentWirelessStatus':
            return {
              'wirelessDebugging': false,
              'adbTcpPort': 0,
              'paired': false,
              'guid': '',
            };
          case 'agentGuestShell':
            return Completer<String>().future;
          default:
            return null;
        }
      });
      AgentService.toolExecutionTimeout = const Duration(seconds: 1);
      final brain = _ScriptedBrain([
        '{"goal": "Run a shell command", "steps": [{"id": 1, '
            '"title": "Run sleep", "doneWhen": "command finished", '
            '"toolHint": "guestShell"}]}',
        '{"tool":"guestShell","command":"sleep 5","timeout":30}',
        'Done.',
      ]);
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);

      final started = DateTime.now();
      final result = await AgentService().runToolLoop(
        history: const [
          {'role': 'user', 'content': 'Run sleep 5 in the guest'},
        ],
        lastUserText: 'Run sleep 5 in the guest',
        systemPrompt: 'sys',
      );
      final elapsed = DateTime.now().difference(started);

      expect(elapsed.inSeconds, lessThan(10),
          reason: 'the run must end at the timeout, not hang');
      // The run ended honestly with the brain's plain answer.
      expect(result.finalText, contains('Done'));
      expect(result.hitLimit, isFalse);
      // The timed-out step failed (and retried once) instead of
      // freezing the run: the timeout wording is visible in chat.
      final uses = result.toolUses.join('\n');
      expect(uses, contains('guestShell timed out after 1s'));
      expect(uses, contains('Step 1 failed — retrying once'));
      // The step machinery treats the timeout as a failure.
      expect(
        AgentPlan.looksFailed(
          'error: guestShell timed out after 1s — the phone did not answer',
        ),
        isTrue,
      );
      // The stall leaves a trail in the app log.
      expect(
        appLog.entries
            .any((e) => e.message.contains('Tool guestShell timed out')),
        isTrue,
      );
    });
  });
}
