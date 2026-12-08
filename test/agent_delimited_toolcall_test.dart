import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_events.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/app_log_service.dart';
import 'package:privatelm/services/guest_docx.dart';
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

  /// The exact live shape (2026-12-03, fresh chat a2b1b954, step 2):
  /// Gemma via LiteRT emits long write calls as
  /// `name{key:<|"|>value<|"|>,...}` with an optional `<tool_call|>`
  /// terminator — no `"tool"` key, no quoted keys. Prose here is a
  /// stand-in for the live paragraphs.
  const liveWrite =
      'guestWriteDocx{path:<|"|>ai_report_3page.docx<|"|>,'
      'title:<|"|>3-Page Report on Artificial Intelligence<|"|>,'
      'paragraphs:[<|"|>Introduction to Artificial Intelligence: '
      'Defining AI, its scope, and why it matters.<|"|>,'
      '<|"|>Key Pillars of AI: Machine Learning, Deep Learning, and '
      'Natural Language Processing (and what {braces} mean here).<|"|>]}'
      '<tool_call|>';

  group('AgentService.parseDelimitedToolCall', () {
    test('normalizes the exact live shape', () {
      final call = AgentService.parseDelimitedToolCall(liveWrite);
      expect(call, isNotNull);
      expect(call!['tool'], 'guestWriteDocx');
      expect(call['path'], 'ai_report_3page.docx');
      expect(call['title'], '3-Page Report on Artificial Intelligence');
      expect(
        call['paragraphs'],
        [
          'Introduction to Artificial Intelligence: Defining AI, its '
              'scope, and why it matters.',
          'Key Pillars of AI: Machine Learning, Deep Learning, and '
              'Natural Language Processing (and what {braces} mean here).',
        ],
      );
    });

    test('parses without the terminator and with trailing text', () {
      const noTerminator =
          'guestWriteDocx{path:<|"|>notes.docx<|"|>,title:<|"|>AI<|"|>,'
          'paragraphs:[<|"|>Short report about AI.<|"|>]}';
      final call = AgentService.parseDelimitedToolCall(noTerminator);
      expect(call, isNotNull);
      expect(call!['tool'], 'guestWriteDocx');
      expect(call['path'], 'notes.docx');
      expect(call['paragraphs'], ['Short report about AI.']);

      final trailing =
          AgentService.parseDelimitedToolCall('$noTerminator\n\nDone.');
      expect(trailing, isNotNull);
      expect(trailing!['path'], 'notes.docx');
    });

    test('finds the call after leading prose or a think block', () {
      final call = AgentService.parseDelimitedToolCall(
        '<think>Writing the report now.</think>\n$liveWrite',
      );
      expect(call, isNotNull);
      expect(call!['tool'], 'guestWriteDocx');
      expect(call['path'], 'ai_report_3page.docx');
    });

    test('null for an unknown tool name', () {
      expect(
        AgentService.parseDelimitedToolCall(
            'unknownTool{path:<|"|>x<|"|>}'),
        isNull,
      );
      // A braced word that is not a tool is skipped, not misnamed.
      expect(
        AgentService.parseDelimitedToolCall(
            'The format {path:<|"|>x<|"|>} is tricky.'),
        isNull,
      );
    });

    test('strips a leading tool_ prefix (live proof 2026-12-08, t25)', () {
      // The exact live reply: Gemma emitted
      // `<|tool_call>call:tool_dumpScreen{}<tool_call|>` and the run
      // logged 'Could not parse a tool call'.
      final call = AgentService.parseDelimitedToolCall(
          '<|tool_call>call:tool_dumpScreen{}<tool_call|>');
      expect(call, {'tool': 'dumpScreen'});
      // With arguments the strip still resolves and the args parse.
      final write = AgentService.parseDelimitedToolCall(
        'tool_guestWrite{path:<|"|>x.txt<|"|>,content:<|"|>hi<|"|>}',
      );
      expect(write, isNotNull);
      expect(write!['tool'], 'guestWrite');
      expect(write['path'], 'x.txt');
      expect(write['content'], 'hi');
      // A prefixed unknown name still does not parse.
      expect(
        AgentService.parseDelimitedToolCall('tool_foo{}'),
        isNull,
      );
    });

    test('values may hold } and , inside their quotes', () {
      final call = AgentService.parseDelimitedToolCall(
        'guestWrite{path:<|"|>a}b,c.docx<|"|>,'
        'content:<|"|>one, two, {three}<|"|>}',
      );
      expect(call, isNotNull);
      expect(call!['path'], 'a}b,c.docx');
      expect(call['content'], 'one, two, {three}');
    });

    test('an empty paragraphs array normalizes to an empty list', () {
      final call = AgentService.parseDelimitedToolCall(
        'guestWriteDocx{path:<|"|>n.docx<|"|>,title:<|"|>T<|"|>,'
        'paragraphs:[]}',
      );
      expect(call, isNotNull);
      expect(call!['paragraphs'], isEmpty);
    });

    test('an empty body is a call with no arguments', () {
      final call =
          AgentService.parseDelimitedToolCall('guestWriteDocx{}');
      expect(call, {'tool': 'guestWriteDocx'});
    });

    test('truncated variants do not normalize', () {
      // Unterminated quoted value.
      expect(
        AgentService.parseDelimitedToolCall(
          'guestWriteDocx{path:<|"|>notes.docx<|"|>,'
          'title:<|"|>AI<|"|>,paragraphs:[<|"|>First paragraph',
        ),
        isNull,
      );
      // Unclosed array and brace.
      expect(
        AgentService.parseDelimitedToolCall(
          'guestWriteDocx{path:<|"|>notes.docx<|"|>,'
          'paragraphs:[<|"|>First paragraph about AI.<|"|>',
        ),
        isNull,
      );
      // Unclosed brace.
      expect(
        AgentService.parseDelimitedToolCall(
          'guestWriteDocx{path:<|"|>notes.docx<|"|>',
        ),
        isNull,
      );
    });

    test('a complete-but-malformed call does not normalize', () {
      // Missing colon after the key: balanced braces, all quotes
      // closed — malformed, not cut off.
      expect(
        AgentService.parseDelimitedToolCall(
          'guestWriteDocx{path <|"|>notes.docx<|"|>,'
          'title:<|"|>AI<|"|>}',
        ),
        isNull,
      );
    });

    test('coordinates arrive as numbers, other args as strings', () {
      final quoted = AgentService.parseDelimitedToolCall(
        'tap{x:<|"|>120<|"|>,y:<|"|>300<|"|>}',
      );
      expect(quoted, isNotNull);
      expect(quoted!['x'], 120);
      expect(quoted['x'], isA<num>());
      expect(quoted['y'], 300);
      final bare = AgentService.parseDelimitedToolCall('tap{x:120,y:300}');
      expect(bare, isNotNull);
      expect(bare!['x'], 120);
      expect(bare['y'], 300);
      // A numeric-looking title stays a string.
      final titled = AgentService.parseDelimitedToolCall(
        'guestWriteDocx{path:<|"|>n.docx<|"|>,title:<|"|>2024<|"|>,'
        'paragraphs:[<|"|>x<|"|>]}',
      );
      expect(titled!['title'], '2024');
      expect(titled['title'], isA<String>());
    });

    test('a delimited read normalizes too', () {
      final call = AgentService.parseDelimitedToolCall(
        'guestRead{path:<|"|>notes.docx<|"|>}',
      );
      expect(call, {'tool': 'guestRead', 'path': 'notes.docx'});
    });
  });

  group('AgentService.looksLikeToolCall', () {
    test('still recognizes the JSON forms', () {
      expect(
        AgentService.looksLikeToolCall(
            '{"tool":"guestRead","path":"x"}'),
        isTrue,
      );
      expect(
        AgentService.looksLikeToolCall('{"action":"tap","x":1,"y":2}'),
        isTrue,
      );
    });

    test('recognizes the delimited form, with and without terminator',
        () {
      expect(AgentService.looksLikeToolCall(liveWrite), isTrue);
      expect(
        AgentService.looksLikeToolCall(
          'guestWriteDocx{path:<|"|>n.docx<|"|>,title:<|"|>T<|"|>}',
        ),
        isTrue,
      );
      expect(
        AgentService.looksLikeToolCall('tap{x:120,y:300}'),
        isTrue,
      );
      // The markers alone are enough.
      expect(AgentService.looksLikeToolCall('done <tool_call|>'), isTrue);
    });

    test('plain prose is not a tool call', () {
      expect(AgentService.looksLikeToolCall('Just answer me.'), isFalse);
      expect(
        AgentService.looksLikeToolCall(
            'Use guestRead to read a file.'),
        isFalse,
      );
    });
  });

  group('AgentService.toolNameFromRaw, delimited form', () {
    test('names the tool in the live shape', () {
      expect(AgentService.toolNameFromRaw(liveWrite), 'guestWriteDocx');
    });

    test('names a delimited read', () {
      expect(
        AgentService.toolNameFromRaw(
            'guestRead{path:<|"|>x<|"|>}'),
        'guestRead',
      );
    });

    test('skips a non-tool word and null when no tool is named', () {
      expect(
        AgentService.toolNameFromRaw(
            'The format {path:<|"|>x<|"|>} is tricky.'),
        isNull,
      );
      expect(AgentService.toolNameFromRaw('Just answer me.'), isNull);
    });
  });

  group('delimited calls run through the loop', () {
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
          List<AgentEvent> events,
          List<String> prompts,
          String logText,
          List<String> writePaths,
          List<String> sharePaths,
        })> runLoop(
      List<String> replies, {
      required String request,
    }) async {
      dir = await Directory.systemTemp.createTemp('delimited_test');
      Hive.init(dir.path);
      final hive = await HiveService().init();
      Get.put(hive);
      final appLog = AppLogService(logDirectory: dir);
      await appLog.init();
      Get.put<AppLogService>(appLog);
      final brain = _RecordingBrain(replies);
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);
      final writePaths = <String>[];
      final sharePaths = <String>[];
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
            writePaths.add('${(call.arguments as Map)['path'] ?? ''}');
            return 'wrote 1190 bytes to /home/agent/notes.docx';
          case 'agentGuestShare':
            sharePaths.add('${(call.arguments as Map)['path'] ?? ''}');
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
        writePaths: writePaths,
        sharePaths: sharePaths,
      );
    }

    const planJson = '{"goal": "Edit notes.docx into a short report then '
        'share it", "steps": [{"id": 1, "title": "Read notes.docx", '
        '"doneWhen": "content read", "toolHint": "guestRead"}, '
        '{"id": 2, "title": "Write the report back to notes.docx", '
        '"doneWhen": "notes.docx written", "toolHint": "guestWriteDocx"}, '
        '{"id": 3, "title": "Share notes.docx", '
        '"doneWhen": "file card shown", "toolHint": "guestShare"}]}';

    const request = 'Edit notes.docx into a short report about AI then '
        'share it with me';

    test('a delimited write executes, rewritten to the edit target',
        () async {
      final out = await runLoop([
        planJson,
        'guestRead{path:<|"|>notes.docx<|"|>}',
        liveWrite,
        '{"tool":"guestShare","path":"notes.docx"}',
        'Done.',
      ], request: request);
      expect(out.result.finalText, contains('Done'));
      // The scripted call named ai_report_3page.docx; the executed
      // write went to notes.docx — the normalized call flows through
      // the same execution-time enforcement as a JSON one.
      expect(out.writePaths, ['/home/agent/notes.docx']);
      expect(
        out.result.toolUses.join('\n'),
        contains('guestWriteDocx "notes.docx"'),
      );
      expect(
        out.result.toolUses.join('\n'),
        isNot(contains('ai_report_3page.docx')),
      );
      expect(out.sharePaths, ['/home/agent/notes.docx']);
      // Nothing was logged as unparseable: the call normalized.
      expect(
        out.events.where((e) => e.text.contains('did not parse')),
        isEmpty,
      );
      expect(out.logText, isNot(contains('did not parse')));
    });

    test('a truncated delimited call logs, retries, then executes',
        () async {
      // Live shape cut off mid-paragraph: unterminated quote,
      // unclosed array and brace.
      const truncated = 'guestWriteDocx{path:<|"|>notes.docx<|"|>,'
          'title:<|"|>AI<|"|>,paragraphs:[<|"|>First paragraph about AI';
      const validWrite = '{"tool":"guestWriteDocx","path":"notes.docx",'
          '"title":"AI","paragraphs":["Short report about AI."]}';
      final out = await runLoop([
        planJson,
        '{"tool":"guestRead","path":"notes.docx"}',
        truncated,
        truncated,
        validWrite,
        '{"tool":"guestShare","path":"notes.docx"}',
        'Done.',
      ], request: request);
      expect(out.result.finalText, contains('Done'));
      // Both unparseable local attempts inside askModel are logged
      // (event + persisted app log) — the widened detection lets the
      // jsonFailure block run for this format at all.
      final unparseable = out.events
          .where((e) => e.text.contains('did not parse'))
          .toList();
      expect(unparseable.length, 2);
      expect(unparseable[0].text, contains('guestWriteDocx'));
      expect('did not parse'.allMatches(out.logText).length, 2);
      // The cut-off net then retried once, and the valid JSON reply
      // executed.
      expect(out.prompts.any((p) => p.contains('cut off')), isTrue);
      expect(out.writePaths, ['/home/agent/notes.docx']);
    });

    test('a malformed-but-complete delimited call logs, never runs',
        () async {
      // Balanced braces, all quotes closed — malformed (missing
      // colon), not cut off: no cut-off retry, no execution.
      const malformed = 'guestWriteDocx{path <|"|>notes.docx<|"|>,'
          'title:<|"|>AI<|"|>}';
      final out = await runLoop([
        planJson,
        '{"tool":"guestRead","path":"notes.docx"}',
        malformed,
        malformed,
      ], request: request);
      // Both askModel attempts logged as unparseable…
      expect(
        out.events.where((e) => e.text.contains('did not parse')).length,
        2,
      );
      // …and the loop logged the parse failure instead of running.
      expect(
        out.events
            .where((e) =>
                e.text.contains('Could not parse a tool call'))
            .length,
        1,
      );
      // No cut-off retry was spent on a complete call.
      expect(out.prompts.any((p) => p.contains('cut off')), isFalse);
      expect(out.writePaths, isEmpty);
      // The raw reply became the final answer (honest, not empty) —
      // never silently swallowed.
      expect(out.result.finalText, contains('guestWriteDocx{'));
    });
  });

  group('AgentService.parseAngleToolCall', () {
    test('call:google:home and call:home both name home', () {
      // The exact live fragment (test #19, fresh-chat control).
      expect(
        AgentService.parseAngleToolCall('<|tool_call>call:google:home'),
        {'tool': 'home'},
      );
      expect(
        AgentService.parseAngleToolCall('call:home'),
        {'tool': 'home'},
      );
      expect(
        AgentService.parseAngleToolCall(
            'Sure — <|tool_call>call:google:home'),
        {'tool': 'home'},
      );
    });

    test('a namespaced guest tool parses to its tail', () {
      expect(
        AgentService.parseAngleToolCall(
            '<|tool_call>call:google:guestRead'),
        {'tool': 'guestRead'},
      );
    });

    test('an unknown tail does not parse', () {
      expect(
        AgentService.parseAngleToolCall('<|tool_call>call:google:fly'),
        isNull,
      );
      expect(
        AgentService.parseAngleToolCall('call:fly'),
        isNull,
      );
    });

    test('strips a leading tool_ prefix', () {
      expect(
        AgentService.parseAngleToolCall('<|tool_call>call:tool_home'),
        {'tool': 'home'},
      );
      expect(
        AgentService.parseAngleToolCall('call:tool_guestRead'),
        {'tool': 'guestRead'},
      );
      // A prefixed unknown tail still does not parse.
      expect(
        AgentService.parseAngleToolCall('<|tool_call>call:tool_fly'),
        isNull,
      );
    });

    test('no call fragment does not parse', () {
      expect(AgentService.parseAngleToolCall('Just answer me.'), isNull);
      // The marker alone names no tool.
      expect(AgentService.parseAngleToolCall('<|tool_call>'), isNull);
    });

    test('a longer word is not a call fragment', () {
      // "recall:" holds "call:" — it must not name a tool.
      expect(
        AgentService.parseAngleToolCall('I recall:home the way.'),
        isNull,
      );
      // The JSON "tool_call" key is the JSON path's job, not the
      // angle parser's: its colon sits after a closing quote.
      expect(
        AgentService.parseAngleToolCall('{"tool_call": "guestRead"}'),
        isNull,
      );
    });
  });

  group('AgentService.looksLikeToolCall, angle form', () {
    test('detects the marker, the bare fragment, and debris', () {
      expect(
        AgentService.looksLikeToolCall('<|tool_call>call:google:home'),
        isTrue,
      );
      expect(AgentService.looksLikeToolCall('call:home'), isTrue);
      expect(
        AgentService.looksLikeToolCall('<|tool_call>call:google:fly'),
        isTrue,
      );
      expect(AgentService.looksLikeToolCall('<|tool_call>'), isTrue);
    });

    test('prose holding "call:" as part of a word is not a call', () {
      expect(
        AgentService.looksLikeToolCall('I recall:home the way.'),
        isFalse,
      );
      expect(
        AgentService.looksLikeToolCall('Use guestRead to read a file.'),
        isFalse,
      );
    });
  });

  group('AgentService.honestFinalText, angle debris', () {
    test('unparseable debris becomes an honest note, never raw', () {
      for (final debris in [
        '<|tool_call>call:google:fly',
        '<|tool_call>',
        'call:fly',
      ]) {
        final note = AgentService.honestFinalText(debris);
        expect(note, contains('did not come out right'));
        expect(note, isNot(contains('<|tool_call>')));
        expect(note, isNot(contains('call:')));
      }
    });

    test('a parseable angle call is not rewritten here', () {
      // It executes as a call before ever reaching the final text;
      // this seam only replaces debris that cannot parse.
      const call = '<|tool_call>call:google:home';
      expect(AgentService.honestFinalText(call), call);
    });
  });

  group('angle-form calls run through the loop', () {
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
          List<AgentEvent> events,
          List<String> prompts,
          String logText,
          List<String> writePaths,
          List<String> sharePaths,
        })> runLoop(
      List<String> replies, {
      required String request,
    }) async {
      dir = await Directory.systemTemp.createTemp('angle_toolcall_test');
      Hive.init(dir.path);
      final hive = await HiveService().init();
      Get.put(hive);
      final appLog = AppLogService(logDirectory: dir);
      await appLog.init();
      Get.put<AppLogService>(appLog);
      final brain = _RecordingBrain(replies);
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);
      final writePaths = <String>[];
      final sharePaths = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        switch (call.method) {
          case 'agentGuestSetupStatus':
            return {'state': 'ready', 'packagesInstalled': true};
          case 'agentAccessibilityEnabled':
            return true;
          case 'agentHome':
            return true;
          case 'agentForegroundPackage':
            // The Phone Bot idle gate fails closed without a
            // foreground answer: the launcher is idle, so home may run.
            return {'package': 'com.android.launcher', 'isLauncher': true};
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
            writePaths.add('${(call.arguments as Map)['path'] ?? ''}');
            return 'wrote 1190 bytes to /home/agent/notes.docx';
          case 'agentGuestShare':
            sharePaths.add('${(call.arguments as Map)['path'] ?? ''}');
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
        writePaths: writePaths,
        sharePaths: sharePaths,
      );
    }

    const planJson = '{"goal": "Edit notes.docx into a short report then '
        'share it", "steps": [{"id": 1, "title": "Read notes.docx", '
        '"doneWhen": "content read", "toolHint": "guestRead"}, '
        '{"id": 2, "title": "Write the report back to notes.docx", '
        '"doneWhen": "notes.docx written", "toolHint": "guestWriteDocx"}, '
        '{"id": 3, "title": "Share notes.docx", '
        '"doneWhen": "file card shown", "toolHint": "guestShare"}]}';

    const request = 'Edit notes.docx into a short report about AI then '
        'share it with me';

    test('the live test #19 fragment executes home', () async {
      const homePlan = '{"goal": "Go to the home screen", "steps": '
          '[{"id": 1, "title": "Go to the home screen", '
          '"doneWhen": "home screen shown", "toolHint": "home"}]}';
      final out = await runLoop([
        homePlan,
        '<|tool_call>call:google:home',
        'Done.',
      ], request: 'Go to the home screen');
      expect(out.result.finalText, contains('Done'));
      expect(out.result.toolUses.join('\n'), contains('went home'));
      // No unparseable logging: the fragment parsed.
      expect(
        out.events.where((e) => e.text.contains('did not parse')),
        isEmpty,
      );
      // No missing-args retry: home needs no arguments.
      expect(
        out.prompts.any((p) => p.contains('missing required')),
        isFalse,
      );
    });

    test('unparseable angle debris ends with an honest note, never '
        'raw', () async {
      const debris = '<|tool_call>call:google:fly';
      final out = await runLoop([
        planJson,
        '{"tool":"guestRead","path":"notes.docx"}',
        debris,
        debris,
      ], request: request);
      // The final answer is the honest note, never the debris.
      expect(out.result.finalText, contains('did not come out right'));
      expect(out.result.finalText, isNot(contains('<|tool_call>')));
      expect(out.result.finalText, isNot(contains('google:fly')));
      // Both unparseable local attempts inside askModel are logged
      // (event + persisted app log), plus the loop's own parse
      // failure — the widened detection lets the failure paths run
      // for this format at all.
      expect(
        out.events.where((e) => e.text.contains('did not parse')).length,
        2,
      );
      expect('did not parse'.allMatches(out.logText).length, 2);
      expect(
        out.events
            .where((e) =>
                e.text.contains('Could not parse a tool call'))
            .length,
        1,
      );
      // No cut-off retry was spent on debris with no brace to close.
      expect(out.prompts.any((p) => p.contains('cut off')), isFalse);
      // Nothing executed after the debris.
      expect(out.writePaths, isEmpty);
      expect(out.sharePaths, isEmpty);
    });

    test('an angle call with missing args gets the invalid-args retry',
        () async {
      const validRead = '{"tool":"guestRead","path":"notes.docx"}';
      final out = await runLoop([
        planJson,
        '<|tool_call>call:guestRead',
        validRead,
        liveWrite,
        '{"tool":"guestShare","path":"notes.docx"}',
        'Done.',
      ], request: request);
      expect(out.result.finalText, contains('Done'));
      // The retry restated the missing field from the registry
      // example — no argument was invented by the harness.
      expect(
        out.prompts.any((p) => p.contains('missing required arguments')),
        isTrue,
      );
      expect(
        out.prompts.any((p) =>
            p.contains('Example: {"tool":"guestRead","path":"notes.md"}')),
        isTrue,
      );
      expect(out.writePaths, ['/home/agent/notes.docx']);
      expect(out.sharePaths, ['/home/agent/notes.docx']);
    });
  });
}
