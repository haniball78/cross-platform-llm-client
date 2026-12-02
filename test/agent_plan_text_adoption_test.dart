import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

/// PLAN: text plans must be adopted in later rounds too — live proof
/// 2026-12-02: after a 1-step read plan completed, the model's
/// 7-step PLAN: text reply was displayed raw and nothing executed.
/// And a plan reply cut off mid-write must get exactly one retry
/// asking for the complete plan shorter — never displayed raw.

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
  final sharedPaths = <String>[];

  Future<_ScriptedBrain> setUpWithBrain(List<String> replies) async {
    dir = await Directory.systemTemp.createTemp('agent_plan_text_test');
    Hive.init(dir.path);
    final hive = await HiveService().init();
    Get.put(hive);
    sharedPaths.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, (call) async {
      switch (call.method) {
        case 'agentGuestSetupStatus':
          return {'state': 'ready', 'packagesInstalled': true};
        case 'agentAccessibilityEnabled':
          return false;
        case 'agentWirelessStatus':
          return {'wirelessDebugging': true, 'paired': false};
        case 'agentGuestRead':
          return 'Random info here';
        case 'agentGuestWrite':
          return 'wrote 11 bytes to /home/agent/notes.md';
        case 'agentGuestWriteBytes':
          return 'wrote 1030 bytes to /home/agent/report.docx';
        case 'agentGuestList':
          return 'notes.md\nreport.docx\n';
        case 'agentGuestShare':
          final path = '${(call.arguments as Map)['path'] ?? ''}';
          sharedPaths.add(path);
          return {
            'phonePath': '/storage/emulated/0/Download/PrivateLM/notes.md',
            'size': 11,
            'name': 'notes.md',
            'uri': 'content://media/1',
          };
        default:
          return null;
      }
    });
    // The brain's constructor reads HiveService from Get, so it is
    // created only after the Hive service is registered.
    final brain = _ScriptedBrain(replies);
    Get.put<InferenceService>(brain);
    agent = AgentService();
    await agent.refreshGuestSetup();
    return brain;
  }

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, null);
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
  });

  test('a PLAN: text plan after plan 1 completes is adopted and '
      'executes instead of being displayed raw', () async {
    await setUpWithBrain([
      // Round 1 probe: plan 1, one step.
      '{"goal": "Create notes", "steps": [{"id": 1, '
          '"title": "Write notes.md", "doneWhen": "file exists", '
          '"toolHint": "guestWrite"}]}',
      // Step 1 of plan 1.
      '{"tool":"guestWrite","path":"notes.md",'
          '"content":"- apples\\n"}',
      // Plan-done prompt: a PLAN: text plan — the 2026-12-02 case.
      'PLAN:\n1. Share notes.md with the user\n'
          '2. List the files in /home/agent',
      // Step 1 of plan 2.
      '{"tool":"guestShare","path":"notes.md"}',
      // Step 2 of plan 2.
      '{"tool":"guestList","path":"/home/agent"}',
      // Plan-done prompt after plan 2.
      'Done — created and shared notes.md.',
    ]);
    final uses = <String>[];
    final result = await agent.runToolLoop(
      history: const [
        {'role': 'user', 'content': 'Create notes.md and share it'},
      ],
      lastUserText: 'Create notes.md and share it',
      systemPrompt: 'sys',
      onToolUse: uses.add,
    );
    // Both plans rendered, the second plan's steps ran.
    expect('📋 Plan ('.allMatches(uses.join('\n')).length, 2);
    expect(uses.any((u) => u.contains('Share notes.md with the user')),
        isTrue);
    expect(
        '✓ Step 1 done'.allMatches(uses.join('\n')).length, 2);
    expect(sharedPaths, contains('/home/agent/notes.md'));
    // The PLAN: text was adopted, never displayed raw.
    expect(result.finalText, contains('Done'));
    expect(result.finalText, isNot(contains('PLAN:')));
  });

  test('a truncated JSON plan triggers exactly one retry and the '
      'complete re-sent plan executes', () async {
    final brain = await setUpWithBrain([
      // Round 1 probe: cut off mid-sentence, no closing fence.
      '```json\n{"goal": "Make an AI report", "steps": [{"id": 1, '
          '"title": "Draft the content for',
      // The one retry: the complete plan, shorter.
      '{"goal": "Make an AI report", "steps": [{"id": 1, '
          '"title": "Draft page one", "doneWhen": "page one exists", '
          '"toolHint": "guestWriteDocx"}]}',
      // Step 1.
      '{"tool":"guestWriteDocx","path":"report.docx","title":"AI",'
          '"paragraphs":["page one"]}',
      // Plan-done prompt.
      'Done — report created.',
    ]);
    final uses = <String>[];
    final result = await agent.runToolLoop(
      history: const [
        {'role': 'user', 'content': 'Make a report about AI'},
      ],
      lastUserText: 'Make a report about AI',
      systemPrompt: 'sys',
      onToolUse: uses.add,
    );
    // Exactly one cut-off retry.
    expect(
        brain.prompts.where((p) => p.contains('cut off')).length, 1);
    expect(brain.prompts
        .where((p) => p.contains('Reply with the complete plan'))
        .length, 1);
    // The complete re-sent plan executed.
    expect('📋 Plan ('.allMatches(uses.join('\n')).length, 1);
    expect(uses.any((u) => u.contains('✓ Step 1 done')), isTrue);
    expect(result.finalText, contains('Done'));
    // The raw fragment never reached the user.
    expect(result.finalText, isNot(contains('Draft the content for')));
    expect(uses.join('\n'), isNot(contains('Draft the content for')));
  });

  test('a reply that is not plan-like is untouched — no retry',
      () async {
    final brain = await setUpWithBrain([
      'The capital of France is Paris.',
    ]);
    final result = await agent.runToolLoop(
      history: const [
        {'role': 'user', 'content': 'What is the capital of France?'},
      ],
      lastUserText: 'What is the capital of France?',
      systemPrompt: 'sys',
    );
    expect(brain.prompts.where((p) => p.contains('cut off')).length, 0);
    expect(result.finalText, 'The capital of France is Paris.');
  });

  test('a plain answer mentioning "goal" in quotes is not a '
      'cut-off plan — no retry', () async {
    final brain = await setUpWithBrain([
      'The "goal" of the report is clear.',
    ]);
    final result = await agent.runToolLoop(
      history: const [
        {'role': 'user', 'content': 'What is the goal of the report?'},
      ],
      lastUserText: 'What is the goal of the report?',
      systemPrompt: 'sys',
    );
    expect(brain.prompts.where((p) => p.contains('cut off')).length, 0);
    expect(result.finalText, 'The "goal" of the report is clear.');
  });
}
