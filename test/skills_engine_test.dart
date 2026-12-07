import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/models/skill.dart';
import 'package:privatelm/models/space.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/tool_availability.dart';
import 'package:privatelm/services/tool_registry.dart';

/// Skills slice 4 — engine wiring: the agent loads ONLY the active
/// skills' tools, and listTools lists only those. The skill set
/// narrows the run's tool universe before any other policy, so the
/// bot and space intersections can only narrow further, never widen.
/// A tool outside the effective set is refused exactly like a
/// bot-forbidden one, with the same message.
class _RecordingBrain extends InferenceService {
  _RecordingBrain(this.replies);

  final List<String> replies;
  final systemPrompts = <String>[];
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
    systemPrompts.add(systemPrompt ?? '');
    if (_next >= replies.length) return 'Done.';
    return replies[_next++];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  late Directory dir;
  late HiveService hive;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('skills_engine_test');
    Hive.init(dir.path);
    hive = await HiveService().init();
    Get.put(hive);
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

  group('effective tools — pure resolution', () {
    test('General loads every enabled skill: all 30 registry tools',
        () {
      final active = AgentService.activeSkillsFor(
          Bot.byId(Bot.generalBotId), Skill.builtIns);
      expect(active.map((s) => s.id).toList(),
          Skill.builtIns.map((s) => s.id).toList());
      final tools = AgentService.skillToolNames(active);
      expect(tools.length, ToolRegistry.all.length);
      expect(tools.toSet(),
          containsAll(ToolRegistry.all.map((d) => d.name)));
      expect(tools.first, 'listTools');
      // Nothing narrows: the policy stays "every tool" (null), so an
      // invented name still reaches the Unknown-tool message.
      expect(
          AgentService.policyToolsFor(
              Bot.byId(Bot.generalBotId), null, Skill.builtIns),
          isNull);
    });

    test('Chat loads no skills and has no tools', () {
      expect(
          AgentService.activeSkillsFor(
              Bot.byId(Bot.chatBotId), Skill.builtIns),
          isEmpty);
      expect(AgentService.skillToolNames(const []), isEmpty);
      expect(
          AgentService.policyToolsFor(
              Bot.byId(Bot.chatBotId), null, Skill.builtIns),
          isEmpty);
    });

    test('Phone loads the phone skill only', () {
      final active = AgentService.activeSkillsFor(
          Bot.byId(Bot.phoneBotId), Skill.builtIns);
      expect(active.map((s) => s.id).toList(), [Skill.phoneSkillId]);
      expect(AgentService.skillToolNames(active), [
        'listTools',
        'now',
        'tap',
        'clickText',
        'swipe',
        'back',
        'home',
        'recents',
        'dumpScreen',
        'wirelessStatus',
        'wirelessShell',
      ]);
      expect(
          AgentService.policyToolsFor(
              Bot.byId(Bot.phoneBotId), null, Skill.builtIns),
          [
            'listTools',
            'now',
            'tap',
            'clickText',
            'swipe',
            'back',
            'home',
            'recents',
            'dumpScreen',
            'wirelessStatus',
            'wirelessShell',
          ]);
    });

    test('reconciling Phone Bot stored tools changes nothing effective',
        () {
      final phone = Bot.byId(Bot.phoneBotId);
      // Stored list is exactly its skill tools + listTools.
      expect(phone.allowedTools,
          AgentService.skillToolNames(AgentService.activeSkillsFor(
              phone, Skill.builtIns)));
      // Effective tools are identical to the pre-reconciliation
      // list (browser tools + remember): the skill filter dropped
      // them either way, so removing them from storage is a no-op
      // for the engine — with no space, and with the Private space.
      final before = phone.copyWith(allowedTools: const [
        'listTools',
        'now',
        'remember',
        'tap',
        'clickText',
        'swipe',
        'back',
        'home',
        'recents',
        'dumpScreen',
        'wirelessStatus',
        'wirelessShell',
        'guestBrowserNavigate',
        'guestBrowserClick',
        'guestBrowserType',
        'guestBrowserScroll',
        'guestBrowserDump',
        'guestBrowserBack',
        'guestBrowserForward',
        'guestBrowserScreenshot',
      ]);
      expect(
          AgentService.policyToolsFor(phone, null, Skill.builtIns),
          AgentService.policyToolsFor(before, null, Skill.builtIns));
      expect(
          AgentService.policyToolsFor(
              phone, Space.byId('private'), Skill.builtIns),
          AgentService.policyToolsFor(
              before, Space.byId('private'), Skill.builtIns));
    });

    test('General intersected with the Private space allow-list', () {
      final policy = AgentService.policyToolsFor(
          Bot.byId(Bot.generalBotId),
          Space.byId('private'),
          Skill.builtIns);
      // Private allows only listTools + file reads/writes/search.
      expect(policy, ['listTools', 'guestRead', 'guestWrite', 'guestList', 'guestSearch']);
      expect(policy, isNot(contains('tap')));
      expect(policy, isNot(contains('guestShell')));
    });

    test('Phone intersected with the Private space: listTools only',
        () {
      // Phone allows tap, Private does not; the file tools Private
      // allows are not in the phone skill. Only the entry point
      // survives the three-way intersection.
      expect(
          AgentService.policyToolsFor(Bot.byId(Bot.phoneBotId),
              Space.byId('private'), Skill.builtIns),
          ['listTools']);
    });
  });

