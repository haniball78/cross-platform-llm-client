import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/services/agent_plan.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/phone_bot_safety.dart';
import 'package:privatelm/services/tool_availability.dart';

/// Scripted brain: returns the queued replies in order, whatever the
/// prompt is. Lets runToolLoop be driven end to end without a model.
class _ScriptedBrain extends InferenceService {
  List<String> replies = const [];
  var _next = 0;

  void script(List<String> scripted) {
    replies = scripted;
    _next = 0;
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
    if (_next >= replies.length) return 'Done.';
    return replies[_next++];
  }
}

/// The destructive-gate slice: the pending command survives a restart,
/// a gated command is never counted as a done step, and an executed
/// command that claims a change is only reported done when a read-only
/// read-back proves it (live bug 2026-12-07: the model announced "Step
/// 1 done" twice with no tool line and the brightness stayed 53).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  late Directory dir;
  late HiveService hive;
  late AgentService agent;
  late _ScriptedBrain brain;
  late List<String> shellCommands;
  late Map<String, String> shellResults;

  Future<String> gate(String command) => agent.executeTool(
        {'tool': 'wirelessShell', 'command': command},
        availability: ToolAvailability.all(),
      );

  Future<String> approved(String command) => agent.executeTool(
        {'tool': 'wirelessShell', 'command': command},
        availability: ToolAvailability.all(),
        approvedDestructive: true,
      );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('destructive_gate_test');
    Hive.init(dir.path);
    hive = await HiveService().init();
    Get.put<HiveService>(hive);
    shellCommands = [];
    shellResults = {};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, (call) async {
      switch (call.method) {
        case 'agentGuestSetupStatus':
          return {'state': 'ready', 'packagesInstalled': true};
        case 'agentAccessibilityEnabled':
          return true;
        case 'agentWirelessStatus':
          return {
            'wirelessDebugging': true,
            'adbTcpPort': 5555,
            'paired': true,
            'guid': 'test-guid',
          };
        case 'agentWirelessShell':
          final command = '${(call.arguments as Map)['command'] ?? ''}';
          shellCommands.add(command);
          return shellResults[command] ?? 'exit=0\n';
        default:
          return null;
      }
    });
    brain = _ScriptedBrain();
    brain.isModelLoaded.value = true;
    Get.put<InferenceService>(brain);
    agent = AgentService();
    Get.put<AgentService>(agent);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, null);
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
  });

  group('the pending destructive call survives a restart', () {
    test('the gate stores the call in Hive before it asks', () async {
      final result = await gate('settings put system screen_brightness 50');

      expect(result, startsWith(PhoneBotSafety.pendingConfirmationPrefix));
      expect(agent.hasPendingDestructive, isTrue);
      // Nothing ran yet: the question comes first.
      expect(shellCommands, isEmpty);
      final raw =
          hive.getSetting<String>(AppConstants.keyPendingDestructiveCall);
      expect(raw, isNotNull);
      final decoded = jsonDecode(raw!) as Map;
      expect(decoded['tool'], 'wirelessShell');
      expect(decoded['command'], 'settings put system screen_brightness 50');
      expect(DateTime.tryParse('${decoded['createdAt']}'), isNotNull);
    });

    test('a fresh AgentService restores it and the next yes runs it',
        () async {
      await gate('rm -rf /sdcard/Download/x');

      // Simulate a cold start: the old service is gone, the Hive box
      // is the only thing that survives. GetxService instances are
      // permanent, so the delete needs force, and re-registering the
      // new instance is what runs its onInit (the restore).
      Get.delete<AgentService>(force: true);
      final restored = AgentService();
      Get.put<AgentService>(restored);

      expect(restored.hasPendingDestructive, isTrue);
      expect(restored.pendingDestructiveCall!['command'],
          'rm -rf /sdcard/Download/x');

      final output = await restored.runPendingDestructive();
      expect(output, isNotNull);
      expect(shellCommands, ['rm -rf /sdcard/Download/x']);
      // Running it clears the stored copy: a yes can never run twice,
      // even across a restart.
      expect(
        hive.getSetting<String>(AppConstants.keyPendingDestructiveCall),
        isNull,
      );
      expect(await restored.runPendingDestructive(), isNull);
      expect(shellCommands, ['rm -rf /sdcard/Download/x']);
    });

    test('a day-old stored call is not restored', () async {
      await hive.setSetting(
        AppConstants.keyPendingDestructiveCall,
        jsonEncode({
          'tool': 'wirelessShell',
          'command': 'rm -rf /sdcard/Download/old',
          'createdAt': DateTime.now()
              .subtract(const Duration(hours: 25))
              .toIso8601String(),
        }),
      );
      Get.delete<AgentService>(force: true);
      final fresh = AgentService();
      Get.put<AgentService>(fresh);

      expect(fresh.hasPendingDestructive, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        hive.getSetting<String>(AppConstants.keyPendingDestructiveCall),
        isNull,
      );
    });

    test('cancelling clears the stored copy', () async {
      await gate('rm -rf /sdcard/Download/x');
      agent.clearPendingDestructive();

      expect(agent.hasPendingDestructive, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        hive.getSetting<String>(AppConstants.keyPendingDestructiveCall),
        isNull,
      );
    });
  });

  group('effect verification — a silent no-effect is a failure', () {
    test('settings put is done only when the read-back shows the value',
        () async {
      shellResults['settings put system screen_brightness 50'] = 'exit=0\n';
      shellResults['settings get system screen_brightness'] = 'exit=0\n50';

      final output =
          await approved('settings put system screen_brightness 50');

      expect(output, contains('Effect verified'));
      expect(output, contains('screen_brightness'));
      expect(AgentPlan.looksFailed(output), isFalse);
      expect(shellCommands, [
        'settings put system screen_brightness 50',
        'settings get system screen_brightness',
      ]);
    });

    test('a read-back that still shows the old value fails the call',
        () async {
      shellResults['settings put system screen_brightness 50'] = 'exit=0\n';
      shellResults['settings get system screen_brightness'] = 'exit=0\n53';

      final output =
          await approved('settings put system screen_brightness 50');

      // The step machinery reads this: a leading 'wirelessShell failed'
      // marks the step failed, never "done" (the 2026-12-07 lie).
      expect(output, startsWith('wirelessShell failed:'));
      expect(output, contains('not verified'));
      expect(output, contains('53'));
      expect(AgentPlan.looksFailed(output), isTrue);
    });

    test('a failed read-back fails closed', () async {
      shellResults['settings put system screen_brightness 50'] = 'exit=0\n';
      shellResults['settings get system screen_brightness'] =
          'error: phone not paired';

      final output =
          await approved('settings put system screen_brightness 50');

      expect(output, startsWith('wirelessShell failed:'));
      expect(output, contains('not verified'));
      expect(AgentPlan.looksFailed(output), isTrue);
    });

    test('settings delete is verified when the key reads back unset',
        () async {
      shellResults['settings delete global foo'] = 'exit=0\n';
      shellResults['settings get global foo'] = 'exit=0\nnull';

      final output = await approved('settings delete global foo');

      expect(output, contains('Effect verified'));
      expect(AgentPlan.looksFailed(output), isFalse);
    });

    test('pm uninstall is verified only when the package is gone', () async {
      shellResults['pm uninstall com.example.app'] = 'exit=0\n';
      shellResults['pm list packages com.example.app'] = 'exit=0\n';
      final gone = await approved('pm uninstall com.example.app');
      expect(gone, contains('Effect verified'));
      expect(AgentPlan.looksFailed(gone), isFalse);

      shellResults['pm list packages com.example.app'] =
          'exit=0\npackage:com.example.app';
      final still = await approved('pm uninstall com.example.app');
      expect(still, startsWith('wirelessShell failed:'));
      expect(AgentPlan.looksFailed(still), isTrue);
    });

    test('commands whose effect cannot be checked run unchanged', () async {
      final output = await approved('rm -rf /sdcard/Download/x');

      expect(output, 'exit=0\n');
      expect(shellCommands, ['rm -rf /sdcard/Download/x']);
    });
  });

  group('effectCheckFor — the rule itself', () {
    test('a single settings put names its exact read-back', () {
      final check = PhoneBotSafety.effectCheckFor(
          'settings put system screen_brightness 50');
      expect(check, isNotNull);
      expect(check!.readCommand, 'settings get system screen_brightness');
      expect(check.verified('exit=0\n50'), isTrue);
      expect(check.verified('exit=0\n53'), isFalse);
      expect(check.verified('error: not paired'), isFalse);
    });

    test('outer quotes are stripped from the expected value', () {
      final check = PhoneBotSafety.effectCheckFor(
          'settings put global device_name "My Phone"');
      expect(check!.readCommand, 'settings get global device_name');
      expect(check.verified('exit=0\nMy Phone'), isTrue);
    });

    test('a compound command is not checked', () {
      expect(
        PhoneBotSafety.effectCheckFor(
            'settings put system a 1; settings put system b 2'),
        isNull,
      );
      expect(
        PhoneBotSafety.effectCheckFor('settings put system a 1 && reboot'),
        isNull,
      );
    });

    test('uncheckable commands have no check', () {
      expect(PhoneBotSafety.effectCheckFor('rm -rf /sdcard/x'), isNull);
      expect(PhoneBotSafety.effectCheckFor('pm clear com.example.app'), isNull);
      expect(PhoneBotSafety.effectCheckFor('am force-stop com.example.app'),
          isNull);
    });
  });

  group('a gated step is not a done step', () {
    test('the loop leaves the step open and tells the model to ask',
        () async {
      brain.script([
        '{"goal": "Delete a file", "steps": [{"id": 1, '
            '"title": "Delete /sdcard/Download/x", '
            '"toolHint": "wirelessShell"}]}',
        '{"tool":"wirelessShell","command":"rm -rf /sdcard/Download/x"}',
        'This permanently deletes /sdcard/Download/x. Reply yes to confirm.',
      ]);

      final result = await agent.runToolLoop(
        history: const [
          {'role': 'user', 'content': 'delete /sdcard/Download/x'},
        ],
        lastUserText: 'delete /sdcard/Download/x',
        systemPrompt: 'sys',
        sessionId: 'sess-1',
      );

      final uses = result.toolUses.join('\n');
      // The gate's answer means "not run": no step may be marked done.
      expect(uses, isNot(contains('Step 1 done')));
      expect(uses, isNot(contains('Step 1 failed')));
      expect(shellCommands, isEmpty);
      expect(result.finalText, contains('confirm'));
      expect(agent.hasPendingDestructive, isTrue);

      final raw =
          hive.getSetting<String>(AppConstants.keyPendingDestructiveCall);
      expect(raw, isNotNull);
      final decoded = jsonDecode(raw!) as Map;
      expect(decoded['command'], 'rm -rf /sdcard/Download/x');
      // The record names the conversation it came from.
      expect(decoded['sessionId'], 'sess-1');
    });
  });
}
