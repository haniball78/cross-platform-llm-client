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
/// every prompt it receives — the leak guard is about which prompts
/// are sent and what the final answer is, so the tests assert on both.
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

  group('plan-JSON leak guard', () {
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
      dir = await Directory.systemTemp.createTemp('plan_leak_guard_test');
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

    test('a malformed 5-step plan mid-run never reaches the user as '
        'raw JSON', () async {
      // Live proof 2026-12-04: the second agent run in the browser
      // device test ended with a 5-step plan JSON as the final
      // answer, zero tools executed — and it garbled the coordinates
      // (6320, 777 instead of 632, 774). The plan has no "goal" and
      // one step has no title, so the strict parser rejects it; the
      // old code then showed it raw. The exact device JSON was not
      // preserved (link died before the hive pull), so this is the
      // described shape, not a verbatim quote.
      const leakedPlan = '{"title": "Click the Learn more link", '
          '"steps": [{"id": 1, "title": "Open example.com", '
          '"doneWhen": "page open", "toolHint": "guestBrowserNavigate"}, '
          '{"id": 2, "title": "Dump the page", '
          '"doneWhen": "elements listed", "toolHint": "guestBrowserDump"}, '
          '{"id": 3, "title": "Click the Learn more link at (6320, 777)", '
          '"doneWhen": "link clicked", "toolHint": "guestBrowserClick"}, '
          '{"id": 4, "doneWhen": "page scrolled", '
          '"toolHint": "guestBrowserScroll"}, '
          '{"id": 5, "title": "Go back", '
          '"doneWhen": "back on example.com", '
          '"toolHint": "guestBrowserBack"}]}';
      final (:result, prompts: _) = await runLoop([
        goodPlan,
        leakedPlan,
      ], request: request);
      // The final answer is the honest note, never the plan JSON.
      expect(result.finalText, contains('did not come out right'));
      expect(result.finalText, isNot(contains('"steps"')));
      expect(result.finalText, isNot(contains('6320')));
      // Zero tools executed: the only tool-use line is the adopted
      // plan's own line — no 'Used tool' line, no step line, and
      // nothing from the leaked plan.
      expect(result.toolUses, hasLength(1));
      expect(result.toolUses.single, startsWith('Plan (3 steps)'));
      expect(result.toolUses.join('\n'), isNot(contains('6320')));
      expect(result.toolUses.join('\n'),
          isNot(contains('Learn more link')));
    });

    test('a plan with "steps" but no "goal" is adopted directly, '
        'with no cut-off retry', () async {
      // Repair (f): a goalless plan with valid steps is a plan with
      // a null goal, like the text path — it is adopted and runs
      // instead of spending its one cut-off retry. The strict parser
      // used to require a goal, so this plan never parsed and the
      // widened cut-off net gave it a retry; now the retry is not
      // needed, and no raw JSON leaks.
      const noGoalPlan = '{"title": "Do the edit", "steps": [{"id": 1, '
          '"title": "Read notes.docx", "doneWhen": "content read", '
          '"toolHint": "guestRead"}]}';
      // NOTE: this request classifies as plain chat here, so there
      // is no tracked task run and the round-1 plan-probe escalation
      // does not run.
      final (:result, :prompts) = await runLoop([
        noGoalPlan,
        'Done.',
      ], request: request);
      // No cut-off retry fired: the plan was adopted directly.
      expect(
        prompts.any((p) => p.contains('was cut off')),
        isFalse,
      );
      // The adopted plan's line is recorded, with its step.
      expect(result.toolUses.join('\n'), contains('Plan (1 step)'));
      expect(result.toolUses.join('\n'), contains('Read notes.docx'));
      // The coherent next reply became the final answer, and no raw
      // JSON leaked.
      expect(result.finalText, 'Done.');
      expect(result.finalText, isNot(contains('"steps"')));
    });

    test('a tool call with a "steps" key is never hijacked into a '
        'plan retry', () async {
      // The widened cut-off net must not eat a real tool call that
      // carries a "steps" key (a confused model echoing plan fields
      // into the call): the call executes and the plan retry never
      // fires. NOTE: a quoted word inside a string value does NOT
      // trigger the net — the raw text holds \"steps\" (backslash
      // before the quote), not the literal "steps" fragment — so
      // the trigger here is the extra key, not the paragraph text.
      const oneStepPlan =
          '{"goal": "Read notes.docx", "steps": [{"id": 1, '
          '"title": "Read notes.docx", "doneWhen": "content read", '
          '"toolHint": "guestRead"}]}';
      const writeCall = '{"tool":"guestWriteDocx","path":"notes.docx",'
          '"title":"T","paragraphs":["Short report."],'
          '"steps":["Read the file","Write the report"]}';
      final (:result, :prompts) = await runLoop([
        oneStepPlan,
        readCall,
        writeCall,
        'Done.',
      ], request: request);
      expect(result.toolUses.join('\n'), contains('wrote 1034'));
      expect(
        prompts.any((p) => p.contains('was cut off')),
        isFalse,
      );
      expect(result.finalText, 'Done.');
    });
  });
}
