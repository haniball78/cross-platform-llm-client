import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/chat_controller.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/models/space.dart';
import 'package:privatelm/services/agent_memory_service.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/memory_facts.dart';
import 'package:privatelm/services/tool_availability.dart';

/// Bots, slice 1 — policy enforcement: the bot's prompt card rides
/// every reply, a bot only sees its allowed tools, memory is scoped
/// to the bot, and a local-only bot never reaches the cloud. Bots
/// are on by default — there is no off state to test.
class _RecordingBrain extends InferenceService {
  _RecordingBrain(this.replies);

  final List<String> replies;
  final prompts = <String>[];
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
  late HiveService hive;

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
    dir = await Directory.systemTemp.createTemp('bot_policy_test');
    Hive.init(dir.path);
    hive = await HiveService().init();
    Get.put<HiveService>(hive);
    Get.put<SettingsController>(SettingsController());
    mockAgentChannel();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, null);
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
  });

  group('bots are on by default', () {
    test('the General Bot is the default policy bot', () {
      Get.put<InferenceService>(InferenceService());
      final chat = ChatController();
      Get.put<ChatController>(chat);

      expect(chat.policyBot.id, Bot.generalBotId);
      expect(chat.activeBotId.value, Bot.generalBotId);
      expect(chat.bots.map((b) => b.id),
          containsAll([Bot.generalBotId, Bot.chatBotId, Bot.phoneBotId]));
    });

    test('a new chat is bound to the General Bot', () {
      Get.put<InferenceService>(InferenceService());
      final chat = ChatController();
      Get.put<ChatController>(chat);

      chat.createNewChat();
      final stored =
          hive.sessionsBox.get(chat.currentSessionId.value) as Map;
      expect(stored['botId'], Bot.generalBotId);
    });

    test('the bot card rides the system prompt', () {
      Get.put<InferenceService>(InferenceService());
      final chat = ChatController();
      Get.put<ChatController>(chat);

      expect(chat.effectiveSystemPrompt,
          startsWith('You are the General Bot.'));
    });

    test('seeding is idempotent and never overwrites an edit', () async {
      final edited = Bot.generalBot.copyWith(name: 'My General Bot');
      await hive.saveBot(edited);
      // A second init reseeds: the stored edit must survive.
      await hive.init();
      expect(hive.getBot(Bot.generalBotId)?.name, 'My General Bot');
      expect(hive.getBots().length, 3);
    });
  });

  group('bot cloud refusal', () {
    test('a local-only bot refuses a cloud run, like Private', () async {
      Get.put<InferenceService>(InferenceService());
      final chat = ChatController();
      Get.put<ChatController>(chat);
      final localOnly = Bot(
        id: 'bot_local_only',
        name: 'Local Bot',
        description: 'Local only.',
        kind: BotKind.general,
        icon: 'general',
        systemCard: 'Local only.',
        allowedTools: null,
        cloud: BotCloudPolicy.localOnly,
        isBuiltIn: false,
      );
      await hive.saveBot(localOnly);
      chat.activeBotId.value = localOnly.id;

      expect(
        chat.botCloudRefusal(
          inferenceMode: 'cloud',
          localModelLoaded: false,
        ),
        contains('Local Bot is local-only'),
      );
      expect(
        chat.botCloudRefusal(
          inferenceMode: 'cloud',
          localModelLoaded: false,
        ),
        contains('will not use the cloud'),
      );
    });

    test('a built-in bot never refuses the cloud', () {
      Get.put<InferenceService>(InferenceService());
      final chat = ChatController();
      Get.put<ChatController>(chat);
      expect(
        chat.botCloudRefusal(
          inferenceMode: 'cloud',
          localModelLoaded: false,
        ),
        isNull,
      );
    });
  });

  group('bot tool allow-list enforcement', () {
    test('listTools never lists a tool the bot forbids', () async {
      Get.put<InferenceService>(InferenceService());
      final agent = AgentService();
      final listed = await agent.executeTool(
        {'tool': 'listTools'},
        availability: ToolAvailability.all(),
        bot: Bot.byId(Bot.phoneBotId),
      );

      expect(listed, contains('tap'));
      expect(listed, contains('dumpScreen'));
      expect(listed, isNot(contains('guestShell')));
      expect(listed, isNot(contains('guestWrite')));
    });

    test('executing a forbidden tool is refused, not run', () async {
      Get.put<InferenceService>(InferenceService());
      final agent = AgentService();
      final result = await agent.executeTool(
        {'tool': 'guestShell', 'command': 'ls'},
        availability: ToolAvailability.all(),
        bot: Bot.byId(Bot.phoneBotId),
      );
      expect(result, 'guestShell is not available for the Phone Bot.');
    });

    test('the loop refuses a tool the bot forbids', () async {
      final brain = _RecordingBrain([
        '{"tool":"guestShell","command":"ls"}',
        'Done.',
      ]);
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);
      final agent = AgentService();

      final result = await agent.runToolLoop(
        history: const [
          {'role': 'user', 'content': 'list the files'},
        ],
        lastUserText: 'list the files',
        systemPrompt: 'sys',
        bot: Bot.byId(Bot.phoneBotId),
      );

      expect(result.finalText, 'Done.');
      final sent = brain.histories
          .expand((history) => history)
          .map((turn) => turn['content'] ?? '')
          .join('\n');
      expect(sent, contains('guestShell is not available for the Phone Bot.'));
    });

    test('the bot allow-list intersects the space allow-list', () async {
      // Phone Bot allows tap; the Private space does not. In a run
      // with both, the intersection must refuse it.
      final brain = _RecordingBrain([
        '{"tool":"tap","x":100,"y":200}',
        'Done.',
      ]);
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);
      final agent = AgentService();

      final result = await agent.runToolLoop(
        history: const [
          {'role': 'user', 'content': 'tap the screen'},
        ],
        lastUserText: 'tap the screen',
        systemPrompt: 'sys',
        bot: Bot.byId(Bot.phoneBotId),
        space: Space.byId('private'),
      );

      expect(result.finalText, 'Done.');
      final sent = brain.histories
          .expand((history) => history)
          .map((turn) => turn['content'] ?? '')
          .join('\n');
      expect(sent, contains('tap is not available for the Phone Bot.'));
    });
  });

  group('bot memory scoping', () {
    test('a bot fact is visible only in its own bot', () async {
      final memory = AgentMemoryService();
      Get.put(memory);
      await memory.remember('global fact');
      await memory.remember('phone fact',
          scope: MemoryFactScope.bot, botId: Bot.phoneBotId);
      await memory.remember('chat fact',
          scope: MemoryFactScope.bot, botId: Bot.chatBotId);

      expect(
        MemoryFactStore.forSpace(
          memory.factObjects.toList(),
          longTerm: true,
          readGlobal: true,
          botId: Bot.phoneBotId,
        ),
        ['global fact', 'phone fact'],
      );
      final phone = AgentService.withMemory('sys', memory,
          bot: Bot.byId(Bot.phoneBotId));
      expect(phone, contains('global fact'));
      expect(phone, contains('phone fact'));
      expect(phone, isNot(contains('chat fact')));
    });

    test('remember saves a bot fact under the bot id', () async {
      // Tools slice 4 — Phone Bot no longer loads the Memory tool bundle,
      // so it cannot remember; General Bot loads every tool bundle and
      // keeps the tool. The scoping itself is what this test proves.
      final memory = AgentMemoryService();
      Get.put(memory);
      Get.put<InferenceService>(InferenceService());
      final agent = AgentService();

      final result = await agent.executeTool(
        {'tool': 'remember', 'fact': 'prefers dark mode'},
        availability: ToolAvailability.all(),
        bot: Bot.byId(Bot.generalBotId),
      );

      expect(result, contains('Remembered'));
      expect(memory.factObjects.last.scope, MemoryFactScope.bot);
      expect(memory.factObjects.last.botId, Bot.generalBotId);
    });
  });
}
