import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

/// Scripted brain: returns the queued replies in order, whatever the
/// prompt is. Lets runToolLoop be driven end to end without a model —
/// the model is the one part of the loop no unit test can run.
class _ScriptedBrain extends InferenceService {
  _ScriptedBrain(this.replies);

  final List<String> replies;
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
    if (_next >= replies.length) return 'Done.';
    return replies[_next++];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  late Directory dir;

  // A two-part request, scripted reply by reply: plan 1 creates two
  // files, plan 2 shares both, then a plain-text answer. The loop
  // must adopt the second plan after the first finishes — before
  // this fix it could not: the plan was never cleared, so the second
  // plan's JSON reached the user as raw text and the run ended.
  const replies = [
    // Round 1 (plan probe): plan 1.
    '{"goal": "Create notes.md and report.docx", "steps": [{"id": 1, '
        '"title": "Create notes.md with the shopping list", '
        '"doneWhen": "notes.md exists", "toolHint": "guestWrite"}, '
        '{"id": 2, "title": "Create report.docx with the same list", '
        '"doneWhen": "report.docx exists", '
        '"toolHint": "guestWriteDocx"}]}',
    // Plan 1, step 1.
    '{"tool":"guestWrite","path":"notes.md","content":"- apples\\n- bread\\n"}',
    // Plan 1, step 2.
    '{"tool":"guestWriteDocx","path":"report.docx","title":"Shopping",'
        '"paragraphs":["apples","bread"]}',
    // Plan-done prompt: plan 2.
    '{"goal": "Deliver both files to the user", "steps": [{"id": 1, '
        '"title": "Share notes.md in the chat", '
        '"doneWhen": "file card shown", "toolHint": "guestShare"}, '
        '{"id": 2, "title": "Share report.docx in the chat", '
        '"doneWhen": "file card shown", "toolHint": "guestShare"}]}',
    // Plan 2, step 1.
    '{"tool":"guestShare","path":"notes.md"}',
    // Plan 2, step 2.
    '{"tool":"guestShare","path":"report.docx"}',
    // Plan-done prompt: plain-text final answer.
    'Done — created notes.md and report.docx and shared both files '
        'in the chat.',
  ];

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('multitask_test');
    Hive.init(dir.path);
    final hive = await HiveService().init();
    Get.put(hive);
    final brain = _ScriptedBrain(replies);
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
          return 'wrote 18 bytes to /home/agent/notes.md';
        case 'agentGuestWriteBytes':
          return 'wrote 1234 bytes to /home/agent/report.docx';
        case 'agentGuestRead':
          return '- apples\n- bread\n';
        case 'agentGuestShare':
          final path =
              '${(call.arguments as Map)['path'] ?? 'file'}';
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

  test('a two-part request runs two plans in sequence', () async {
    final agent = AgentService();
    const request = 'Create notes.md with the shopping list and '
        'report.docx with the same list, then share both files in '
        'the chat';
    final result = await agent.runToolLoop(
      history: const [
        {'role': 'user', 'content': request},
      ],
      lastUserText: request,
      systemPrompt: 'sys',
    );

    expect(result.hitLimit, isFalse);
    expect(result.stopped, isFalse);
    final uses = result.toolUses.join('\n');
    // Two plans, not one: the second was adopted after the first
    // finished, and both ran to completion.
    expect('📋 Plan ('.allMatches(uses).length, 2);
    expect(uses, contains('Create notes.md with the shopping list'));
    expect(uses, contains('Share notes.md in the chat'));
    expect('✓ Step 1 done'.allMatches(uses).length, 2);
    expect('✓ Step 2 done'.allMatches(uses).length, 2);
    // Ends with a plain-text answer, never raw JSON.
    expect(result.finalText, contains('Done'));
    expect(result.finalText, isNot(contains('{"goal"')));
    // The tracked run keeps the first plan's goal — the whole
    // request — not the second plan's part-goal.
    expect(agent.activeTaskRun.value?.goal,
        'Create notes.md and report.docx');
  });
}
