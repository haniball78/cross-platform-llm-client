import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/chat_controller.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/local_image_service.dart';
import 'package:privatelm/services/tool_availability.dart';

/// Bots, slice 4 — the Phone Bot safety rules in the engine: a tap
/// is refused while the user is using another app, allowed while
/// PrivateLM, the home screen, or the screen the bot opened is in
/// front; a destructive shell command waits for the user's yes and
/// never runs unseen.
class _RecordingBrain extends InferenceService {
  _RecordingBrain(this.replies);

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
  late AgentService agent;
  late ChatController chat;

  /// Foreground answers, consumed in order; the last one repeats.
  /// Null means the query fails (fail closed).
  var foregroundResponses = <Map<String, Object?>?>[];
  var foregroundIndex = 0;
  var tapCalls = 0;
  var shellCalls = 0;
  var shellCommands = <String>[];

  Map<String, Object?> ownForeground() => {
        'package': 'com.orailnoor.privatelm',
        'isLauncher': false,
      };

  void mockAgentChannel() {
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
        case 'agentGuestRead':
          return 'hello from the guest\n';
        case 'agentForegroundPackage':
          if (foregroundResponses.isEmpty) return null;
          final response = foregroundResponses[
              foregroundIndex.clamp(0, foregroundResponses.length - 1)];
          foregroundIndex++;
          return response;
        case 'agentTap':
        case 'agentClickText':
        case 'agentSwipe':
        case 'agentBack':
        case 'agentHome':
        case 'agentRecents':
          tapCalls++;
          return true;
        case 'agentWirelessShell':
          final command = '${call.arguments['command'] ?? ''}';
          shellCalls++;
          shellCommands.add(command);
          // The effect read-back (see PhoneBotSafety.effectCheckFor):
          // after a pm uninstall the package is gone, so the list is
          // empty and the verdict is honest.
          if (command.startsWith('pm list packages ')) {
            return 'exit=0\n';
          }
          return 'shell output';
        default:
          return null;
      }
    });
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('bot_phone_safety_test');
    Hive.init(dir.path);
    final hive = await HiveService().init();
    Get.put<HiveService>(hive);
    Get.put<SettingsController>(SettingsController());
    mockAgentChannel();
    foregroundResponses = [];
    foregroundIndex = 0;
    tapCalls = 0;
    shellCalls = 0;
    shellCommands = [];
    Get.put<InferenceService>(_RecordingBrain(['Direct answer.']));
    Get.put<LocalImageService>(LocalImageService());
    agent = AgentService();
    Get.put<AgentService>(agent);
    chat = ChatController();
    Get.put<ChatController>(chat);
    chat.createNewChat();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, null);
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
  });

  group('idle gate — taps', () {
    test('a tap is refused while the user is in another app', () async {
      foregroundResponses = [
        {'package': 'com.whatsapp', 'isLauncher': false},
      ];

      final result = await agent.executeTool(
        {'tool': 'tap', 'x': 120, 'y': 300},
        availability: ToolAvailability.all(),
      );

      expect(result, contains('did not tap'));
      expect(result, contains('com.whatsapp'));
      expect(tapCalls, 0);
    });

    test('a tap runs while PrivateLM is in front', () async {
      foregroundResponses = [ownForeground()];

      final result = await agent.executeTool(
        {'tool': 'tap', 'x': 120, 'y': 300},
        availability: ToolAvailability.all(),
      );

      expect(result, contains('tapped (120.0, 300.0)'));
      expect(result, contains('Verify: foreground'));
      expect(tapCalls, 1);
    });

    test('a tap runs on the home screen', () async {
      foregroundResponses = [
        {'package': 'com.sec.android.app.launcher', 'isLauncher': true},
      ];

      final result = await agent.executeTool(
        {'tool': 'clickText', 'text': 'Settings'},
        availability: ToolAvailability.all(),
      );

      expect(result, contains('clicked "Settings"'));
      expect(result, contains('Verify: foreground'));
      expect(tapCalls, 1);
    });

    test('a failed screen query fails closed: no tap', () async {
      foregroundResponses = [null];

      final result = await agent.executeTool(
        {'tool': 'tap', 'x': 120, 'y': 300},
        availability: ToolAvailability.all(),
      );

      expect(result, contains('did not tap'));
      expect(tapCalls, 0);
    });

    test('a tap on the screen the bot opened is allowed', () async {
      // First tap in PrivateLM opens the camera; the second tap
      // lands on the camera screen the bot opened.
      foregroundResponses = [
        ownForeground(),
        {'package': 'com.sec.android.app.camera', 'isLauncher': false},
        {'package': 'com.sec.android.app.camera', 'isLauncher': false},
        {'package': 'com.sec.android.app.camera', 'isLauncher': false},
      ];

      final first = await agent.executeTool(
        {'tool': 'tap', 'x': 120, 'y': 300},
        availability: ToolAvailability.all(),
      );
      expect(first, contains('tapped (120.0, 300.0)'));

      final second = await agent.executeTool(
        {'tool': 'tap', 'x': 200, 'y': 400},
        availability: ToolAvailability.all(),
      );
      expect(second, contains('tapped (200.0, 400.0)'));
      expect(second, contains('com.sec.android.app.camera'));
      expect(tapCalls, 2);
    });
  });

  group('ask before destructive — wirelessShell', () {
    test('a destructive command asks first and does not run', () async {
      final result = await agent.executeTool(
        {'tool': 'wirelessShell', 'command': 'rm -rf /sdcard/Download/x'},
        availability: ToolAvailability.all(),
      );

      expect(result, contains('confirmation'));
      expect(agent.hasPendingDestructive, isTrue);
      expect(shellCalls, 0);
    });

    test('the approved command runs once, then the pending clears',
        () async {
      await agent.executeTool(
        {'tool': 'wirelessShell', 'command': 'pm uninstall com.example.app'},
        availability: ToolAvailability.all(),
      );
      expect(agent.hasPendingDestructive, isTrue);

      final output = await agent.runPendingDestructive();
      // The uninstall plus its read-only effect read-back: the
      // approved command is only reported done when the read-back
      // proves the package is gone (2026-12-07 honesty rule).
      expect(output, contains('shell output'));
      expect(output, contains('Effect verified'));
      expect(shellCalls, 2);
      expect(shellCommands.first, 'pm uninstall com.example.app');
      expect(shellCommands.last, 'pm list packages com.example.app');
      expect(agent.hasPendingDestructive, isFalse);

      // A yes can never run it twice.
      expect(await agent.runPendingDestructive(), isNull);
      expect(shellCalls, 2);
    });

    test('a read-only command runs directly, nothing pending', () async {
      final result = await agent.executeTool(
        {'tool': 'wirelessShell', 'command': 'ls /sdcard'},
        availability: ToolAvailability.all(),
      );

      expect(result, 'shell output');
      expect(agent.hasPendingDestructive, isFalse);
      expect(shellCalls, 1);
    });
  });

  group('approval flow in chat', () {
    test('the user says yes: the stored command runs as the reply',
        () async {
      await agent.executeTool(
        {'tool': 'wirelessShell', 'command': 'rm -rf /sdcard/Download/x'},
        availability: ToolAvailability.all(),
      );
      expect(agent.hasPendingDestructive, isTrue);

      chat.activeBotId.value = Bot.chatBotId;
      chat.textController.text = 'نعم';
      await chat.sendMessage();

      expect(shellCalls, 1);
      expect(agent.hasPendingDestructive, isFalse);
      final answers =
          chat.messages.where((m) => m.role == 'assistant').toList();
      expect(answers.single.content, 'shell output');
    });

    test('any other message cancels the pending command', () async {
      await agent.executeTool(
        {'tool': 'wirelessShell', 'command': 'rm -rf /sdcard/Download/x'},
        availability: ToolAvailability.all(),
      );
      expect(agent.hasPendingDestructive, isTrue);

      chat.activeBotId.value = Bot.chatBotId;
      chat.textController.text = 'what is that?';
      await chat.sendMessage();

      expect(shellCalls, 0);
      expect(agent.hasPendingDestructive, isFalse);
      final answers =
          chat.messages.where((m) => m.role == 'assistant').toList();
      expect(answers.single.content, 'Direct answer.');
    });
  });
}