  group('a disabled skill contributes nothing', () {
    test('pure: General without the Browser skill loses its tools',
        () {
      final stored = [
        for (final s in Skill.builtIns)
          s.id == Skill.browserSkillId
              ? s.copyWith(enabled: false)
              : s,
      ];
      final active =
          AgentService.activeSkillsFor(Bot.byId(Bot.generalBotId), stored);
      expect(active.map((s) => s.id),
          isNot(contains(Skill.browserSkillId)));
      final tools = AgentService.skillToolNames(active);
      expect(tools, isNot(contains('guestBrowserNavigate')));
      expect(tools, contains('tap'));
    });

    test('engine: a stored Browser-off override hides the browser',
        () async {
      final browser = Skill.byId(Skill.browserSkillId)!;
      await hive.saveSkill(browser.copyWith(enabled: false));
      final listed = await AgentService().executeTool(
        {'tool': 'listTools'},
        availability: ToolAvailability.all(),
        bot: Bot.byId(Bot.generalBotId),
      );
      expect(listed, isNot(contains('guestBrowserNavigate')));
      expect(listed, isNot(contains('guestBrowserDump')));
      expect(listed, contains('"tool":"tap"'));
    });
  });

  group("a custom skill's tools are included when assigned", () {
    test('pure: the custom skill resolves through the stored list',
        () {
      const custom = Skill(
        id: 'skill_custom_ab12cd34',
        name: 'Test Files',
        description: 'Test.',
        category: SkillCategory.files,
        systemCard: 'Test.',
        toolNames: ['guestShell'],
        isBuiltIn: false,
      );
      final bot = Bot(
        id: 'bot_custom_test',
        name: 'Test Bot',
        description: 'Test.',
        kind: BotKind.general,
        icon: 'general',
        systemCard: 'Test.',
        allowedTools: null,
        skillIds: [custom.id],
        isBuiltIn: false,
      );
      final stored = [...Skill.builtIns, custom];
      expect(
          AgentService.activeSkillsFor(bot, stored).map((s) => s.id),
          [custom.id]);
      expect(AgentService.skillToolNames(
              AgentService.activeSkillsFor(bot, stored)),
          ['listTools', 'guestShell']);
    });

    test('engine: a stored custom skill loads for its bot', () async {
      final skill = await hive.createSkill(
        name: 'Test Files',
        category: SkillCategory.files,
        toolNames: ['guestShell'],
      );
      final bot = Bot(
        id: 'bot_custom_test',
        name: 'Test Bot',
        description: 'Test.',
        kind: BotKind.general,
        icon: 'general',
        systemCard: 'Test.',
        allowedTools: null,
        skillIds: [skill.id],
        isBuiltIn: false,
      );
      final listed = await AgentService().executeTool(
        {'tool': 'listTools'},
        availability: ToolAvailability.all(),
        bot: bot,
      );
      expect(listed, contains('"tool":"guestShell"'));
      expect(listed, isNot(contains('"tool":"tap"')));
    });
  });

