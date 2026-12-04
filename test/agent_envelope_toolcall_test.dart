import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

/// Scripted brain: returns the queued replies in order and records
/// every prompt it was asked, so the prompts the loop builds (the
/// missing-args retry) can be asserted on — not just the final answer.
class _ScriptedBrain extends InferenceService {
  _ScriptedBrain(this.replies);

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

  late Directory dir;
  late List<String> sharedPaths;
  late List<String> shellCommands;
  late List<String> writeBytesPaths;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('envelope_toolcall_test');
    Hive.init(dir.path);
    final hive = await HiveService().init();
    Get.put(hive);
    sharedPaths = [];
    shellCommands = [];
    writeBytesPaths = [];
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
        case 'agentGuestShell':
          shellCommands.add('${(call.arguments as Map)['command'] ?? ''}');
          return 'exit=0\nok';
        case 'agentGuestShare':
          final path = '${(call.arguments as Map)['path'] ?? 'file'}';
          sharedPaths.add(path);
          final name = path.split('/').last;
          return {
            'name': name,
            'phonePath': '/storage/emulated/0/Download/PrivateLM/$name',
            'size': 18,
            'uri': 'content://media/$name',
          };
        case 'agentGuestWriteBytes':
          writeBytesPaths.add('${(call.arguments as Map)['path'] ?? ''}');
          return 'Wrote ${(call.arguments as Map)['path'] ?? ''}';
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, null);
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
  });

  Future<ToolLoopResult> runWith(List<String> replies, String request) async {
    final brain = _ScriptedBrain(replies);
    brain.isModelLoaded.value = true;
    Get.put<InferenceService>(brain);
    final agent = AgentService();
    final result = await agent.runToolLoop(
      history: const [
        {'role': 'user', 'content': 'request'},
      ],
      lastUserText: request,
      systemPrompt: 'sys',
    );
    _capturedPrompts = brain.prompts;
    return result;
  }

  group('AgentService.normalizeToolCall — envelope shape (2026-12-04)',
      () {
    test('the exact 03:10 raw call normalizes to an executable call',
        () {
      const raw = '{"tool":"guestWriteDocx","input": {"file": '
          '"random_info.docx", "content": "Generate a 3-page report '
          'about Artificial Intelligence."}}';
      final decoded = {
        'tool': 'guestWriteDocx',
        'input': {
          'file': 'random_info.docx',
          'content':
              'Generate a 3-page report about Artificial Intelligence.',
        },
      };
      // The raw string decodes to the same map the loop parses.
      expect(raw, contains('"input"'));
      final call = AgentService.normalizeToolCall(decoded);
      expect(call['tool'], 'guestWriteDocx');
      expect(call['path'], 'random_info.docx');
      expect(
          call['paragraphs'],
          ['Generate a 3-page report about Artificial Intelligence.']);
      expect(call.containsKey('input'), isFalse);
      expect(AgentService.missingToolArgs(call), isNull);
    });

    test('input/args/arguments/parameters envelopes unwrap for '
        'guestShell', () {
      for (final key in ['input', 'args', 'arguments', 'parameters']) {
        final call = AgentService.normalizeToolCall({
          'tool': 'guestShell',
          key: {'command': 'echo hi'},
        });
        expect(call['command'], 'echo hi', reason: key);
        expect(call.containsKey(key), isFalse, reason: key);
        expect(AgentService.missingToolArgs(call), isNull);
      }
    });

    test('input envelope unwraps for guestShare, file aliases to path',
        () {
      final call = AgentService.normalizeToolCall({
        'tool': 'guestShare',
        'input': {'file': 'notes.md'},
      });
      expect(call['path'], 'notes.md');
      expect(AgentService.missingToolArgs(call), isNull);
    });

    test('envelope wins on conflict', () {
      final call = AgentService.normalizeToolCall({
        'tool': 'guestShell',
        'command': 'echo top-level',
        'input': {'command': 'echo nested-wins'},
      });
      expect(call['command'], 'echo nested-wins');
    });

    test('flat form passes through unchanged (regression)', () {
      final call = AgentService.normalizeToolCall({
        'tool': 'guestShell',
        'command': 'ls -la',
        'timeout': 30,
      });
      expect(call, {'tool': 'guestShell', 'command': 'ls -la', 'timeout': 30});
    });

    test('tool_name form normalizes too', () {
      final call = AgentService.normalizeToolCall({
        'tool_name': 'guestShare',
        'input': {'file': 'notes.md'},
      });
      expect(call['tool_name'], 'guestShare');
      expect(call['path'], 'notes.md');
    });
  });

  group('AgentService.normalizeToolCall — generic arg-name aliases', () {
    test('guestRead file aliases to path', () {
      final call = AgentService.normalizeToolCall(
          {'tool': 'guestRead', 'file': 'notes.md'});
      expect(call['path'], 'notes.md');
      expect(AgentService.missingToolArgs(call), isNull);
    });

    test('guestWrite file aliases to path, content kept', () {
      final call = AgentService.normalizeToolCall(
          {'tool': 'guestWrite', 'file': 'x.md', 'content': 'hi'});
      expect(call['path'], 'x.md');
      expect(call['content'], 'hi');
      expect(AgentService.missingToolArgs(call), isNull);
    });

    test('file never overrides an existing path', () {
      final call = AgentService.normalizeToolCall({
        'tool': 'guestRead',
        'path': 'real.md',
        'file': 'other.md',
      });
      expect(call['path'], 'real.md');
    });

    test('guestWriteDocx content becomes paragraphs only when title '
        'and paragraphs are both absent', () {
      final call = AgentService.normalizeToolCall({
        'tool': 'guestWriteDocx',
        'path': 'report.docx',
        'content': 'The report text.',
      });
      expect(call['paragraphs'], ['The report text.']);
      expect(AgentService.missingToolArgs(call), isNull);
    });

    test('guestWriteDocx content does not overwrite a title', () {
      final call = AgentService.normalizeToolCall({
        'tool': 'guestWriteDocx',
        'path': 'report.docx',
        'title': 'My title',
        'content': 'The report text.',
      });
      expect(call.containsKey('paragraphs'), isFalse);
      expect(call['title'], 'My title');
      expect(AgentService.missingToolArgs(call), isNull);
    });

    test('guestWriteDocx content does not overwrite paragraphs', () {
      final call = AgentService.normalizeToolCall({
        'tool': 'guestWriteDocx',
        'path': 'report.docx',
        'paragraphs': ['First.'],
        'content': 'The report text.',
      });
      expect(call['paragraphs'], ['First.']);
    });

    test('content alias applies to guestWriteDocx only', () {
      // guestShell has no content arg: the key rides along
      // untouched, never rewritten into paragraphs.
      final call = AgentService.normalizeToolCall({
        'tool': 'guestShell',
        'command': 'echo hi',
        'content': 'ignored',
      });
      expect(call.containsKey('paragraphs'), isFalse);
      expect(call['content'], 'ignored');
    });
  });

  group('end to end through runToolLoop', () {
    test('the exact 03:10 envelope call writes the docx', () async {
      const rawCall = '{"tool":"guestWriteDocx","input": {"file": '
          '"random_info.docx", "content": "Generate a 3-page report '
          'about Artificial Intelligence."}}';
      final result = await runWith(
        [rawCall, 'Done — wrote the report.'],
        'Generate a 3-page report about Artificial Intelligence in '
            'random_info.docx',
      );
      expect(result.hitLimit, isFalse);
      expect(writeBytesPaths, ['/home/agent/random_info.docx']);
      expect(result.toolUses.join('\n'), contains('guestWriteDocx'));
      expect(result.finalText, contains('Done'));
    });

    test('guestShare input envelope shares the file', () async {
      final result = await runWith(
        [
          '{"tool":"guestShare","input":{"file":"notes.md"}}',
          'Done — shared notes.md.',
        ],
        'Share notes.md in the chat',
      );
      expect(sharedPaths, ['/home/agent/notes.md']);
      expect(result.toolUses.join('\n'), contains('guestShare'));
      expect(result.finalText, contains('Done'));
    });

    test('guestShell args envelope runs the command', () async {
      final result = await runWith(
        [
          '{"tool":"guestShell","args":{"command":"echo hi"}}',
          'Done — ran the shell.',
        ],
        'Run echo hi',
      );
      expect(shellCommands, ['echo hi']);
      expect(result.toolUses.join('\n'), contains('guestShell'));
      expect(result.finalText, contains('Done'));
    });

    test('missing-args retry prompt carries the registry example',
        () async {
      final result = await runWith(
        [
          // No title or paragraphs: the missing-args guard fires
          // and the loop retries once with the registry example.
          '{"tool":"guestWriteDocx","path":"report.docx"}',
          '{"tool":"guestWriteDocx","path":"report.docx",'
              '"title":"T","paragraphs":["p"]}',
          'Done — wrote the report.',
        ],
        'Write report.docx',
      );
      expect(result.hitLimit, isFalse);
      expect(writeBytesPaths, ['/home/agent/report.docx']);
      expect(result.finalText, contains('Done'));
      final retryPrompt = _capturedPrompts.firstWhere(
        (p) => p.contains('missing required arguments'),
        orElse: () => '',
      );
      expect(retryPrompt, isNotEmpty);
      // The exact registry example for guestWriteDocx, with its
      // real arg names — not a hand-written prompt.
      expect(
          retryPrompt,
          contains(
              '{"tool":"guestWriteDocx","path":"report.docx","title":"..."'
              ',"paragraphs":["...","..."]}'));
    });
  });
}

List<String> _capturedPrompts = [];
