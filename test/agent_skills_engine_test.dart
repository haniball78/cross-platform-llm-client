import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/models/agent_skill.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/models/tool_bundle.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/app_log_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/tool_availability.dart';

/// Agent skills, Part B — engine wiring: at run start, AFTER the
/// tool universe is computed, the selected skills' instruction
/// blocks are appended to the system prompt (after the tool-bundle
/// cards, which stay exactly as they are). Only enabled skills
/// whose triggers match the task load; a skill NEVER widens the
/// tool universe — a selected skill naming a tool outside the
/// run's available set leaves that tool unavailable.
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
    dir = await Directory.systemTemp.createTemp('agent_skills_engine_test');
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

  Future<String> runSystemPrompt(Bot bot, String task) async {
    final brain = _RecordingBrain(['Done.']);
    brain.isModelLoaded.value = true;
    Get.put<InferenceService>(brain);
    final agent = AgentService();
    await agent.runToolLoop(
      history: [
        {'role': 'user', 'content': task},
      ],
      lastUserText: task,
      systemPrompt: 'You are the ${bot.name}.\n${bot.systemCard}',
      bot: bot,
    );
    return brain.systemPrompts.first;
  }

  group('skill blocks ride the run prompt', () {
    test('a matching task loads its skill block, after the tool cards',
        () async {
      final prompt = await runSystemPrompt(
          Bot.byId(Bot.generalBotId), 'fix the crash in the build');
      expect(prompt, contains('Skill: Diagnose and Fix.'));
      expect(prompt, contains('Read the exact failure first'));
      // Only the matching skill loads — not the whole catalog.
      expect(prompt, isNot(contains('Skill: Research and Answer.')));
      expect(prompt, isNot(contains('Skill: Create an Image.')));
      // After the tool-bundle cards, before the tools pointer.
      expect(
        prompt.indexOf('Skill: Diagnose and Fix.'),
        greaterThan(prompt.indexOf('Use the CLI Coders tool bundle.')),
      );
      expect(
        prompt.indexOf('Skill: Diagnose and Fix.'),
        lessThan(prompt.indexOf('Phone tools exist')),
      );
    });

    test('a task with no match loads no skill block', () async {
      final prompt =
          await runSystemPrompt(Bot.byId(Bot.generalBotId), 'hello there');
      expect(prompt, isNot(contains('Skill:')));
      // The tool-bundle cards are untouched.
      expect(prompt, contains('Use the Phone Control tool bundle.'));
    });

    test('a disabled skill never loads, even when the task matches',
        () async {
      final diagnose = hive.getAgentSkill(AgentSkill.diagnoseAndFixSkillId)!;
      await hive.saveAgentSkill(diagnose.copyWith(enabled: false));
      final prompt = await runSystemPrompt(
          Bot.byId(Bot.generalBotId), 'fix the crash in the build');
      expect(prompt, isNot(contains('Skill: Diagnose and Fix.')));
    });

    test('a custom skill loads by its triggers', () async {
      await hive.createAgentSkill(
        name: 'Zebra Routine',
        category: AgentSkillCategory.planning,
        triggers: ['zebra'],
        instructions: 'Always stripe the zebra twice.',
      );
      final prompt = await runSystemPrompt(
          Bot.byId(Bot.generalBotId), 'do the zebra thing');
      expect(prompt, contains('Skill: Zebra Routine.'));
      expect(prompt, contains('Always stripe the zebra twice.'));
    });
  });

  group('selection is logged, one line per run', () {
    test('a matching task logs the loaded skill names', () async {
      final log = AppLogService();
      Get.put<AppLogService>(log);
      await runSystemPrompt(
          Bot.byId(Bot.generalBotId), 'fix the crash in the build');
      final lines = log.entries.map((e) => e.message).toList();
      expect(lines, contains('Skills loaded for run: Diagnose and Fix'));
    });

    test('a task with no match logs none', () async {
      final log = AppLogService();
      Get.put<AppLogService>(log);
      await runSystemPrompt(Bot.byId(Bot.generalBotId), 'hello there');
      final lines = log.entries.map((e) => e.message).toList();
      expect(lines, contains('Skills loaded for run: none'));
    });
  });

  group('a skill never widens the tool universe', () {
    test('Phone Bot + diagnose skill: skill does not load, guestShell '
        'stays out', () async {
      // The diagnose skill names guestShell/guestRead/opencodeRun —
      // all outside the Phone Bot's universe. Since the 2026-12-16
      // alignment fix the skill block does NOT load for a bot that
      // cannot use any tool it names (instructing unavailable tools
      // caused the research failure), and the tools stay out.
      final prompt = await runSystemPrompt(
          Bot.byId(Bot.phoneBotId), 'fix the crash on my phone');
      expect(prompt, isNot(contains('Skill: Diagnose and Fix.')));

      final policy = AgentService.policyToolsFor(
          Bot.byId(Bot.phoneBotId), null, ToolBundle.builtIns)!;
      expect(policy, isNot(contains('guestShell')));
      expect(policy, isNot(contains('guestRead')));
      expect(policy, isNot(contains('opencodeRun')));

      final listed = await AgentService().executeTool(
        {'tool': 'listTools'},
        availability: ToolAvailability.all(),
        bot: Bot.byId(Bot.phoneBotId),
      );
      expect(listed, isNot(contains('guestShell')));
      expect(listed, contains('"tool":"tap"'));

      // And the tool itself is still refused for the Phone Bot.
      final refused = await AgentService().executeTool(
        {'tool': 'guestShell', 'command': 'ls'},
        availability: ToolAvailability.all(),
        bot: Bot.byId(Bot.phoneBotId),
      );
      expect(refused, 'guestShell is not available for the Phone Bot.');
    });
  });
}