  group('listTools lists only the effective tools', () {
    test('Phone lists phone tools, never browser or file tools',
        () async {
      final listed = await AgentService().executeTool(
        {'tool': 'listTools'},
        availability: ToolAvailability.all(),
        bot: Bot.byId(Bot.phoneBotId),
      );
      expect(listed, contains('"tool":"tap"'));
      expect(listed, contains('"tool":"dumpScreen"'));
      expect(listed, contains('"tool":"wirelessStatus"'));
      expect(listed, isNot(contains('guestBrowserNavigate')));
      expect(listed, isNot(contains('guestShell')));
      expect(listed, isNot(contains('remember')));
    });

    test('a Browser tool is refused for the Phone Bot, same message',
        () async {
      final result = await AgentService().executeTool(
        {'tool': 'guestBrowserNavigate', 'url': 'https://example.com'},
        availability: ToolAvailability.all(),
        bot: Bot.byId(Bot.phoneBotId),
      );
      expect(result,
          'guestBrowserNavigate is not available for the Phone Bot.');
    });

    test('remember is refused for the Phone Bot', () async {
      final result = await AgentService().executeTool(
        {'tool': 'remember', 'fact': 'prefers dark mode'},
        availability: ToolAvailability.all(),
        bot: Bot.byId(Bot.phoneBotId),
      );
      expect(result, 'remember is not available for the Phone Bot.');
    });

    test('an invented name still reaches the Unknown-tool message',
        () async {
      final result = await AgentService().executeTool(
        {'tool': 'nope'},
        availability: ToolAvailability.all(),
        bot: Bot.byId(Bot.generalBotId),
      );
      expect(result, contains('Unknown tool "nope"'));
      expect(result, contains('listTools'));
    });
  });

  group('listTools payload shrinks', () {
    test('Phone-only is strictly smaller than all-tools', () async {
      final all = await AgentService().executeTool(
        {'tool': 'listTools'},
        availability: ToolAvailability.all(),
      );
      final phone = await AgentService().executeTool(
        {'tool': 'listTools'},
        availability: ToolAvailability.all(),
        bot: Bot.byId(Bot.phoneBotId),
      );
      expect(phone.length, lessThan(all.length));
      expect(phone, contains('"tool":"tap"'));
      expect(phone, isNot(contains('guestBrowserNavigate')));
    });
  });

  group("skill cards ride the run's system prompt", () {
    Future<String> runSystemPrompt(Bot bot) async {
      final brain = _RecordingBrain(['Done.']);
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);
      final agent = AgentService();
      await agent.runToolLoop(
        history: const [
          {'role': 'user', 'content': 'hello'},
        ],
        lastUserText: 'hello',
        systemPrompt: 'You are the ${bot.name}.\n${bot.systemCard}',
        bot: bot,
      );
      return brain.systemPrompts.first;
    }

    test('Phone: only its own card, after the bot card', () async {
      final prompt = await runSystemPrompt(Bot.byId(Bot.phoneBotId));
      expect(prompt, contains('Use the Phone Control skill.'));
      expect(prompt, isNot(contains('Use the Browser skill.')));
      expect(
        prompt.indexOf('Use the Phone Control skill.'),
        greaterThan(prompt.indexOf('You are the Phone Bot.')),
      );
      expect(
        prompt.indexOf('Use the Phone Control skill.'),
        lessThan(prompt.indexOf('Phone tools exist')),
      );
      // The frozen prompt is intact: pointer + plan format.
      expect(prompt, contains('{"tool":"listTools"}'));
      expect(prompt, contains('Plans — if a request needs more than one action'));
    });

    test('General: all five skill cards', () async {
      final prompt = await runSystemPrompt(Bot.byId(Bot.generalBotId));
      for (final skill in Skill.builtIns) {
        expect(prompt, contains('Use the ${skill.name} skill.'));
      }
      expect(prompt, contains('{"tool":"listTools"}'));
    });
  });

  group('Chat fast path still skips the tool loop', () {
    test('Chat Bot is a no-tools bot by construction', () {
      final chat = Bot.byId(Bot.chatBotId);
      expect(chat.isChatBot, isTrue);
      expect(AgentService.activeSkillsFor(chat, Skill.builtIns), isEmpty);
      expect(AgentService.skillToolNames(const []), isEmpty);
      expect(AgentService.policyToolsFor(chat, null, Skill.builtIns),
          isEmpty);
    });
    // The chat-level skip (sendMessage never enters runToolLoop for
    // Chat Bot) is covered by bot_chat_fast_path_test, run as a
    // neighbour of this file.
  });
}
