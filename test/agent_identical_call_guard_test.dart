import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/guest_docx.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

/// Scripted brain that returns the queued replies in order and records
/// every prompt it receives — the identical-call guard is about how
/// many rounds run, so the tests assert on the prompt count as well
/// as on the outcome.
class _RecordingBrain extends InferenceService {
  _RecordingBrain(this.replies);

  final List<String> replies;
  final prompts = <String>[];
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
    prompts.add(prompt);
    if (_next >= replies.length) return 'Done.';
    return replies[_next++];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  group('identical-call guard (t23 listTools loop)', () {
    late Directory dir;

    String readBytesBase64() => base64Encode(
          GuestDocx.buildDocxBytes(
            title: 'Random Document',
            paragraphs: ['Fact one'],
          ),
        );

    Future<
        ({
          ToolLoopResult result,
          List<String> prompts,
        })> runLoop(
      List<String> replies, {
      required String request,
    }) async {
      dir = await Directory.systemTemp.createTemp('identical_call_test');
      Hive.init(dir.path);
      final hive = await HiveService().init();
      Get.put(hive);
      final brain = _RecordingBrain(replies);
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);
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
          case 'agentGuestReadBytes':
            return readBytesBase64();
          default:
            return null;
        }
      });
      final agent = AgentService();
      final result = await agent.runToolLoop(
        history: const [
          {'role': 'user', 'content': 'Check the phone brightness'},
        ],
        lastUserText: request,
        systemPrompt: 'sys',
      );
      final prompts = List<String>.from(brain.prompts);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, null);
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
      return (result: result, prompts: prompts);
    }

    const request = 'Check the phone brightness and tell me the number';

    const listToolsCall = '{"tool":"listTools"}';

    test('three identical listTools calls end the run with an honest '
        'note, not raw JSON', () async {
      // Live proof 2026-12-08, test t23: 19 identical listTools
      // calls in one run, the final message the raw
      // {"tool":"listTools"} JSON.
      final (:result, :prompts) = await runLoop([
        listToolsCall,
        listToolsCall,
        listToolsCall,
        listToolsCall,
        listToolsCall,
        'Done.',
      ], request: request);
      // The third identical call never executed: two executions,
      // then the guard ended the run — three rounds, not twenty.
      expect(prompts.length, 3);
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('repeating the same tool call'));
      expect(result.finalText, contains('listTools'));
      expect(result.finalText, isNot(contains('{"tool"')));
      expect(
        'listTools'.allMatches(result.toolUses.join('\n')).length,
        2,
      );
    });

    test('a second call with different arguments still runs', () async {
      final (:result, :prompts) = await runLoop([
        '{"tool":"guestRead","path":"a-notes.docx"}',
        '{"tool":"guestRead","path":"b-notes.docx"}',
        'Done.',
      ], request: request);
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('Done'));
      expect(prompts.length, 3);
      // Both reads executed: different args are different calls.
      expect(result.toolUses.join('\n'), contains('a-notes.docx'));
      expect(result.toolUses.join('\n'), contains('b-notes.docx'));
    });

    test('the same call twice with another call between them does not '
        'trip the guard', () async {
      final (:result, :prompts) = await runLoop([
        listToolsCall,
        '{"tool":"now"}',
        listToolsCall,
        'Done.',
      ], request: request);
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('Done'));
      expect(prompts.length, 4);
      expect(result.finalText, isNot(contains('repeating')));
    });

    test('the same call three times with other calls between them '
        'does not trip the guard', () async {
      // Regression 2026-12-08 (parent review of 493f6aa): the
      // run-level guard killed legitimate re-use — dump → tap →
      // dump → tap → dump is a normal phone session, not a loop.
      // Consecutive counting only trips on a streak.
      const dumpScreenCall = '{"tool":"dumpScreen"}';
      const tapCall = '{"tool":"tap","x":100,"y":200}';
      final (:result, :prompts) = await runLoop([
        dumpScreenCall,
        tapCall,
        dumpScreenCall,
        tapCall,
        dumpScreenCall,
        'Done.',
      ], request: request);
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('Done'));
      expect(prompts.length, 6);
      expect(result.finalText, isNot(contains('repeating')));
      // All three dumps executed: re-use after other calls is not
      // a loop.
      expect(
        'dumpScreen'.allMatches(result.toolUses.join('\n')).length,
        3,
      );
    });

    test('repeated discovery listTools calls in plan mode trip the '
        'guard too', () async {
      const goodPlan = '{"goal": "Check the phone brightness", "steps": '
          '[{"id": 1, "title": "Check the brightness", '
          '"doneWhen": "brightness known", "toolHint": "wirelessShell"}]}';
      final (:result, :prompts) = await runLoop([
        goodPlan,
        listToolsCall,
        listToolsCall,
        listToolsCall,
        'Done.',
      ], request: request);
      // Plan adoption plus three listTools rounds; the third listing
      // trips the guard instead of re-asking the step again.
      expect(prompts.length, 4);
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('repeating the same tool call'));
      expect(result.finalText, isNot(contains('{"tool"')));
      // The step was never done by merely listing the tools.
      expect(result.toolUses.join('\n'), isNot(contains('Step 1 done')));
    });

    test('a run that reaches the round limit on distinct calls ends '
        'with an honest note, not the raw call', () async {
      // Twenty distinct reads: no call repeats, so the guard never
      // trips — the limit itself must not leak the raw call JSON.
      final replies = List<String>.generate(
        20,
        (i) => '{"tool":"guestRead","path":"note-$i.docx"}',
      );
      final (:result, :prompts) = await runLoop(replies, request: request);
      expect(prompts.length, 20);
      expect(result.hitLimit, isTrue);
      expect(result.finalText, contains('ran out of steps'));
      expect(result.finalText, isNot(contains('{"tool"')));
    });
  });
}
