import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_memory_service.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/tool_availability.dart';

/// Recording brain: returns the queued replies in order and records
/// every prompt, system prompt and history it was asked with, so the
/// load-time contract can be asserted on — the system prompt must be
/// byte-identical on every call of a run, and carry no per-run data.
class _RecordingBrain extends InferenceService {
  _RecordingBrain(this.replies);

  final List<String> replies;
  final prompts = <String>[];
  final systemPrompts = <String>[];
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
    systemPrompts.add(systemPrompt ?? '');
    histories.add(
        List<Map<String, String>>.from(conversationHistory ?? const []));
    if (_next >= replies.length) return 'Done.';
    return replies[_next++];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  late Directory dir;
  late List<String> sharedPaths;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('loadtime_prompt_test');
    Hive.init(dir.path);
    final hive = await HiveService().init();
    Get.put(hive);
    sharedPaths = [];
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

  Future<({ToolLoopResult result, _RecordingBrain brain})> runWith(
    List<String> replies,
    String request, {
    List<String> memoryFacts = const [],
  }) async {
    if (memoryFacts.isNotEmpty) {
      final memory = AgentMemoryService();
      Get.put(memory);
      for (final fact in memoryFacts) {
        await memory.remember(fact);
      }
    }
    final brain = _RecordingBrain(replies);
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
    return (result: result, brain: brain);
  }

  group('load-time system prompt (2026-12-03)', () {
    test('the system prompt is identical on every call of a run',
        () async {
      const plan =
          '{"goal": "Share the notes", "steps": [{"id": 1, "title": '
          '"Share notes.md", "doneWhen": "file shared", '
          '"toolHint": "guestShare"}]}';
      final (:result, :brain) = await runWith(
        [
          plan,
          '{"tool":"guestShare","path":"notes.md"}',
          'Done — shared notes.md.',
        ],
        'Share notes.md in the chat',
      );
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('Done'));
      expect(sharedPaths, ['/home/agent/notes.md']);
      // Three model calls (probe, step, final) — one frozen prompt.
      expect(brain.systemPrompts.length, 3);
      expect(
        brain.systemPrompts.toSet(),
        hasLength(1),
        reason: 'every call must carry the same system prompt string',
      );
      expect(
        brain.systemPrompts.first,
        AgentService.agentSystemPrompt('sys'),
      );
    });

    test('memory facts never enter the system prompt', () async {
      const plan =
          '{"goal": "Share the notes", "steps": [{"id": 1, "title": '
          '"Share notes.md", "doneWhen": "file shared", '
          '"toolHint": "guestShare"}]}';
      final (:result, :brain) = await runWith(
        [
          plan,
          '{"tool":"guestShare","path":"notes.md"}',
          'Done — shared notes.md.',
        ],
        'Share notes.md in the chat',
        memoryFacts: ['the user likes tea'],
      );
      expect(result.hitLimit, isFalse);
      // The fact is nowhere in any system prompt sent.
      for (final system in brain.systemPrompts) {
        expect(system, isNot(contains('likes tea')));
        expect(system, isNot(contains('What you remember')));
      }
      // It rides in the run-context turn, once, in the history.
      final firstHistory = brain.histories.first;
      final contextTurns = firstHistory.where(
        (t) => (t['content'] ?? '').startsWith('Run context'),
      );
      expect(contextTurns, hasLength(1));
      expect(contextTurns.first['content'], contains('likes tea'));
      // And the system prompt never carries the turn itself.
      for (final system in brain.systemPrompts) {
        expect(system, isNot(contains('Run context')));
      }
    });

    test('no steering sentences are sent in the system prompt', () async {
      const plan =
          '{"goal": "Share the notes", "steps": [{"id": 1, "title": '
          '"Share notes.md", "doneWhen": "file shared", '
          '"toolHint": "guestShare"}]}';
      final (:result, :brain) = await runWith(
        [
          plan,
          '{"tool":"guestShare","path":"notes.md"}',
          'Done — shared notes.md.',
        ],
        'Share notes.md in the chat',
      );
      expect(result.hitLimit, isFalse);
      for (final system in brain.systemPrompts) {
        expect(system, isNot(contains('How to work:')));
        expect(system, isNot(contains('What you can do:')));
        expect(system, isNot(contains('Choose the tool for the job')));
        expect(system, isNot(contains('Do not repeat')));
        expect(system, isNot(contains('write the new content back')));
        expect(system, isNot(contains('never say a step is done')));
        expect(system, isNot(contains('Tap only on coordinates')));
      }
    });

    test('the plan probe is a trigger, the format lives at load time',
        () async {
      const plan =
          '{"goal": "Share the notes", "steps": [{"id": 1, "title": '
          '"Share notes.md", "doneWhen": "file shared", '
          '"toolHint": "guestShare"}]}';
      final (:result, :brain) = await runWith(
        [
          plan,
          '{"tool":"guestShare","path":"notes.md"}',
          'Done — shared notes.md.',
        ],
        'Share notes.md in the chat',
      );
      expect(result.hitLimit, isFalse);
      // The round-1 probe asks for a plan but never re-states the
      // JSON shape.
      expect(brain.prompts.first, contains('short plan as JSON'));
      expect(brain.prompts.first, isNot(contains('"doneWhen"')));
      expect(brain.prompts.first, isNot(contains('PLAN:\n1.')));
      // The shape is in the frozen system prompt instead.
      expect(brain.systemPrompts.first, contains('"doneWhen"'));
      expect(brain.systemPrompts.first, contains('PLAN:\n1.'));
    });

    test('frozen prompt size: pointer only, no per-run bulk', () {
      // Measured 2026-12-03: the old per-call system prompt was
      // 4,821 chars (base + full tools suffix, all tools on, 3
      // memory facts, 200-char summary). The frozen prompt now
      // carries only the base + the tools pointer + the plan
      // format — measured 678 chars with base 'sys'; the full
      // definitions (4,544 chars of suffix) live saved in the
      // registry and arrive only on a listTools call (2,912 chars
      // unfiltered, 1,376 filtered to 'file').
      // 2026-12-04: +149 chars for the one browser line ("never say
      // the browser is unavailable when they are listed") — 827.
      final frozen = AgentService.agentSystemPrompt('sys');
      // ignore: avoid_print
      print('frozen system prompt chars: ${frozen.length}');
      final turn = AgentService.runContextTurn(
        availability: const ToolAvailability(),
        facts: ['fact one', 'fact two', 'fact three'],
        sessionSummary: 'x' * 200,
      )!;
      // ignore: avoid_print
      print('run-context turn chars: ${turn.length}');
      expect(frozen.length, lessThan(1000));
      expect(frozen, contains('{"tool":"listTools"}'));
      expect(frozen, isNot(contains('"tool":"guestWriteDocx"')));
      expect(frozen, contains('Plans — if a request needs more than one'));
      expect(
        frozen,
        contains('never say the browser is unavailable when they are listed'),
      );
    });
  });
}
