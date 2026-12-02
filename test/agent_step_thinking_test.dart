import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

/// Sequential per-step thinking: instead of one big upfront think,
/// the model thinks briefly (1–2 sentences, inside <think>) about
/// THIS step — what it needs, and what the previous step showed —
/// before acting. Each step's think is surfaced as its own chat
/// line, so the ThoughtDisclosure preview follows the current step,
/// and the plan still executes to completion.

class _ScriptedBrain extends InferenceService {
  final List<String> replies;
  final List<String> prompts = [];
  int _i = 0;

  _ScriptedBrain(this.replies) {
    isModelLoaded.value = true;
    loadedModelName.value = 'test.gguf';
  }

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
    final reply = replies[_i < replies.length ? _i++ : replies.length - 1];
    return reply;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  late Directory dir;
  late AgentService agent;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('agent_step_think_test');
    Hive.init(dir.path);
    final hive = await HiveService().init();
    Get.put(hive);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, (call) async {
      switch (call.method) {
        case 'agentGuestSetupStatus':
          return {'state': 'ready', 'packagesInstalled': true};
        case 'agentAccessibilityEnabled':
          return false;
        case 'agentWirelessStatus':
          return {'wirelessDebugging': true, 'paired': false};
        case 'agentGuestWrite':
          return 'wrote 11 bytes to /home/agent/notes.md';
        case 'agentGuestList':
          return 'notes.md\nreport.docx\n';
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

  test('each step\'s short <think> is captured and the 2-step plan '
      'still executes to completion', () async {
    final brain = _ScriptedBrain([
      // Round 1 probe: a 2-step plan.
      '{"goal": "Create and confirm notes", "steps": [{"id": 1, '
          '"title": "Write notes.md", "doneWhen": "file exists", '
          '"toolHint": "guestWrite"}, {"id": 2, '
          '"title": "List the files", "doneWhen": "files listed", '
          '"toolHint": "guestList"}]}',
      // Step 1: a short think, then the tool call.
      '<think>Notes need one line; the file does not exist yet, so '
          'write it fresh.</think>'
          '{"tool":"guestWrite","path":"notes.md",'
          '"content":"- apples\\n"}',
      // Step 2: a short think that builds on step 1, then the call.
      '<think>Notes are written, so list the folder to confirm the '
          'file is there.</think>'
          '{"tool":"guestList","path":"/home/agent"}',
      // Plan-done prompt.
      'Done — notes written and listed.',
    ]);
    Get.put<InferenceService>(brain);
    agent = AgentService();
    await agent.refreshGuestSetup();

    final uses = <String>[];
    final result = await agent.runToolLoop(
      history: const [
        {'role': 'user', 'content': 'Create notes.md and list the files'},
      ],
      lastUserText: 'Create notes.md and list the files',
      systemPrompt: 'sys',
      onToolUse: uses.add,
    );

    // The step prompt asked for a brief per-step think.
    expect(brain.prompts.any((p) => p.contains('First think briefly')),
        isTrue);
    // Both steps' thinks were captured as their own visible lines,
    // in order, before their tool calls.
    final thinkLines =
        uses.where((u) => u.startsWith('<think>')).toList();
    expect(thinkLines.length, 2);
    expect(thinkLines[0],
        contains('Notes need one line; the file does not exist yet'));
    expect(thinkLines[1],
        contains('Notes are written, so list the folder'));
    // And the plan still executed to completion.
    expect(uses.any((u) => u.contains('✓ Step 1 done')), isTrue);
    expect(uses.any((u) => u.contains('✓ Step 2 done')), isTrue);
    expect(result.finalText, contains('Done'));
    expect(result.finalText, isNot(contains('<think>')));
  });

  test('a step reply with no think block runs exactly as before',
      () async {
    final brain = _ScriptedBrain([
      '{"goal": "Create notes", "steps": [{"id": 1, '
          '"title": "Write notes.md", "doneWhen": "file exists", '
          '"toolHint": "guestWrite"}]}',
      '{"tool":"guestWrite","path":"notes.md","content":"- apples\\n"}',
      'Done — notes written.',
    ]);
    Get.put<InferenceService>(brain);
    agent = AgentService();
    await agent.refreshGuestSetup();

    final uses = <String>[];
    final result = await agent.runToolLoop(
      history: const [
        {'role': 'user', 'content': 'Create notes.md'},
      ],
      lastUserText: 'Create notes.md',
      systemPrompt: 'sys',
      onToolUse: uses.add,
    );
    expect(uses.where((u) => u.startsWith('<think>')).length, 0);
    expect(uses.any((u) => u.contains('✓ Step 1 done')), isTrue);
    expect(result.finalText, contains('Done'));
  });
}
