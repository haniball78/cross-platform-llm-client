import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_events.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/app_log_service.dart';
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

  group('parse scan past a preamble + head logging (test #20)', () {
    late Directory dir;

    Future<
        ({
          ToolLoopResult result,
          List<AgentEvent> events,
          List<String> prompts,
          String logText,
          List<Map<String, dynamic>> taps,
        })> runLoop(
      List<String> replies, {
      required String request,
    }) async {
      dir = await Directory.systemTemp.createTemp('parse_scan_test');
      Hive.init(dir.path);
      final hive = await HiveService().init();
      Get.put(hive);
      final appLog = AppLogService(logDirectory: dir);
      await appLog.init();
      Get.put<AppLogService>(appLog);
      final brain = _RecordingBrain(replies);
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);
      final taps = <Map<String, dynamic>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        switch (call.method) {
          case 'agentGuestSetupStatus':
            return {'state': 'ready', 'packagesInstalled': true};
          case 'agentAccessibilityEnabled':
            return true;
          case 'agentForegroundPackage':
            // The Phone Bot idle gate fails closed without a
            // foreground answer: the launcher is idle, so tap may run.
            return {'package': 'com.android.launcher', 'isLauncher': true};
          case 'agentTap':
            taps.add(Map<String, dynamic>.from(
                call.arguments as Map<Object?, Object?>));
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
      await appLog.flushPending();
      final logFile = File('${dir.path}/app-log.txt');
      final logText =
          await logFile.exists() ? await logFile.readAsString() : '';
      final events = List<AgentEvent>.from(agent.agentEvents);
      final prompts = List<String>.from(brain.prompts);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, null);
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
      return (
        result: result,
        events: events,
        prompts: prompts,
        logText: logText,
        taps: taps,
      );
    }

    const tapPlan = '{"goal": "Tap the Store icon", "steps": [{"id": 1, '
        '"title": "Tap the Store icon at its center", '
        '"doneWhen": "Store app opened", "toolHint": "tap"}]}';
    const request = 'Tap the Store icon';

    test('a tap JSON after a think preamble carrying a JSON object '
        'executes', () async {
      // Live proof 2026-12-07, test #20 attempt 3: the model emitted
      // raw JSON `{"tool":"tap","x":325,"y":196}` as plain text and
      // the tap never executed — the log showed only the tail, so
      // the suspected cause is a `<think>` preamble containing `{`
      // breaking the first-`{` extraction. The old parser returned
      // null after the FIRST balanced object failed the tool check
      // and never scanned further.
      final out = await runLoop([
        tapPlan,
        '<think>{"note": "tap the store icon"}</think>\n'
            '{"tool":"tap","x":325,"y":196}',
        'Done.',
      ], request: request);
      expect(out.result.finalText, contains('Done'));
      expect(out.taps, hasLength(1));
      expect(out.taps.first['x'], 325);
      expect(out.taps.first['y'], 196);
      expect(out.result.toolUses.join('\n'), contains('tapped (325'));
      // Nothing logged as unparseable: the call parsed.
      expect(
        out.events.where((e) => e.text.contains('did not parse')),
        isEmpty,
      );
      expect(out.logText, isNot(contains('Could not parse a tool call')));
    });

    test('a tap JSON after a malformed first object executes', () async {
      // The preamble object is not even valid JSON — the old code
      // returned null on the jsonDecode throw, too.
      final out = await runLoop([
        tapPlan,
        '<think>{not json at all}</think> '
            '{"tool":"tap","x":325,"y":196}',
        'Done.',
      ], request: request);
      expect(out.taps, hasLength(1));
      expect(out.taps.first['x'], 325);
      expect(out.taps.first['y'], 196);
      expect(
        out.events.where((e) => e.text.contains('did not parse')),
        isEmpty,
      );
    });

    test('a tap JSON after an unbalanced preamble brace executes',
        () async {
      // A lone `{` in the preamble can never open a complete call,
      // so it is skipped instead of swallowing the real call.
      final out = await runLoop([
        tapPlan,
        '<think>thinking { about the tap</think> '
            '{"tool":"tap","x":325,"y":196}',
        'Done.',
      ], request: request);
      expect(out.taps, hasLength(1));
      expect(out.taps.first['x'], 325);
      expect(out.taps.first['y'], 196);
    });

    test('an unparseable tool-like reply logs its head, not its tail',
        () async {
      // The reply is long: the head marker sits at the start and
      // the tail marker at the end, so head-logging and tail-logging
      // are distinguishable. The old code logged only the last 200
      // chars (the tail) to the persisted app log.
      //
      // Two bad replies are queued, not one: askModel retries an
      // unparseable local reply once internally, and the loop's
      // 'Could not parse a tool call' branch only fires on the
      // reply askModel hands it back — the second bad one, when no
      // cloud provider is saved.
      const ramble = 'The model rambles here. ';
      const trailing = ' trailing words. ';
      String badReply(String headMarker, String tailMarker) =>
          '$headMarker\n${ramble * 100}\n{"tool": }'
          '${trailing * 20}$tailMarker';
      final first = badReply('HEADMARKER-1-aaaa', 'TAILMARKER-1-zzzz');
      final second = badReply('HEADMARKER-2-bbbb', 'TAILMARKER-2-yyyy');
      expect(first.length, greaterThan(2200));
      expect(second.length, greaterThan(2200));
      final out = await runLoop([
        tapPlan,
        first,
        second,
      ], request: request);
      expect(out.taps, isEmpty);
      // The app log is JSON lines: find the loop's entry and check
      // ITS details, not just the file as a whole (askModel logs
      // the same replies under its own messages).
      final entries = out.logText
          .split('\n')
          .where((l) => l.trim().isNotEmpty)
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .toList();
      final parseEntry = entries.firstWhere(
        (e) => e['m'] == 'Could not parse a tool call',
        orElse: () => <String, dynamic>{},
      );
      expect(parseEntry, isNotEmpty);
      // The persisted log carries the start of the reply — where
      // the cause (preamble, stray object) lives.
      expect(parseEntry['d'], contains('HEADMARKER-2-bbbb'));
      // …and not the tail, which the old code logged instead.
      expect(parseEntry['d'], isNot(contains('TAILMARKER-2-yyyy')));
      // The Inspector event already logged the head; it still does.
      final parseErrors = out.events.where(
          (e) => e.text.contains('Could not parse a tool call'));
      expect(parseErrors, hasLength(1));
      expect(parseErrors.first.details, contains('HEADMARKER-2-bbbb'));
    });
  });
}
