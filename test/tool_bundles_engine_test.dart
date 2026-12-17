import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/models/tool_bundle.dart';
import 'package:privatelm/models/space.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/tool_availability.dart';
import 'package:privatelm/services/tool_registry.dart';

/// Tools slice 4 — engine wiring: the agent loads ONLY the active
/// tool bundles' tools, and listTools lists only those. The tool bundle set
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
    dir = await Directory.systemTemp.createTemp('tool_bundles_engine_test');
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
    test('General loads every enabled tool bundle: all 30 registry tools',
        () {
      final active = AgentService.activeToolBundlesFor(
          Bot.byId(Bot.generalBotId), ToolBundle.builtIns);
      expect(active.map((s) => s.id).toList(),
          ToolBundle.builtIns.map((s) => s.id).toList());
      final tools = AgentService.toolBundleToolNames(active);
      expect(tools.length, ToolRegistry.all.length);
      expect(tools.toSet(),
          containsAll(ToolRegistry.all.map((d) => d.name)));
      expect(tools.first, 'listTools');
      // Nothing narrows: the policy stays "every tool" (null), so an
      // invented name still reaches the Unknown-tool message.
      expect(
          AgentService.policyToolsFor(
              Bot.byId(Bot.generalBotId), null, ToolBundle.builtIns),
          isNull);
    });

    test('Chat loads no tool bundles and has no tools', () {
      expect(
          AgentService.activeToolBundlesFor(
              Bot.byId(Bot.chatBotId), ToolBundle.builtIns),
          isEmpty);
      expect(AgentService.toolBundleToolNames(const []), isEmpty);
      expect(
          AgentService.policyToolsFor(
              Bot.byId(Bot.chatBotId), null, ToolBundle.builtIns),
          isEmpty);
    });

    test('Phone loads the phone tool bundle only', () {
      final active = AgentService.activeToolBundlesFor(
          Bot.byId(Bot.phoneBotId), ToolBundle.builtIns);
      expect(active.map((s) => s.id).toList(), [ToolBundle.phoneToolBundleId]);
      expect(AgentService.toolBundleToolNames(active), [
        'listTools',
        'now',
        'tap',
        'clickText',
        'swipe',
        'back',
        'home',
        'recents',
        'dumpScreen',
        'visionScreen',
        'openApp',
        'typeText',
        'prepareMessage',
        'scroll',
        'copyText',
        'setAlarm',
        'createReminder',
        'wirelessStatus',
        'wirelessShell',
      ]);
      expect(
          AgentService.policyToolsFor(
              Bot.byId(Bot.phoneBotId), null, ToolBundle.builtIns),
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
            'visionScreen',
            'openApp',
            'typeText',
            'prepareMessage',
            'scroll',
            'copyText',
            'setAlarm',
            'createReminder',
            'wirelessStatus',
            'wirelessShell',
          ]);
    });

    test('reconciling Phone Bot stored tools changes nothing effective',
        () {
      final phone = Bot.byId(Bot.phoneBotId);
      // Stored list is exactly its tool bundle tools + listTools.
      expect(phone.allowedTools,
          AgentService.toolBundleToolNames(AgentService.activeToolBundlesFor(
              phone, ToolBundle.builtIns)));
      // Effective tools are identical to the pre-reconciliation
      // list (browser tools + remember): the tool bundle filter dropped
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
        'visionScreen',
        'openApp',
        'typeText',
        'prepareMessage',
        'scroll',
        'copyText',
        'setAlarm',
        'createReminder',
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
          AgentService.policyToolsFor(phone, null, ToolBundle.builtIns),
          AgentService.policyToolsFor(before, null, ToolBundle.builtIns));
      expect(
          AgentService.policyToolsFor(
              phone, Space.byId('private'), ToolBundle.builtIns),
          AgentService.policyToolsFor(
              before, Space.byId('private'), ToolBundle.builtIns));
    });

    test('General intersected with the Private space allow-list', () {
      final policy = AgentService.policyToolsFor(
          Bot.byId(Bot.generalBotId),
          Space.byId('private'),
          ToolBundle.builtIns);
      // Private allows only listTools + file reads/writes/search.
      expect(policy, ['listTools', 'guestRead', 'guestWrite', 'guestList', 'guestSearch']);
      expect(policy, isNot(contains('tap')));
      expect(policy, isNot(contains('guestShell')));
    });

    test('Phone intersected with the Private space: listTools only',
        () {
      // Phone allows tap, Private does not; the file tools Private
      // allows are not in the phone tool bundle. Only the entry point
      // survives the three-way intersection.
      expect(
          AgentService.policyToolsFor(Bot.byId(Bot.phoneBotId),
              Space.byId('private'), ToolBundle.builtIns),
          ['listTools']);
    });

    test('rename equivalence: policyToolsFor per bot matches the known expectations',
        () {
      // Part A rename (Skill -> ToolBundle) changed names only: the
      // tool universe per bot must equal the expectations the
      // pre-rename tests asserted — General every tool, Chat none,
      // Phone exactly its phone tools + listTools.
      expect(
          AgentService.policyToolsFor(
              Bot.byId(Bot.generalBotId), null, ToolBundle.builtIns),
          isNull);
      expect(
          AgentService.policyToolsFor(
              Bot.byId(Bot.chatBotId), null, ToolBundle.builtIns),
          isEmpty);
      expect(
          AgentService.policyToolsFor(
              Bot.byId(Bot.phoneBotId), null, ToolBundle.builtIns),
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
            'visionScreen',
            'openApp',
            'typeText',
            'prepareMessage',
            'scroll',
            'copyText',
            'setAlarm',
            'createReminder',
            'wirelessStatus',
            'wirelessShell',
          ]);
    });
  });

  group('a disabled tool bundle contributes nothing', () {
    test('pure: General without the Browser tool bundle loses its tools',
        () {
      final stored = [
        for (final s in ToolBundle.builtIns)
          s.id == ToolBundle.browserToolBundleId
              ? s.copyWith(enabled: false)
              : s,
      ];
      final active =
          AgentService.activeToolBundlesFor(Bot.byId(Bot.generalBotId), stored);
      expect(active.map((s) => s.id),
          isNot(contains(ToolBundle.browserToolBundleId)));
      final tools = AgentService.toolBundleToolNames(active);
      expect(tools, isNot(contains('guestBrowserNavigate')));
      expect(tools, contains('tap'));
    });

    test('engine: a stored Browser-off override hides the browser',
        () async {
      final browser = ToolBundle.byId(ToolBundle.browserToolBundleId)!;
      await hive.saveToolBundle(browser.copyWith(enabled: false));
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

  group("a custom tool bundle's tools are included when assigned", () {
    test('pure: the custom tool bundle resolves through the stored list',
        () {
      const custom = ToolBundle(
        id: 'skill_custom_ab12cd34',
        name: 'Test Files',
        description: 'Test.',
        category: ToolCategory.files,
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
        toolBundleIds: [custom.id],
        isBuiltIn: false,
      );
      final stored = [...ToolBundle.builtIns, custom];
      expect(
          AgentService.activeToolBundlesFor(bot, stored).map((s) => s.id),
          [custom.id]);
      expect(AgentService.toolBundleToolNames(
              AgentService.activeToolBundlesFor(bot, stored)),
          ['listTools', 'guestShell']);
    });

    test('engine: a stored custom tool bundle loads for its bot', () async {
      final toolBundle = await hive.createToolBundle(
        name: 'Test Files',
        category: ToolCategory.files,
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
        toolBundleIds: [toolBundle.id],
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

  group("tool bundle cards ride the run's system prompt", () {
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
      expect(prompt, contains('Use the Phone Control tool bundle.'));
      expect(prompt, isNot(contains('Use the Browser tool bundle.')));
      expect(
        prompt.indexOf('Use the Phone Control tool bundle.'),
        greaterThan(prompt.indexOf('You are the Phone Bot.')),
      );
      expect(
        prompt.indexOf('Use the Phone Control tool bundle.'),
        lessThan(prompt.indexOf('Phone tools exist')),
      );
      // The frozen prompt is intact: pointer + plan format.
      expect(prompt, contains('{"tool":"listTools"}'));
      expect(prompt, contains('Plans — if a request needs more than one action'));
    });

    test('General: all five tool bundle cards', () async {
      final prompt = await runSystemPrompt(Bot.byId(Bot.generalBotId));
      for (final toolBundle in ToolBundle.builtIns) {
        expect(prompt, contains('Use the ${toolBundle.name} tool bundle.'));
      }
      expect(prompt, contains('{"tool":"listTools"}'));
    });
  });

  group('Chat fast path still skips the tool loop', () {
    test('Chat Bot is a no-tools bot by construction', () {
      final chat = Bot.byId(Bot.chatBotId);
      expect(chat.isChatBot, isTrue);
      expect(AgentService.activeToolBundlesFor(chat, ToolBundle.builtIns), isEmpty);
      expect(AgentService.toolBundleToolNames(const []), isEmpty);
      expect(AgentService.policyToolsFor(chat, null, ToolBundle.builtIns),
          isEmpty);
    });
    // The chat-level skip (sendMessage never enters runToolLoop for
    // Chat Bot) is covered by bot_chat_fast_path_test, run as a
    // neighbour of this file.
  });
}
