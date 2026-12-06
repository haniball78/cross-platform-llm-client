import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/chat_controller.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/models/space.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/local_image_service.dart';

/// Bots, slice 3 — the Chat Bot fast path: with tools ON, a Chat Bot
/// reply goes straight to the model in one turn and the tool loop is
/// never entered, so no tool call is ever attempted and the "Plan
/// reply did not parse" failure class cannot occur. The General Bot
/// under the same setup still runs the loop — the bypass is the bot,
/// not a broken harness.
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

class _CountingAgent extends AgentService {
  var runToolLoopCalls = 0;

  @override
  Future<ToolLoopResult> runToolLoop({
    required List<Map<String, String>> history,
    required String lastUserText,
    required String systemPrompt,
    String? sessionId,
    Space? space,
    Bot? bot,
    void Function(String line)? onToolUse,
    bool Function()? shouldStop,
  }) async {
    runToolLoopCalls++;
    return const ToolLoopResult(
      finalText: 'loop answer',
      toolUses: [],
      stopped: false,
      hitLimit: false,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  late Directory dir;
  late _CountingAgent agent;
  late ChatController chat;

  void mockAgentChannel() {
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
        case 'agentGuestRead':
          return 'hello from the guest\n';
        default:
          return null;
      }
    });
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('bot_chat_fast_path_test');
    Hive.init(dir.path);
    final hive = await HiveService().init();
    Get.put<HiveService>(hive);
    Get.put<SettingsController>(SettingsController());
    mockAgentChannel();
    Get.put<InferenceService>(_RecordingBrain(['Direct answer.']));
    Get.put<LocalImageService>(LocalImageService());
    agent = _CountingAgent();
    Get.put<AgentService>(agent);
    // Tools are ON: without the fast path the loop would run.
    agent.toolsEnabled.value = true;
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

  test('the Chat Bot answers directly: the tool loop never runs',
      () async {
    chat.activeBotId.value = Bot.chatBotId;
    chat.textController.text = 'hello';

    await chat.sendMessage();

    expect(agent.runToolLoopCalls, 0);
    final answers =
        chat.messages.where((m) => m.role == 'assistant').toList();
    expect(answers, hasLength(1));
    expect(answers.single.content, 'Direct answer.');
    // No 'used tool …' line was ever posted.
    expect(
        chat.messages.any((m) => m.content.startsWith('Used tool')), isFalse);
  });

  test('the General Bot under the same setup still runs the loop',
      () async {
    chat.activeBotId.value = Bot.generalBotId;
    chat.textController.text = 'hello';

    await chat.sendMessage();

    expect(agent.runToolLoopCalls, 1);
    final answers =
        chat.messages.where((m) => m.role == 'assistant').toList();
    expect(answers.single.content, 'loop answer');
  });
}
