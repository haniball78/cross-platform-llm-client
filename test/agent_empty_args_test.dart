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
/// every prompt it receives — the empty-args retry is about which
/// prompts are sent, so the tests assert on them as well as on the
/// outcome.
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

  group('AgentService.missingToolArgs', () {
    test('an empty path is missing, a filled one is not', () {
      expect(
        AgentService.missingToolArgs(
            {'tool': 'guestWriteDocx', 'path': ''}),
        contains('path'),
      );
      expect(
        AgentService.missingToolArgs(
            {'tool': 'guestWriteDocx', 'path': '  '}),
        contains('path'),
      );
      expect(
        AgentService.missingToolArgs({
          'tool': 'guestWriteDocx',
          'path': 'notes.docx',
          'title': 'AI',
          'paragraphs': ['Short report.'],
        }),
        isNull,
      );
    });

    test('a docx with no title and no paragraphs is missing content',
        () {
      expect(
        AgentService.missingToolArgs(
            {'tool': 'guestWriteDocx', 'path': 'notes.docx'}),
        contains('title or paragraphs'),
      );
      expect(
        AgentService.missingToolArgs({
          'tool': 'guestWriteDocx',
          'path': 'notes.docx',
          'title': '',
          'paragraphs': ['  ', ''],
        }),
        contains('title or paragraphs'),
      );
      // A title alone is a document.
      expect(
        AgentService.missingToolArgs({
          'tool': 'guestWriteDocx',
          'path': 'notes.docx',
          'title': 'AI',
        }),
        isNull,
      );
    });

    test('guestWrite needs a path and content', () {
      expect(
        AgentService.missingToolArgs(
            {'tool': 'guestWrite', 'path': 'notes.md', 'content': ''}),
        contains('content'),
      );
      expect(
        AgentService.missingToolArgs(
            {'tool': 'guestWrite', 'path': '', 'content': 'x'}),
        contains('path'),
      );
      expect(
        AgentService.missingToolArgs({
          'tool': 'guestWrite',
          'path': 'notes.md',
          'content': 'hello',
        }),
        isNull,
      );
    });

    test('a click built from dumped coordinates passes; a selector '
        'call does not', () {
      // Live proof 2026-12-04: the agent emitted a selector-based
      // guestBrowserClick with no x/y and the validator rejected it
      // ("missing required arguments"). A call carrying the dump's
      // click point passes validation.
      expect(
        AgentService.missingToolArgs(
            {'tool': 'guestBrowserClick', 'x': 70, 'y': 29}),
        isNull,
      );
      expect(
        AgentService.missingToolArgs({
          'tool': 'guestBrowserClick',
          'url': 'example.com',
          'selector': 'Learn more link',
        }),
        contains('x (a screen coordinate, a number)'),
      );
    });

    test('path, command, url and query tools', () {
      expect(
        AgentService.missingToolArgs({'tool': 'guestRead', 'path': ''}),
        contains('path'),
      );
      expect(
        AgentService.missingToolArgs(
            {'tool': 'guestRead', 'path': 'notes.md'}),
        isNull,
      );
      expect(
        AgentService.missingToolArgs({'tool': 'guestShare', 'path': ''}),
        contains('path'),
      );
      expect(
        AgentService.missingToolArgs(
            {'tool': 'guestShell', 'command': '   '}),
        contains('command'),
      );
      expect(
        AgentService.missingToolArgs(
            {'tool': 'guestShell', 'command': 'ls'}),
        isNull,
      );
      expect(
        AgentService.missingToolArgs(
            {'tool': 'guestDownload', 'url': 'https://x/y', 'path': ''}),
        contains('path'),
      );
      expect(
        AgentService.missingToolArgs(
            {'tool': 'guestDownload', 'url': '', 'path': 'y.bin'}),
        contains('url'),
      );
      expect(
        AgentService.missingToolArgs(
            {'tool': 'guestSearch', 'query': ''}),
        contains('query'),
      );
    });

    test('coordinates: 0 is a valid coordinate', () {
      expect(
        AgentService.missingToolArgs({'tool': 'tap', 'x': 10}),
        contains('y'),
      );
      expect(
        AgentService.missingToolArgs(
            {'tool': 'tap', 'x': 0, 'y': 0}),
        isNull,
      );
    });

    test('an unknown tool has no known requirements', () {
      expect(
        AgentService.missingToolArgs({'tool': 'dumpScreen'}),
        isNull,
      );
      expect(
        AgentService.missingToolArgs({'tool': 'mystery', 'path': ''}),
        isNull,
      );
    });

    test('the path hint names the file the user asked to edit', () {
      expect(
        AgentService.missingToolArgs(
          {'tool': 'guestRead', 'path': ''},
          exampleFile: 'notes.docx',
        ),
        contains('e.g. notes.docx'),
      );
    });
  });

  group('AgentService.honestFinalText', () {
    test('a think-only reply becomes an honest note', () {
      expect(
        AgentService.honestFinalText(
            '<think>Let me summarize what was done</think>'),
        contains('could not finish'),
      );
      expect(
        AgentService.honestFinalText(
            '<think>Let me summarize what was done'),
        contains('could not finish'),
      );
      expect(
        AgentService.honestFinalText('   '),
        contains('could not finish'),
      );
      expect(
        AgentService.honestFinalText(
            '<think>Let me summarize what was done</think>'),
        isNot(contains('<think>')),
      );
    });

    test('a real answer comes back unchanged', () {
      const answer = 'I created the report and shared it with you.';
      expect(AgentService.honestFinalText(answer), answer);
      const withThink =
          '<think>Draft the summary.</think>Done — the file is shared.';
      expect(AgentService.honestFinalText(withThink), withThink);
    });
  });

  group('AgentService.isIdenticalFailedReplan', () {
    AgentPlan planWith(List<String> texts,
        {List<AgentPlanStepStatus>? statuses}) {
      final steps = texts.map(AgentPlanStep.new).toList();
      for (var i = 0; i < steps.length; i++) {
        steps[i].status =
            statuses?[i] ?? AgentPlanStepStatus.failed;
      }
      return AgentPlan(steps);
    }

    test('identical failed steps are a re-plan', () {
      expect(
        AgentService.isIdenticalFailedReplan(
          planWith(['Write the report', 'Share the report']),
          planWith(['Write the report', 'Share the report']),
        ),
        isTrue,
      );
    });

    test('file names are normalized out of the comparison', () {
      // Live proof 2026-12-03: the enforcement rewrote the first
      // plan's write step to random_info.docx, while the re-planned
      // one still named ai_report_3page.docx — same work.
      expect(
        AgentService.isIdenticalFailedReplan(
          planWith(['Write the content back into random_info.docx']),
          planWith(
              ['Write the content back into ai_report_3page.docx']),
        ),
        isTrue,
      );
    });

    test('different steps, a done step, or an unfinished plan are not',
        () {
      expect(
        AgentService.isIdenticalFailedReplan(
          planWith(['Write the report']),
          planWith(['Write the summary']),
        ),
        isFalse,
      );
      expect(
        AgentService.isIdenticalFailedReplan(
          planWith(
            ['Write the report', 'Share the report'],
            statuses: [
              AgentPlanStepStatus.done,
              AgentPlanStepStatus.failed,
            ],
          ),
          planWith(['Write the report', 'Share the report']),
        ),
        isFalse,
      );
      expect(
        AgentService.isIdenticalFailedReplan(
          planWith(['Write the report'], statuses: [
            AgentPlanStepStatus.doing,
          ]),
          planWith(['Write the report']),
        ),
        isFalse,
      );
      expect(
        AgentService.isIdenticalFailedReplan(
          planWith(['Write the report']),
          planWith(['Write the report', 'Share the report']),
        ),
        isFalse,
      );
    });
  });

  group('empty-argument tool calls', () {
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
      dir = await Directory.systemTemp.createTemp('empty_args_test');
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

    // The write step names no file at all — the live 2026-12-03
    // failure mode: the model then had to guess the "path" argument
    // and emitted an empty one.
    const planJson = '{"goal": "Edit notes.docx into a short report then '
        'share it", "steps": [{"id": 1, "title": "Read notes.docx", '
        '"doneWhen": "content read", "toolHint": "guestRead"}, '
        '{"id": 2, "title": "Write the content for the report", '
        '"doneWhen": "notes.docx written", "toolHint": "guestWriteDocx"}, '
        '{"id": 3, "title": "Share notes.docx", '
        '"doneWhen": "file card shown", "toolHint": "guestShare"}]}';

    const emptyWrite = '{"tool":"guestWriteDocx","path":"","title":"AI",'
        '"paragraphs":["Short report about AI."]}';
    const validWrite = '{"tool":"guestWriteDocx","path":"notes.docx",'
        '"title":"AI","paragraphs":["Short report about AI."]}';

    const request = 'Edit notes.docx into a short report about AI then '
        'share it with me';

    // A request naming TWO files has no single edit target, so the
    // path fill cannot apply: the missing-args retry is the recovery
    // path there (2026-12-04, fix cycle #2).
    const requestTwoFiles =
        'Edit notes.docx and final.docx into short reports then share '
        'them with me';

    test('an empty path is filled from the edit target and the file '
        'is written (2026-12-04)', () async {
      // Behaviour change, fix cycle #2: an empty path in a
      // single-file edit plan is no longer a missing argument — the
      // fill (fillMissingPathFromEditTarget) completes it from the
      // edit target BEFORE validation, so the write executes on the
      // first attempt and no retry is ever sent. The missing-args
      // retry with the registry example is the fallback only when
      // there is no single-file target; that case is covered by the
      // multi-file test in agent_toolcall_shape_test.dart.
      final (:result, :prompts) = await runLoop([
        planJson,
        '{"tool":"guestRead","path":"notes.docx"}',
        emptyWrite,
        '{"tool":"guestShare","path":"notes.docx"}',
        'Done.',
      ], request: request);
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('Done'));
      // The write step ran on the filled path, on the first attempt:
      // the tool line names notes.docx, the write succeeded.
      expect(result.toolUses.join('\n'), contains('guestWriteDocx'));
      expect(result.toolUses.join('\n'),
          contains('guestWriteDocx "notes.docx"'));
      expect(result.toolUses.join('\n'), contains('wrote 1034'));
      // No missing-args retry was ever sent, and no step retry
      // either: the fill completed the call before validation.
      expect(
        prompts.any((p) => p.contains('missing required arguments')),
        isFalse,
      );
      expect(result.toolUses.join('\n'), isNot(contains('retrying')));
      // The step prompt no longer names the target file: that
      // sentence was a prompt duplicate of the code rule, removed
      // 2026-12-03 (architecture cycle). The enforcement lives in
      // code — the fill above, and rewriteWriteCallPath at execution
      // time — and the write still lands on notes.docx, proven by
      // 'wrote 1034'.
      expect(
        prompts.any((p) => p.contains(
            'The file for this step is "notes.docx"')),
        isFalse,
      );
      // Probe, step 1, step 2, step 3, plan-done.
      expect(prompts.length, 5);
    });

    test('still empty after the retry: the step fails honestly, the '
        'doomed call never runs', () async {
      // Two-file request on purpose: with no single edit target the
      // fill cannot apply, so the empty path is still a missing
      // argument and the retry path is exercised (2026-12-04).
      final (:result, :prompts) = await runLoop([
        planJson,
        '{"tool":"guestRead","path":"notes.docx"}',
        emptyWrite,
        emptyWrite,
        'Done.',
      ], request: requestTwoFiles);
      expect(result.hitLimit, isFalse);
      expect(result.finalText, 'Done.');
      // The write never executed: no write success in the run.
      expect(result.toolUses.join('\n'), isNot(contains('wrote 1034')));
      // The parse-level retry prompt was sent exactly once, with the
      // required field restated.
      expect(
        prompts
            .where((p) =>
                p.contains('Your tool call was missing required arguments'))
            .length,
        1,
      );
      // The step machinery retried with the failure summary, which
      // names the required field — the model gets told again.
      expect(
        prompts.any((p) =>
            p.contains('the last attempt failed') &&
            p.contains('missing required arguments') &&
            p.contains('path (the file name')),
        isTrue,
      );
      expect(result.toolUses.join('\n'), contains('retrying'));
      // Probe, step 1, step 2, invalid-args retry, step-2 retry.
      expect(prompts.length, 5);
    });

    test('a think-only final reply ends with an honest note', () async {
      final (:result, :prompts) = await runLoop([
        planJson,
        '{"tool":"guestRead","path":"notes.docx"}',
        validWrite,
        '{"tool":"guestShare","path":"notes.docx"}',
        '<think>Let me summarize what was done for the user, step by '
            'step, starting with the read',
      ], request: request);
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('could not finish'));
      expect(result.finalText, isNot(contains('<think>')));
      expect(prompts.length, 5);
    });

    test('an identical failed plan is refused, not re-run', () async {
      const oneStepPlan =
          '{"goal": "Write a short report", "steps": [{"id": 1, '
          '"title": "Write the report", "doneWhen": "report written", '
          '"toolHint": "guestWriteDocx"}]}';
      // Two-file request on purpose: with no single edit target the
      // fill cannot apply, so the empty-path writes actually fail and
      // the plan ends all-failed (2026-12-04).
      final (:result, :prompts) = await runLoop([
        oneStepPlan,
        emptyWrite,
        emptyWrite,
        emptyWrite,
        oneStepPlan,
      ], request: requestTwoFiles);
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('tried these steps already'));
      expect(result.finalText, isNot(contains('{"goal"')));
      // The plan was adopted once, never again.
      expect(
        'Plan ('.allMatches(result.toolUses.join('\n')).length,
        1,
      );
      // The write never executed.
      expect(result.toolUses.join('\n'), isNot(contains('wrote 1034')));
      // Probe, step 1, invalid-args retry, step-1 retry, plan-done.
      expect(prompts.length, 5);
    });
  });
}
