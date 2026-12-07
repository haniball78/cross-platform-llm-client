import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

/// Scripted brain that returns the queued replies in order and records
/// every prompt it receives.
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

  group('screen dump retention (test #20 attempt 1)', () {
    late Directory dir;

    /// The fake screen: two items with bounds. The bounds string
    /// '[100,150,300,200]' is the marker the assertions track — it
    /// appears in no step title, only in the dump itself.
    const screenDump =
        '[100,150,300,200] Text: "Photos" clickable\n'
        '[400,150,600,200] Text: "Settings" clickable';

    Future<
        ({
          ToolLoopResult result,
          List<String> prompts,
          List<Map<String, dynamic>> taps,
          List<String> clicks,
        })> runLoop(
      List<String> replies, {
      required String request,
      String dumpText = screenDump,
    }) async {
      dir = await Directory.systemTemp.createTemp('screen_dump_test');
      Hive.init(dir.path);
      final hive = await HiveService().init();
      Get.put(hive);
      final brain = _RecordingBrain(replies);
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);
      final taps = <Map<String, dynamic>>[];
      final clicks = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        switch (call.method) {
          case 'agentGuestSetupStatus':
            return {'state': 'ready', 'packagesInstalled': true};
          case 'agentAccessibilityEnabled':
            return true;
          case 'agentForegroundPackage':
            // The Phone Bot idle gate fails closed without a
            // foreground answer: the launcher is idle, so tap and
            // clickText may run.
            return {'package': 'com.android.launcher', 'isLauncher': true};
          case 'agentDumpScreen':
            return dumpText;
          case 'agentTap':
            taps.add(Map<String, dynamic>.from(
                call.arguments as Map<Object?, Object?>));
            return true;
          case 'agentClickText':
            clicks.add('${(call.arguments as Map)['text'] ?? ''}');
            return true;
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
      final agent = AgentService();
      final result = await agent.runToolLoop(
        history: [
          {'role': 'user', 'content': request},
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
      return (
        result: result,
        prompts: prompts,
        taps: taps,
        clicks: clicks,
      );
    }

    test('the dump survives the one-round collapse into the next step',
        () async {
      // Live proof 2026-12-07, test #20 attempt 1: home ✓, dump ✓,
      // clickText with no args → ERROR, then "I need the text from
      // the screen dump" — the dump had already collapsed to its
      // first line "Screen:" by AgentPlan.summarizeResult, so
      // recovery was structurally impossible. The middle step here
      // (wirelessStatus) is the stand-in for any step whose result
      // triggers the collapse: after it runs, the raw dump is gone
      // from history, and only the retained copy can still feed
      // the click step.
      const plan = '{"goal": "Dump the screen then click Photos", '
          '"steps": [{"id": 1, "title": "Dump the screen", '
          '"doneWhen": "screen dumped", "toolHint": "dumpScreen"}, '
          '{"id": 2, "title": "Check wireless status", '
          '"doneWhen": "status shown", "toolHint": "wirelessStatus"}, '
          '{"id": 3, "title": "Click the Photos item", '
          '"doneWhen": "Photos clicked", "toolHint": "clickText"}]}';
      final out = await runLoop([
        plan,
        '{"tool":"dumpScreen"}',
        '{"tool":"wirelessStatus"}',
        '{"tool":"clickText","text":"Photos"}',
        'Done.',
      ], request: 'Dump the screen then click Photos');
      expect(out.result.finalText, contains('Done'));
      // The click step's prompt still carries the dump — bounds and
      // exact text — even though the raw result collapsed to
      // "Screen:" in history two rounds earlier.
      final step3Prompt =
          out.prompts.firstWhere((p) => p.contains('Step 3 of 3'));
      expect(step3Prompt, contains('Previously dumped screen'));
      expect(step3Prompt, contains('[100,150,300,200]'));
      expect(step3Prompt, contains('Photos'));
      // And the click really executed with the exact dump text.
      expect(out.clicks, ['Photos']);
      expect(out.result.toolUses.join('\n'), contains('clicked "Photos"'));
    });

    test('a successful tap clears the retained dump', () async {
      // The tap changes the screen, so the old coordinates must not
      // reach the next step: it re-dumps instead of clicking stale
      // bounds.
      const plan = '{"goal": "Dump, tap Photos, then click Settings", '
          '"steps": [{"id": 1, "title": "Dump the screen", '
          '"doneWhen": "screen dumped", "toolHint": "dumpScreen"}, '
          '{"id": 2, "title": "Tap the Photos icon center", '
          '"doneWhen": "Photos tapped", "toolHint": "tap"}, '
          '{"id": 3, "title": "Click the Settings item", '
          '"doneWhen": "Settings clicked", "toolHint": "clickText"}]}';
      final out = await runLoop([
        plan,
        '{"tool":"dumpScreen"}',
        '{"tool":"tap","x":200,"y":175}',
        '{"tool":"clickText","text":"Settings"}',
        'Done.',
      ], request: 'Dump, tap Photos, then click Settings');
      expect(out.taps, hasLength(1));
      expect(out.taps.first['x'], 200);
      expect(out.taps.first['y'], 175);
      // The tap step's prompt still had the dump (retention fed it);
      // the click step's prompt must not — the tap cleared it.
      final step2Prompt =
          out.prompts.firstWhere((p) => p.contains('Step 2 of 3'));
      expect(step2Prompt, contains('[100,150,300,200]'));
      final step3Prompt =
          out.prompts.firstWhere((p) => p.contains('Step 3 of 3'));
      expect(step3Prompt, isNot(contains('[100,150,300,200]')));
      expect(step3Prompt, isNot(contains('Previously dumped screen')));
      expect(out.clicks, ['Settings']);
    });

    test('an empty dump is never retained', () async {
      const plan = '{"goal": "Dump the screen then check status", '
          '"steps": [{"id": 1, "title": "Dump the screen", '
          '"doneWhen": "screen dumped", "toolHint": "dumpScreen"}, '
          '{"id": 2, "title": "Check wireless status", '
          '"doneWhen": "status shown", "toolHint": "wirelessStatus"}]}';
      final out = await runLoop([
        plan,
        '{"tool":"dumpScreen"}',
        '{"tool":"wirelessStatus"}',
        'Done.',
      ], request: 'Dump the screen then check status', dumpText: '');
      final step2Prompt =
          out.prompts.firstWhere((p) => p.contains('Step 2 of 2'));
      expect(step2Prompt, isNot(contains('Previously dumped screen')));
    });
  });
}
