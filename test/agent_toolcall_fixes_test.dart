import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

/// Scripted brain: returns the queued replies in order and records
/// every prompt it was asked, so the prompts the loop builds (retry,
/// plan-done) can be asserted on — not just the final answer.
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

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('toolcall_fixes_test');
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
        case 'agentGuestList':
          return 'notes.md\nreport.docx\n';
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
    // Attach the captured prompts for the caller to assert on.
    _capturedPrompts = brain.prompts;
    return result;
  }

  group('tool_name shape (2026-12-01 live bug)', () {
    test('{"tool_name","tool_args"} runs the tool with flattened args',
        () async {
      final result = await runWith(
        [
          '{"tool_name": "guestShare", "tool_args": {"path": "notes.md"}}',
          'Done — shared notes.md.',
        ],
        'Share notes.md in the chat',
      );
      expect(result.hitLimit, isFalse);
      expect(sharedPaths, ['/home/agent/notes.md']);
      expect(result.toolUses.join('\n'), contains('guestShare'));
      expect(result.finalText, contains('Done'));
    });

    test('{"tool": ...} still runs (regression)', () async {
      final result = await runWith(
        [
          '{"tool":"guestShare","path":"notes.md"}',
          'Done — shared notes.md.',
        ],
        'Share notes.md in the chat',
      );
      expect(sharedPaths, ['/home/agent/notes.md']);
      expect(result.finalText, contains('Done'));
    });

    test('{"action": ...} still runs (regression)', () async {
      final result = await runWith(
        [
          '{"action":"guestShare","path":"notes.md"}',
          'Done — shared notes.md.',
        ],
        'Share notes.md in the chat',
      );
      expect(sharedPaths, ['/home/agent/notes.md']);
      expect(result.finalText, contains('Done'));
    });

    test('empty tool_name runs no tool', () async {
      final result = await runWith(
        ['{"tool_name": ""}'],
        'Share notes.md in the chat',
      );
      expect(sharedPaths, isEmpty);
      // No tool ran (the loop may add an escalation note to toolUses
      // on a round-1 probe failure — that is not a tool call).
      expect(result.toolUses.join('\n'), isNot(contains('guestShare')));
      // The reply itself is not a tool call: it never reaches
      // executeTool. (Round 1 escalates the failed probe to the
      // cloud instead of delivering it as text — pre-existing loop
      // behaviour, not part of this fix.)
    });

    test('non-JSON runs no tool', () async {
      final result = await runWith(
        ['Sure, I will share the file.'],
        'Share notes.md in the chat',
      );
      expect(sharedPaths, isEmpty);
      expect(result.toolUses, isEmpty);
      expect(result.finalText, contains('Sure'));
    });
  });

  group('retry and plan-done prompts', () {
    test('retry repeats are blocked in code; done prompt names '
        'failed steps', () async {
      const plan =
          '{"goal": "Open Settings and list the files", "steps": [{"id": 1, '
          '"title": "Tap Settings", "doneWhen": "Settings open", '
          '"toolHint": "tap"}, {"id": 2, "title": "List the files", '
          '"doneWhen": "files listed", "toolHint": "guestList"}]}';
      final result = await runWith(
        [
          plan,
          // Step 1: tap fails (accessibility off) — twice, so the
          // step ends failed after its one retry.
          '{"tool":"tap","x":100,"y":100}',
          '{"tool":"tap","x":100,"y":100}',
          // Step 2 succeeds.
          '{"tool":"guestList","path":"/home/agent"}',
          // Final answer.
          'Done — listed the files; tapping Settings failed.',
        ],
        'Open Settings and list the files',
      );
      expect(result.hitLimit, isFalse);
      expect(result.finalText, contains('Done'));
      // The retry prompt no longer carries the instruction —
      // the repeat is blocked in code instead (the guard before
      // executeTool). The second identical tap never ran, and the
      // step failed with the guard's wording.
      expect(
        _capturedPrompts.any(
            (p) => p.contains('Do not repeat the exact failed call')),
        isFalse,
      );
      expect(result.toolUses.join('\n'),
          contains('repeated the exact failed call'));
      // The plan-done prompt names the failed step and asks the
      // final answer to name it too.
      final donePrompt = _capturedPrompts.firstWhere(
        (p) => p.contains('naming the steps that failed'),
        orElse: () => '',
      );
      expect(donePrompt, isNotEmpty);
      expect(donePrompt, contains('Tap Settings'));
    });
  });
}

List<String> _capturedPrompts = [];
