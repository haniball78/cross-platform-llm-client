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
/// It also records the budgeted history each call received, so the
/// slim-packet test can prove the retry sent less than the first
/// attempt.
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
    histories.add(
        List<Map<String, String>>.from(conversationHistory ?? const []));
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

    Future<
        ({
          ToolLoopResult result,
          List<String> prompts,
          List<List<Map<String, String>>> histories,
        })> runLoop(
      List<String> replies, {
      required String request,
      List<Map<String, String>>? history,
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
        history: history ??
            const [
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
      final (:result, :prompts, histories: _) = await runLoop([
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
      final (:result, :prompts, histories: _) = await runLoop([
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
      final (:result, :prompts, histories: _) = await runLoop([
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

    test('the cut-off retry sends a slim packet, not the full history',
        () async {
      // Live proof test #19 attempt 4: the tap-step reply was cut
      // off twice, and each retry re-sent the full packet — so it
      // was cut off the same way. The retry only needs the last
      // turn and the last tool result to re-emit the complete call.
      final history = <Map<String, String>>[
        for (var i = 0; i < 8; i++)
          {
            'role': i.isEven ? 'user' : 'assistant',
            'content': 'filler turn $i',
          },
        {
          'role': 'user',
          'content': 'Tool dumpScreen result:\n${'x' * 3000}',
        },
        {'role': 'user', 'content': 'Edit notes.docx'},
      ];
      final (:result, :prompts, :histories) = await runLoop([
        planJson,
        '{"tool":"guestRead","path":"notes.docx"}',
        truncatedWrite,
        truncatedWrite,
        validWrite,
        '{"tool":"guestShare","path":"notes.docx"}',
        'Done.',
      ], request: request, history: history);
      expect(result.finalText, contains('Done'));
      expect(prompts.length, 7);
      // The first attempt sent the full budget: 8 turns, including
      // the 3000-char tool result untruncated.
      expect(histories.first.length, 8);
      final firstChars = histories.first.fold<int>(
          0, (sum, t) => sum + (t['content'] ?? '').length);
      expect(firstChars, greaterThan(3000));
      // The cut-off retry — the one prompt asking for the complete
      // call — sent the slim packet: 2 turns, far fewer chars.
      final retryIndex =
          prompts.indexWhere((p) => p.contains('cut off'));
      expect(retryIndex, greaterThanOrEqualTo(0));
      expect(histories[retryIndex].length, 2);
      final retryChars = histories[retryIndex].fold<int>(
          0, (sum, t) => sum + (t['content'] ?? '').length);
      expect(retryChars, lessThan(firstChars));
      expect(retryChars, lessThan(500));
    });

  group('text claim is not a done step', () {
    // Live proof 2026-12-07 00:32: in a running plan (step 1 =
    // brightness 50) the model answered 'Step 1 done: Set screen
    // brightness to 50' with no `Tool call:` line, the brightness
    // stayed 53, and the run ended as if done. A text claim must
    // never end a running plan: one reminder, then an honest note
    // naming the open step.
    const claim = '✓ Step 1 done: Read notes.docx';

    test('a text claim gets one reminder, then an honest note',
        () async {
      final (:result, :prompts, histories: _) = await runLoop([
        planJson,
        claim,
        'I already read it, it is done.',
      ], request: request);
      expect(result.hitLimit, isFalse);
      // The final answer names the open step — never the claim.
      expect(result.finalText, contains('still open'));
      expect(result.finalText, contains('Read notes.docx'));
      expect(result.finalText, isNot(contains('✓ Step 1 done')));
      // The step never ran: no done line, no tool at all.
      expect(result.toolUses.join('\n'), isNot(contains('Step 1 done:')));
      expect(result.toolUses.join('\n'), isNot(contains('guestRead')));
      // Probe, claim round, one reminder — and only one.
      expect(prompts.length, 3);
      expect(
        prompts.where((p) => p.contains('still open')).length,
        1,
      );
      expect(
        prompts.any((p) => p.contains('a text claim does not complete')),
        isTrue,
      );
    });

    test('a valid tool call after the reminder runs the step',
        () async {
      final (:result, :prompts, histories: _) = await runLoop([
        planJson,
        claim,
        '{"tool":"guestRead","path":"notes.docx"}',
        validWrite,
        '{"tool":"guestShare","path":"notes.docx"}',
        'Done.',
      ], request: request);
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('Done'));
      // The reminder ran, then the whole plan executed.
      expect(prompts.any((p) => p.contains('still open')), isTrue);
      expect(result.toolUses.join('\n'), contains('guestRead'));
      expect(result.toolUses.join('\n'), contains('guestWriteDocx'));
      expect(result.toolUses.join('\n'), contains('guestShare'));
      expect(result.toolUses.join('\n'), contains('Step 1 done:'));
      // Probe, claim round, reminder, step 2, step 3, plan-done.
      expect(prompts.length, 6);
    });

    test('chat mode: plain text stays the final answer', () async {
      final (:result, :prompts, histories: _) = await runLoop(
        ['It is 10:30, no plan needed.'],
        request: 'What time is it?',
      );
      expect(result.hitLimit, isFalse);
      expect(result.finalText, 'It is 10:30, no plan needed.');
      // No plan, no reminder: one prompt, the answer itself.
      expect(prompts.length, 1);
      expect(prompts.any((p) => p.contains('still open')), isFalse);
    });
  });

  group('AgentService.claimsStepDone', () {
    AgentPlan twoStepPlan() => AgentPlan([
          AgentPlanStep('Read notes.docx'),
          AgentPlanStep('Write the report back to notes.docx'),
        ]);

    test('the live claim shape is a claim', () {
      expect(
        AgentService.claimsStepDone(
            '✓ Step 1 done: Read notes.docx', twoStepPlan()),
        isTrue,
      );
      expect(
        AgentService.claimsStepDone(
            'Step 2 is done now', twoStepPlan()),
        isTrue,
      );
    });

    test('a generic final answer is not a claim', () {
      expect(AgentService.claimsStepDone('Done.', twoStepPlan()), isFalse);
      expect(
        AgentService.claimsStepDone(
            'I set the brightness', twoStepPlan()),
        isFalse,
      );
    });

    test('naming the open step text with done is a claim', () {
      expect(
        AgentService.claimsStepDone(
            'Done — Read notes.docx is finished', twoStepPlan()),
        isTrue,
      );
    });

    test('a think tag musing about a step is not a claim', () {
      expect(
        AgentService.claimsStepDone(
            '<think>Step 1 done? I should check.</think>Working on it.',
            twoStepPlan()),
        isFalse,
      );
    });
  });
  });
}
