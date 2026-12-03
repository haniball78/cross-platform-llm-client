import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_plan.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/guest_docx.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

/// Scripted brain that returns the queued replies in order and records
/// every prompt it receives — the cut-off net is about which prompts
/// are sent, so the tests assert on them as well as on the outcome.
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

  group('step reply budget', () {
    test('a write tool call fits: 1024 tokens, not 320', () {
      // Live proof 2026-12-03: a guestWriteDocx JSON with its
      // paragraphs was cut off mid-paragraph at 320 tokens.
      expect(AgentService.stepReplyMaxTokens, 1024);
    });
  });

  group('AgentService.editedFileFrom', () {
    test('the live edit message names its file', () {
      expect(
        AgentService.editedFileFrom(
            'Edit random_info.docx into a 3 page report about AI then '
            'share it with me'),
        'random_info.docx',
      );
    });

    test('a plain edit names its file, with or without a path', () {
      expect(AgentService.editedFileFrom('Edit notes.md'), 'notes.md');
      expect(
        AgentService.editedFileFrom(
            'Please update /home/agent/report.docx with the new numbers'),
        '/home/agent/report.docx',
      );
      expect(
        AgentService.editedFileFrom('Turn notes.md into a summary'),
        'notes.md',
      );
      expect(
        AgentService.editedFileFrom('Change notes.md'),
        'notes.md',
      );
    });

    test('no edit verb means no edit target', () {
      expect(
        AgentService.editedFileFrom('share random_info.docx with me'),
        isNull,
      );
      expect(
        AgentService.editedFileFrom('Create notes.md with the list'),
        isNull,
      );
      expect(AgentService.editedFileFrom('Read notes.md'), isNull);
    });

    test('no file, or more than one file, means no target', () {
      expect(AgentService.editedFileFrom('Edit the report'), isNull);
      expect(
        AgentService.editedFileFrom(
            'Edit notes.md and save it as final.md'),
        isNull,
      );
      // A version number is not a file.
      expect(AgentService.editedFileFrom('Edit v1.2 of the doc'), isNull);
    });
  });

  group('AgentService.rewritePlanEditPaths', () {
    AgentPlan livePlan() => AgentPlan([
          AgentPlanStep('Read the content of `random_info.docx` to '
              'understand the existing structure and content.'),
          AgentPlanStep('Generate the content for a 3-page report '
              'about AI.'),
          AgentPlanStep(
              'Write the new content into a new Word document, '
              'perhaps named `ai_report_3page.docx`, or modify the '
              'existing one if preferred (I will aim to create a new '
              'one for clarity).'),
          AgentPlanStep('Share the newly created report using '
              '`guestShare`.'),
        ]);

    const liveRequest = 'Edit random_info.docx into a 3 page report '
        'about AI then share it with me';

    test('the live plan rewrites its write step to the original file',
        () {
      final plan = livePlan();
      final rewritten =
          AgentService.rewritePlanEditPaths(plan, liveRequest);
      expect(rewritten, 1);
      expect(plan.steps[2].text, contains('random_info.docx'));
      expect(plan.steps[2].text, isNot(contains('ai_report_3page.docx')));
      // The read and share steps are untouched.
      expect(plan.steps[0].text, contains('random_info.docx'));
      expect(plan.steps[3].text, contains('guestShare'));
    });

    test('a step already targeting the file is untouched', () {
      final plan = AgentPlan([
        AgentPlanStep('Write the report back to notes.md',
            toolHint: 'guestWriteDocx'),
      ]);
      expect(
        AgentService.rewritePlanEditPaths(plan, 'Edit notes.md'),
        0,
      );
      expect(plan.steps[0].text, 'Write the report back to notes.md');
    });

    test('a non-write step naming another file is untouched', () {
      final plan = AgentPlan([
        AgentPlanStep('Read ai_report.docx', toolHint: 'guestRead'),
      ]);
      expect(
        AgentService.rewritePlanEditPaths(plan, liveRequest),
        0,
      );
      expect(plan.steps[0].text, 'Read ai_report.docx');
    });

    test('a tool-hinted write step is rewritten even without a verb',
        () {
      final plan = AgentPlan([
        AgentPlanStep('Produce the document at out.docx',
            toolHint: 'guestWriteDocx'),
      ]);
      expect(
        AgentService.rewritePlanEditPaths(plan, liveRequest),
        1,
      );
      expect(plan.steps[0].text, contains('random_info.docx'));
    });

    test('no edit verb, or two files, means no rewrite', () {
      final plan = livePlan();
      expect(
        AgentService.rewritePlanEditPaths(
            plan, 'Share random_info.docx with me'),
        0,
      );
      expect(
        AgentService.rewritePlanEditPaths(
            plan, 'Edit notes.md and save it as final.md'),
        0,
      );
      expect(plan.steps[2].text, contains('ai_report_3page.docx'));
    });
  });

  group('cut-off tool-call safety net', () {
    late Directory dir;

    // A real minimal .docx for the read step: the read goes through
    // the byte path (_guestReadDocx), so the mock returns real docx
    // bytes and the loop sees real extracted text.
    String readBytesBase64() => base64Encode(
          GuestDocx.buildDocxBytes(
            title: 'Random Document',
            paragraphs: ['Fact one'],
          ),
        );

    Future<({ToolLoopResult result, List<String> prompts})> runLoop(
      List<String> replies, {
      required String request,
    }) async {
      dir = await Directory.systemTemp.createTemp('step_cutoff_test');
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
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, null);
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
      return (result: result, prompts: prompts);
    }

    const planJson = '{"goal": "Edit notes.docx into a short report then '
        'share it", "steps": [{"id": 1, "title": "Read notes.docx", '
        '"doneWhen": "content read", "toolHint": "guestRead"}, '
        '{"id": 2, "title": "Write the report back to notes.docx", '
        '"doneWhen": "notes.docx written", "toolHint": "guestWriteDocx"}, '
        '{"id": 3, "title": "Share notes.docx", '
        '"doneWhen": "file card shown", "toolHint": "guestShare"}]}';

    // The live 2026-12-03 fragment: a guestWriteDocx JSON cut off
    // mid-paragraph — unclosed string, unbalanced brace, unparseable.
    const truncatedWrite = '{"tool":"guestWriteDocx","path":"notes.docx",'
        '"title":"Artificial Intelligence: A Comprehensive Overview",'
        '"paragraphs":["Artificial Intelligence (AI) has evolved from a '
        'speculative concept in the mid-20th century to a transformative '
        'technology that permeates nearly every aspect of modern life. '
        'Early milestones such as the Logic Theorist (1956) and the '
        'development of perceptrons laid the groundwork for later '
        'breakthroughs, while the resurgence of neural networks in the '
        '2010s, powered by massive datasets and GPU acceleration, has unlocked';

    const validWrite = '{"tool":"guestWriteDocx","path":"notes.docx",'
        '"title":"AI","paragraphs":["Short report about AI."]}';

    const request = 'Edit notes.docx into a short report about AI then '
        'share it with me';

    test('a cut-off write is retried once and the file is written',
        () async {
      final (:result, :prompts) = await runLoop([
        planJson,
        '{"tool":"guestRead","path":"notes.docx"}',
        truncatedWrite,
        truncatedWrite,
        validWrite,
        '{"tool":"guestShare","path":"notes.docx"}',
        'Done.',
      ], request: request);
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('Done'));
      // The write step ran: the tool line is in the run.
      expect(
        result.toolUses.join('\n'),
        contains('guestWriteDocx'),
      );
      // The fragment itself never reaches the user: the final
      // answer is the coherent reply, not raw JSON.
      expect(result.finalText, isNot(contains('guestWriteDocx')));
      expect(result.finalText, isNot(contains('{"tool"')));
      // The net sent one extra prompt asking for the complete call,
      // shorter — probe, step 1, step 2, step-2 retry, net retry,
      // step 3, plan-done.
      expect(prompts.length, 7);
      expect(prompts.any((p) => p.contains('cut off')), isTrue);
    });

    test('cut off twice ends with an honest note, never raw JSON',
        () async {
      final (:result, :prompts) = await runLoop([
        planJson,
        '{"tool":"guestRead","path":"notes.docx"}',
        truncatedWrite,
        truncatedWrite,
        truncatedWrite,
        truncatedWrite,
      ], request: request);
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('cut off twice'));
      expect(result.finalText, isNot(contains('guestWriteDocx')));
      expect(result.finalText, isNot(contains('{"tool"')));
      // The fragment never appears in the visible tool lines either.
      expect(result.toolUses.join('\n'), isNot(contains('has unlocked')));
      // The write never ran.
      expect(result.toolUses.join('\n'), isNot(contains('wrote 1034')));
      expect(prompts.length, 6);
    });

    test('a complete but malformed call gets no cut-off retry', () async {
      final (:result, :prompts) = await runLoop([
        planJson,
        '{"tool":"guestRead","path":"notes.docx"}',
        '{"tool": 123}',
        'Done.',
      ], request: request);
      // Balanced braces, wrong shape: not cut off, so the loop
      // falls back to text exactly as before — no extra net prompt.
      expect(result.finalText, 'Done.');
      expect(prompts.length, 4);
    });
  });
}
