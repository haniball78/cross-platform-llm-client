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
import 'package:privatelm/utils/agent_card_parser.dart';

/// Scripted brain that returns the queued replies in order and records
/// every prompt it receives — the unknown-tool fixes are about which
/// prompts are sent, so the tests assert on them as well as on the
/// outcome. It also records the conversation history of each call:
/// the discovery branch puts the tool list in history (the step
/// prompt itself is rebuilt each round), so the list reaching the
/// model is asserted there, not in the prompt.
class _RecordingBrain extends InferenceService {
  _RecordingBrain(this.replies);

  final List<String> replies;
  final prompts = <String>[];
  final histories = <List<Map<String, String>>>[];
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
    histories.add(List<Map<String, String>>.from(conversationHistory ?? []));
    if (_next >= replies.length) return 'Done.';
    return replies[_next++];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  group('unknown-tool loop fixes', () {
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
          List<List<Map<String, String>>> histories,
        })> runLoop(
      List<String> replies, {
      required String request,
    }) async {
      dir = await Directory.systemTemp.createTemp('unknown_tool_loop_test');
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
          case 'agentGuestWriteBytes':
            return 'wrote 1034 bytes to /home/agent/notes.docx';
          case 'agentGuestShare':
            final path = '${(call.arguments as Map)['path'] ?? 'file'}';
            final name = path.split('/').last;
            return {
              'name': name,
              'phonePath':
                  '/storage/emulated/0/Download/PrivateLM/$name',
              'size': 21,
              'uri': 'content://media/$name',
            };
          default:
            return null;
        }
      });
      final agent = AgentService();
      final result = await agent.runToolLoop(
        history: const [
          {'role': 'user', 'content': 'Edit notes.docx'},
        ],
        lastUserText: request,
        systemPrompt: 'sys',
      );
      final prompts = List<String>.from(brain.prompts);
      final histories =
          List<List<Map<String, String>>>.from(brain.histories);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, null);
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
      return (result: result, prompts: prompts, histories: histories);
    }

    const request = 'Edit notes.docx into a short report about AI then '
        'share it with me';

    const goodPlan = '{"goal": "Edit notes.docx into a short report then '
        'share it", "steps": [{"id": 1, "title": "Read notes.docx", '
        '"doneWhen": "content read", "toolHint": "guestRead"}, '
        '{"id": 2, "title": "Write the content for the report", '
        '"doneWhen": "notes.docx written", "toolHint": "guestWriteDocx"}, '
        '{"id": 3, "title": "Share notes.docx", '
        '"doneWhen": "file card shown", "toolHint": "guestShare"}]}';

    const readCall = '{"tool":"guestRead","path":"notes.docx"}';
    const writeCall = '{"tool":"guestWriteDocx","path":"notes.docx",'
        '"title":"AI","paragraphs":["Short report about AI."]}';
    const shareCall = '{"tool":"guestShare","path":"notes.docx"}';

    test('a plan naming an invented tool is refused once, then the '
        'corrected plan runs', () async {
      // The live 2026-12-03 failure: the plan framed the whole edit
      // around a 'Word' tool that does not exist.
      const inventedPlan =
          '{"goal": "Edit notes.docx into a short report then share it", '
          '"steps": [{"id": 1, "title": "Use the \'Word\' tool to open '
          'notes.docx", "doneWhen": "document open", '
          '"toolHint": "Word"}, {"id": 2, "title": "Write the report", '
          '"doneWhen": "notes.docx written", "toolHint": "guestWriteDocx"}, '
          '{"id": 3, "title": "Share notes.docx", '
          '"doneWhen": "file card shown", "toolHint": "guestShare"}]}';
      final (:result, :prompts, histories: _) = await runLoop([
        inventedPlan,
        goodPlan,
        readCall,
        writeCall,
        shareCall,
        'Done.',
      ], request: request);
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('Done'));
      // The refusal named the hallucination and the real tools.
      expect(
        prompts.any((p) =>
            p.contains('names tools that do not exist: Word') &&
            p.contains('Use only these real tools:')),
        isTrue,
      );
      // The corrected plan ran to the end: the write happened.
      expect(result.toolUses.join('\n'), contains('guestWriteDocx'));
      expect(result.toolUses.join('\n'), contains('wrote 1034'));
      // The invented tool was never executed.
      expect(result.toolUses.join('\n'), isNot(contains('Unknown tool')));
    });

    test('a mid-plan listTools call is discovery, not a step attempt',
        () async {
      final (:result, :prompts, :histories) = await runLoop([
        goodPlan,
        '{"tool":"listTools"}',
        readCall,
        writeCall,
        shareCall,
        'Done.',
      ], request: request);
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('Done'));
      // The list reached the model in the history of the round that
      // re-asked the step (the step prompt itself is rebuilt each
      // round, so the list is asserted in history, not in the prompt).
      expect(
        histories.any((h) => h.any((m) =>
            (m['content'] ?? '').contains('Tool listTools result:'))),
        isTrue,
      );
      // Step 1 was done by the real read, not by the listing: no
      // failure line for it, and the read ran.
      expect(result.toolUses.join('\n'), contains('Step 1 done'));
      expect(result.toolUses.join('\n'), contains('guestRead'));
      expect(result.toolUses.join('\n'), isNot(contains('Step 1 failed')));
      expect(result.toolUses.join('\n'), contains('wrote 1034'));
    });

    test('an unknown-tool step failure forces a listTools re-probe',
        () async {
      final (:result, :prompts, histories: _) = await runLoop([
        goodPlan,
        '{"tool":"Word","path":"notes.docx"}',
        '{"tool":"listTools"}',
        readCall,
        writeCall,
        shareCall,
        'Done.',
      ], request: request);
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('Done'));
      // The retry prompt named the hallucination and told the model
      // to list the real tools first.
      expect(
        prompts.any((p) =>
            p.contains('The tool "Word" does not exist') &&
            p.contains('{"tool":"listTools"}')),
        isTrue,
      );
      // The step then completed with the real tool.
      expect(result.toolUses.join('\n'), contains('Step 1 done'));
      expect(result.toolUses.join('\n'), contains('guestRead'));
      expect(result.toolUses.join('\n'), contains('wrote 1034'));
    });
  });

  group('agent card parser accepts plain-text lines', () {
    test('new plain forms parse, old emoji forms still parse', () {
      expect(
        parseAgentCard('Plan (2 steps):\n1. One\n2. Two')?.kind,
        AgentCardKind.plan,
      );
      expect(
        parseAgentCard('📋 Plan (2 steps):\n1. One\n2. Two')?.kind,
        AgentCardKind.plan,
      );
      expect(
        parseAgentCard('Step 1 done: share it.')?.kind,
        AgentCardKind.stepDone,
      );
      expect(
        parseAgentCard('✓ Step 1 done: share it.')?.kind,
        AgentCardKind.stepDone,
      );
      expect(
        parseAgentCard('Step 1 failed: no file.')?.kind,
        AgentCardKind.stepFailed,
      );
      expect(
        parseAgentCard('✗ Step 1 failed: no file.')?.kind,
        AgentCardKind.stepFailed,
      );
      expect(
        parseAgentCard('Step 2 failed — retrying once: Share notes.md')
            ?.kind,
        AgentCardKind.stepRetry,
      );
      expect(
        parseAgentCard('↻ Step 2 failed — retrying once: Share notes.md')
            ?.kind,
        AgentCardKind.stepRetry,
      );
    });
  });
}
