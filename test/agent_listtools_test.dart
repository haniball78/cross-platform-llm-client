import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/tool_availability.dart';

/// Recording brain (same harness as agent_loadtime_prompt_test):
/// returns the queued replies in order and records every prompt,
/// system prompt and history it was asked with.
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
    dir = await Directory.systemTemp.createTemp('listtools_test');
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
    String request,
  ) async {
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

  bool listReached(_RecordingBrain brain) => brain.histories.any(
        (history) => history.any(
          (t) => (t['content'] ?? '')
              .contains('Phone tools you can use right now'),
        ),
      );

  group('listTools — on demand, never up front', () {
    test('a run that needs no tool never receives the list', () async {
      final (:result, :brain) = await runWith(
        ['Just a plain answer.'],
        'What time is it?',
      );
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('Just a plain answer.'));
      // One model call, no tool round.
      expect(brain.prompts, hasLength(1));
      // The pointer is there; the definitions are not.
      expect(brain.systemPrompts.first, contains('{"tool":"listTools"}'));
      expect(
        brain.systemPrompts.first,
        isNot(contains('"tool":"guestShare"')),
      );
      // The list itself never reached the model.
      expect(listReached(brain), isFalse);
    });

    test('listTools, then re-probe, then plan, then act', () async {
      const plan =
          '{"goal": "Share the notes", "steps": [{"id": 1, "title": '
          '"Share notes.md", "doneWhen": "file shared", '
          '"toolHint": "guestShare"}]}';
      final (:result, :brain) = await runWith(
        [
          '{"tool":"listTools","filter":"file"}',
          plan,
          '{"tool":"guestShare","path":"notes.md"}',
          'Done — shared notes.md.',
        ],
        'Share notes.md in the chat',
      );
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('Done — shared notes.md.'));
      expect(sharedPaths, ['/home/agent/notes.md']);
      // The list reached the model exactly once: count it in the
      // history of the re-probe call (the final history has aged it
      // out — the context budget keeps only the last turns).
      expect(listReached(brain), isTrue);
      final listTurns = brain.histories[1]
          .where((t) => (t['content'] ?? '')
              .contains('Phone tools you can use right now'));
      expect(listTurns, hasLength(1));
      // Filtered: the file tools are in, the shell tool is out
      // (guestShell is available in this harness but not a file tool).
      final listText = listTurns.first['content']!;
      expect(listText, contains('"tool":"guestShare"'));
      expect(listText, contains('"tool":"guestRead"'));
      expect(listText, isNot(contains('"tool":"guestShell"')));
      // After listing, the next prompt asks for a plan again.
      expect(brain.prompts[1], contains('short plan as JSON'));
    });

    test('a second listTools does not re-probe again', () async {
      const plan =
          '{"goal": "Share the notes", "steps": [{"id": 1, "title": '
          '"Share notes.md", "doneWhen": "file shared", '
          '"toolHint": "guestShare"}]}';
      final (:result, :brain) = await runWith(
        [
          '{"tool":"listTools"}',
          '{"tool":"listTools"}',
          plan,
          '{"tool":"guestShare","path":"notes.md"}',
          'Done.',
        ],
        'Share notes.md in the chat',
      );
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('Done.'));
      // Round 2 was the re-probe; round 3 (after the second listing)
      // is the plain continuation, not another probe.
      expect(brain.prompts[1], contains('short plan as JSON'));
      expect(brain.prompts[2], isNot(contains('short plan as JSON')));
      expect(
        brain.prompts[2],
        contains('When done, reply with your final answer'),
      );
      // The plan was still adopted afterwards.
      expect(sharedPaths, ['/home/agent/notes.md']);
    });
  });

  group('AgentService.executeTool — listTools', () {
    test('unfiltered lists every usable tool', () async {
      final result = await AgentService().executeTool(
        {'tool': 'listTools'},
        availability: ToolAvailability.all(),
      );
      expect(result, contains('"tool":"guestWriteDocx"'));
      expect(result, contains('"tool":"tap"'));
      expect(result, contains('Shared with the phone: /phone'));
    });

    test('filter returns only the relevant definitions', () async {
      final result = await AgentService().executeTool(
        {'tool': 'listTools', 'filter': 'screen'},
        availability: ToolAvailability.all(),
      );
      expect(result, contains('"tool":"tap"'));
      expect(result, contains('"tool":"dumpScreen"'));
      expect(result, isNot(contains('"tool":"guestShell"')));
      expect(result, isNot(contains('"tool":"guestShare"')));
    });

    test('nothing available lists only the discovery tools', () async {
      final result = await AgentService().executeTool(
        {'tool': 'listTools'},
        availability: const ToolAvailability(),
      );
      expect(result, contains('"tool":"listTools"'));
      expect(result, contains('"tool":"wirelessStatus"'));
      expect(result, isNot(contains('"tool":"tap"')));
      // Native browser tools are always on, even with nothing set up.
      expect(result, contains('"tool":"browserOpen"'));
      expect(result, contains('not available right now'));
    });

    test('a filter with no match lists nothing', () async {
      final result = await AgentService().executeTool(
        {'tool': 'listTools', 'filter': 'zzz'},
        availability: ToolAvailability.all(),
      );
      expect(result, contains('Phone tools you can use right now'));
      expect(result, isNot(contains('"tool":')));
    });

    test('the unknown-tool message points at listTools', () async {
      final result = await AgentService().executeTool(
        {'tool': 'nope'},
        availability: const ToolAvailability(),
      );
      expect(result, contains('Unknown tool'));
      expect(result, contains('listTools'));
    });
  });
}
