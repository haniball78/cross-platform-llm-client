import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/tool_registry.dart';
import 'package:privatelm/utils/file_marker.dart';

/// Scripted brain that returns the queued replies in order and records
/// every prompt it receives — the prompts are what the retention fix
/// is about, so the tests assert on them, not only on the final text.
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

  group('AgentService.appendFileMarkers', () {
    const line = 'Used tool [local]: guestShare "notes.md" → '
        'Shared notes.md (18 B) → /storage/emulated/0/Download/PrivateLM/notes.md';

    test('a share result carries its marker into the stored line', () {
      const raw = 'Shared notes.md (18 B) → '
          '/storage/emulated/0/Download/PrivateLM/notes.md\n'
          '[FILE:notes.md|18|/storage/emulated/0/Download/PrivateLM/notes.md|content://media/notes.md|- apples - bread]';
      final stored = AgentService.appendFileMarkers(line, raw);
      final files = parseFileMarkers(stored);
      expect(files.length, 1);
      expect(files.first.name, 'notes.md');
      expect(files.first.path,
          '/storage/emulated/0/Download/PrivateLM/notes.md');
      // The marker strips from the displayed text: the visible line
      // stays one short line, the card renders from the marker.
      expect(stripFileMarkers(stored), line);
    });

    test('a result without a marker is unchanged', () {
      const raw = 'wrote 18 bytes to /home/agent/notes.md';
      expect(AgentService.appendFileMarkers(line, raw), line);
    });

    test('two markers are both carried', () {
      const raw = 'Shared both files\n'
          '[FILE:a.md|1|/storage/emulated/0/Download/PrivateLM/a.md||]\n'
          '[FILE:b.md|2|/storage/emulated/0/Download/PrivateLM/b.md||]';
      final stored = AgentService.appendFileMarkers(line, raw);
      expect(parseFileMarkers(stored).length, 2);
    });
  });

  group('edit-same-file is code, not prompt (2026-12-03)', () {
    test('the rule is nowhere in the load-time prompt', () {
      final prompt = AgentService.agentSystemPrompt('sys');
      expect(
        prompt,
        isNot(contains('write the new content back')),
      );
      expect(prompt, isNot(contains('How to work:')));
      // The prompt carries no tool definitions at all any more —
      // the write tools live saved in the registry, and the
      // enforcement is rewritePlanEditPaths +
      // rewriteWriteCallPath, covered by their own tests.
      expect(prompt, isNot(contains('"tool":"guestWriteDocx"')));
      expect(
        ToolRegistry.byName('guestWriteDocx')?.requiredArgs,
        ['path'],
      );
    });
  });

  group('read retention in plan mode', () {
    late Directory dir;
    var guestReadReply = '# Notes\nRandom Document\nFact one\n';

    Future<({ToolLoopResult result, List<String> prompts})> runEditLoop(
      List<String> replies, {
      required String request,
    }) async {
      dir = await Directory.systemTemp.createTemp('edit_retention_test');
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
          case 'agentGuestWrite':
            return 'wrote 21 bytes to /home/agent/notes.md';
          case 'agentGuestRead':
            return guestReadReply;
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
          {'role': 'user', 'content': 'Edit notes.md'},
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

    const editReplies = [
      // Round 1 (plan probe): read, write back, share.
      '{"goal": "Edit notes.md into a short report then share it", '
          '"steps": [{"id": 1, "title": "Read notes.md", '
          '"doneWhen": "content read", "toolHint": "guestRead"}, '
          '{"id": 2, "title": "Write the report back to notes.md", '
          '"doneWhen": "notes.md written", "toolHint": "guestWrite"}, '
          '{"id": 3, "title": "Share notes.md", '
          '"doneWhen": "file card shown", "toolHint": "guestShare"}]}',
      // Plan step 1.
      '{"tool":"guestRead","path":"notes.md"}',
      // Plan step 2.
      '{"tool":"guestWrite","path":"notes.md",'
          '"content":"Report: Random Document\\nFact one\\n"}',
      // Plan step 3.
      '{"tool":"guestShare","path":"notes.md"}',
      // Plan-done prompt: plain-text final answer.
      'Done — edited notes.md and shared it.',
    ];

    test('the read content survives to the write and share steps', () async {
      final (:result, :prompts) =
          await runEditLoop(editReplies, request: 'Edit notes.md into a '
              'short report about AI then share it with me');
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('Done'));
      // The step-2 prompt (the write) and the step-3 prompt (the
      // share) both carry the content read in step 1 — live proof
      // 2026-12-03: without this the model said "I don't have the
      // actual content from Step 1" and wrote a new file instead.
      final step2 = prompts.firstWhere((p) => p.contains('Step 2 of'));
      final step3 = prompts.firstWhere((p) => p.contains('Step 3 of'));
      expect(step2, contains('Random Document'));
      expect(step3, contains('Random Document'));
      // The step-1 prompt itself has nothing read yet.
      final step1 = prompts.firstWhere((p) => p.contains('Step 1 of'));
      expect(step1, isNot(contains('Random Document')));
    });

    test('the share step stores the file marker for the card', () async {
      final (:result, :prompts) =
          await runEditLoop(editReplies, request: 'Edit notes.md into a '
              'short report about AI then share it with me');
      expect(result.hitLimit, isFalse);
      final uses = result.toolUses.join('\n');
      final files = parseFileMarkers(uses);
      expect(files.length, 1);
      expect(files.first.name, 'notes.md');
      expect(files.first.path,
          '/storage/emulated/0/Download/PrivateLM/notes.md');
      // The marker strips from the displayed text, so the chat shows
      // the short tool line plus the card, never the raw marker.
      expect(stripFileMarkers(uses), isNot(contains('[FILE:')));
      expect(prompts, isNotEmpty);
    });

    test('a plan with no read keeps no retained content', () async {
      const replies = [
        '{"goal": "Write notes.md then share it", "steps": [{"id": 1, '
            '"title": "Write notes.md", "doneWhen": "written", '
            '"toolHint": "guestWrite"}, {"id": 2, "title": "Share notes.md", '
            '"doneWhen": "shared", "toolHint": "guestShare"}]}',
        '{"tool":"guestWrite","path":"notes.md","content":"hello\\n"}',
        '{"tool":"guestShare","path":"notes.md"}',
        'Done.',
      ];
      final (:result, :prompts) = await runEditLoop(replies,
          request: 'Write notes.md then share it');
      expect(result.hitLimit, isFalse);
      expect(
          prompts.any((p) => p.contains('Previously read content')), isFalse);
    });

    test('a failed read retains nothing', () async {
      guestReadReply = 'guestRead failed: not found';
      const replies = [
        '{"goal": "Read notes.md", "steps": [{"id": 1, '
            '"title": "Read notes.md", "doneWhen": "content read", '
            '"toolHint": "guestRead"}]}',
        '{"tool":"guestRead","path":"notes.md"}',
        '{"tool":"guestRead","path":"notes.md"}',
        'Could not read notes.md.',
      ];
      final (:result, :prompts) = await runEditLoop(replies,
          request: 'Read notes.md');
      expect(result.hitLimit, isFalse);
      expect(
          prompts.any((p) => p.contains('Previously read content')), isFalse);
      guestReadReply = '# Notes\nRandom Document\nFact one\n';
    });
  });
}
