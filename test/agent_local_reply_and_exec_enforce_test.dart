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

  group('AgentService.toolNameFromRaw', () {
    // The live 2026-12-03 fragment: a guestWriteDocx JSON cut off
    // mid-paragraph — unclosed string, unbalanced brace.
    const truncatedWrite = '{"tool":"guestWriteDocx","path":"notes.docx",'
        '"title":"Artificial Intelligence: A Comprehensive Overview",'
        '"paragraphs":["Artificial Intelligence (AI) has evolved from a '
        'speculative concept in the mid-20th century to a transformative '
        'technology that permeates nearly every aspect of modern life. '
        'Early milestones such as the Logic Theorist (1956) and the '
        'development of perceptrons laid the groundwork for later '
        'breakthroughs, while the resurgence of neural networks in the '
        '2010s, powered by massive datasets and GPU acceleration, has unlocked';

    test('names the tool in a truncated write call', () {
      expect(AgentService.toolNameFromRaw(truncatedWrite),
          'guestWriteDocx');
    });

    test('names the tool in the action and tool_name forms', () {
      expect(
        AgentService.toolNameFromRaw('{"action":"guestRead","path":"x"}'),
        'guestRead',
      );
      expect(
        AgentService.toolNameFromRaw(
            '{"tool_name":"guestShare","tool_args":{"path":"x"}}'),
        'guestShare',
      );
    });

    test('null when the reply names no tool', () {
      expect(AgentService.toolNameFromRaw('Just answer me.'), isNull);
      expect(AgentService.toolNameFromRaw('{"tool":""}'), isNull);
      expect(AgentService.toolNameFromRaw('{"tool": 123}'), isNull);
    });
  });

  group('AgentService.rewriteWriteCallPath', () {
    Map<String, dynamic> writeCall(String path) => {
          'tool': 'guestWriteDocx',
          'path': path,
          'title': 'AI',
          'paragraphs': ['Short report about AI.'],
        };

    test('a write naming another file is rewritten to the edit target',
        () {
      final call = writeCall('ai_report.docx');
      expect(
        AgentService.rewriteWriteCallPath(call, 'random_info.docx'),
        isTrue,
      );
      expect(call['path'], 'random_info.docx');
    });

    test('a plain guestWrite is rewritten too', () {
      final call = {
        'tool': 'guestWrite',
        'path': 'draft.txt',
        'content': 'hi',
      };
      expect(
        AgentService.rewriteWriteCallPath(call, 'notes.md'),
        isTrue,
      );
      expect(call['path'], 'notes.md');
    });

    test('a call already naming the target is untouched', () {
      final call = writeCall('random_info.docx');
      expect(
        AgentService.rewriteWriteCallPath(call, 'random_info.docx'),
        isFalse,
      );
      expect(call['path'], 'random_info.docx');
    });

    test('a full guest path is compared by file name', () {
      final call = writeCall('/home/agent/ai_report.docx');
      expect(
        AgentService.rewriteWriteCallPath(call, 'random_info.docx'),
        isTrue,
      );
      expect(call['path'], 'random_info.docx');
      // And a full path naming the target is untouched.
      final already = writeCall('/home/agent/random_info.docx');
      expect(
        AgentService.rewriteWriteCallPath(already, 'random_info.docx'),
        isFalse,
      );
    });

    test('a full-path target is written back whole', () {
      final call = writeCall('ai_report.docx');
      expect(
        AgentService.rewriteWriteCallPath(
            call, '/home/agent/random_info.docx'),
        isTrue,
      );
      expect(call['path'], '/home/agent/random_info.docx');
    });

    test('no edit target rewrites nothing', () {
      final call = writeCall('ai_report.docx');
      expect(AgentService.rewriteWriteCallPath(call, null), isFalse);
      expect(AgentService.rewriteWriteCallPath(call, ''), isFalse);
      expect(call['path'], 'ai_report.docx');
    });

    test('guestShare is never rewritten', () {
      final call = {'tool': 'guestShare', 'path': 'other.docx'};
      expect(
        AgentService.rewriteWriteCallPath(call, 'random_info.docx'),
        isFalse,
      );
      expect(call['path'], 'other.docx');
    });

    test('guestRead is never rewritten', () {
      final call = {'tool': 'guestRead', 'path': 'other.docx'};
      expect(
        AgentService.rewriteWriteCallPath(call, 'random_info.docx'),
        isFalse,
      );
      expect(call['path'], 'other.docx');
    });

    test('a call with no (or an empty) path is left alone', () {
      final noPath = {'tool': 'guestWriteDocx', 'title': 'AI'};
      expect(
        AgentService.rewriteWriteCallPath(noPath, 'random_info.docx'),
        isFalse,
      );
      expect(noPath.containsKey('path'), isFalse);
      final emptyPath = writeCall('');
      expect(
        AgentService.rewriteWriteCallPath(emptyPath, 'random_info.docx'),
        isFalse,
      );
      expect(emptyPath['path'], '');
    });
  });

  group('unparseable local replies are logged + execution enforcement',
      () {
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
          String logText,
          List<String> writePaths,
          List<String> sharePaths,
        })> runLoop(
      List<String> replies, {
      required String request,
    }) async {
      dir = await Directory.systemTemp.createTemp('local_reply_test');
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
            writePaths
                .add('${(call.arguments as Map)['path'] ?? ''}');
            return 'wrote 1034 bytes to /home/agent/notes.docx';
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
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, null);
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
      return (
        result: result,
        events: events,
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

    const writeOtherFile = '{"tool":"guestWriteDocx",'
        '"path":"ai_report.docx","title":"AI",'
        '"paragraphs":["Short report about AI."]}';

    const request = 'Edit notes.docx into a short report about AI then '
        'share it with me';

    test('both unparseable local attempts are logged, capped, named',
        () async {
      final out = await runLoop([
        planJson,
        '{"tool":"guestRead","path":"notes.docx"}',
        truncatedWrite,
        truncatedWrite,
        validWrite,
        '{"tool":"guestShare","path":"notes.docx"}',
        'Done.',
      ], request: request);
      final events = out.events;
      final logText = out.logText;
      expect(out.result.finalText, contains('Done'));
      // Both attempts inside askModel: the first local reply and
      // the internal retry. The loop never sees them, so this is
      // the only record of the raw text.
      final unparseable = events
          .where((e) => e.text.contains('did not parse'))
          .toList();
      expect(unparseable.length, 2);
      expect(unparseable[0].text, contains('guestWriteDocx'));
      expect(unparseable[0].text, contains('first local reply'));
      expect(unparseable[1].text, contains('local retry'));
      // The capped raw reply is the event evidence: tool name and
      // first arguments, including the cut-off point.
      for (final e in unparseable) {
        expect(e.details, contains('guestWriteDocx'));
        expect(e.details, contains('has unlocked'));
        expect(e.details!.length,
            lessThanOrEqualTo(AgentService.rawReplyLogMaxChars + 1));
      }
      // And the same raw reply is in the persisted app log — the
      // record a retest reads from the device.
      expect('did not parse'.allMatches(logText).length, 2);
      expect(logText, contains('guestWriteDocx'));
      expect(logText, contains('has unlocked'));
    });

    test('a clean reply logs nothing extra', () async {
      final out = await runLoop([
        planJson,
        '{"tool":"guestRead","path":"notes.docx"}',
        validWrite,
        '{"tool":"guestShare","path":"notes.docx"}',
        'Done.',
      ], request: request);
      final events = out.events;
      final logText = out.logText;
      expect(out.result.finalText, contains('Done'));
      expect(
        events.where((e) => e.text.contains('did not parse')),
        isEmpty,
      );
      expect(logText, isNot(contains('did not parse')));
    });

    test('a write naming another file executes against the edit target',
        () async {
      final out = await runLoop([
        planJson,
        '{"tool":"guestRead","path":"notes.docx"}',
        writeOtherFile,
        '{"tool":"guestShare","path":"notes.docx"}',
        'Done.',
      ], request: request);
      final writePaths = out.writePaths;
      final sharePaths = out.sharePaths;
      expect(out.result.finalText, contains('Done'));
      // The scripted call named ai_report.docx; the executed write
      // went to notes.docx (normalized to the guest home).
      expect(writePaths, ['/home/agent/notes.docx']);
      // The visible tool line shows the corrected path too.
      expect(
        out.result.toolUses.join('\n'),
        contains('guestWriteDocx "notes.docx"'),
      );
      expect(
        out.result.toolUses.join('\n'),
        isNot(contains('ai_report.docx')),
      );
      expect(sharePaths, ['/home/agent/notes.docx']);
    });

    test('a share naming another file is never rewritten', () async {
      final out = await runLoop([
        planJson,
        '{"tool":"guestRead","path":"notes.docx"}',
        validWrite,
        '{"tool":"guestShare","path":"other.docx"}',
        'Done.',
      ], request: request);
      final writePaths = out.writePaths;
      final sharePaths = out.sharePaths;
      expect(out.result.finalText, contains('Done'));
      expect(writePaths, ['/home/agent/notes.docx']);
      // The share went to the file the model named, untouched.
      expect(sharePaths, ['/home/agent/other.docx']);
      expect(
        out.result.toolUses.join('\n'),
        contains('guestShare "other.docx"'),
      );
    });

    test('no edit target rewrites nothing at execution time', () async {
      final out = await runLoop([
        planJson,
        '{"tool":"guestRead","path":"notes.docx"}',
        writeOtherFile,
        '{"tool":"guestShare","path":"notes.docx"}',
        'Done.',
      ], request: 'Share notes.docx with me');
      final writePaths = out.writePaths;
      expect(out.result.finalText, contains('Done'));
      // 'Share …' has no edit verb, so no target: the write went
      // to the file the model named.
      expect(writePaths, ['/home/agent/ai_report.docx']);
    });
  });
}
