import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/models/tool_bundle.dart';
import 'package:privatelm/services/agent_plan.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/context_builder.dart';
import 'package:privatelm/services/skill_file_parser.dart';
import 'package:privatelm/services/tool_availability.dart';
import 'package:privatelm/services/tool_registry.dart';

/// 2026-12-16 chain failures: research skill vs General Bot policy,
/// Qwen remember loop + claudeRun without a key, opencode context
/// overflow + guestShell choice + unparsed plan.
void main() {
  group('skill-tool alignment matrix', () {
    test('every built-in skill tool exists; General Bot can use the '
        'always-on core of each skill', () async {
      final slugs = [
        'diagnose-and-fix',
        'research-and-answer',
        'phone-task',
        'plan-and-execute',
        'create-image',
        'remember-and-recall',
      ];
      final generalPolicy = AgentService.policyToolsFor(
          Bot.byId(Bot.generalBotId), null, ToolBundle.builtIns);
      // Null policy = every tool (all bundles cover the registry).
      expect(generalPolicy, isNull,
          reason: 'General Bot with all bundles on must reach webSearch');
      for (final slug in slugs) {
        final text = await File('assets/skills/$slug/SKILL.md').readAsString();
        final skill = parseSkillFile(slug, text);
        for (final tool in skill.allowedTools) {
          expect(ToolRegistry.byName(tool), isNotNull,
              reason: '$slug names unknown tool $tool');
        }
      }
      // Research core tools are always-on availability.
      const avail = ToolAvailability();
      expect(avail.toolNames, containsAll(['webSearch', 'webFetch']));
    });

    test('stale stored Browser bundle cannot hide webSearch', () {
      // Simulate the pre-webSearch stored row through the union rule
      // getToolBundle applies: built-in tools always present.
      final builtIn = ToolBundle.byId(ToolBundle.browserToolBundleId)!;
      final stale = builtIn.copyWith(
          toolNames: ['guestBrowserNavigate', 'guestBrowserDump']);
      final tools = <String>[...builtIn.toolNames];
      for (final t in stale.toolNames) {
        if (!tools.contains(t)) tools.add(t);
      }
      expect(tools, containsAll(['webSearch', 'webFetch']));
    });
  });

  group('key-gated CLI tools', () {
    test('no key: claudeRun/opencodeRun never offered', () {
      const avail = ToolAvailability(guestReady: true);
      expect(avail.toolNames, isNot(contains('claudeRun')));
      expect(avail.toolNames, isNot(contains('opencodeRun')));
      final listed = ToolRegistry.available(avail).map((d) => d.name);
      expect(listed, isNot(contains('claudeRun')));
      expect(listed, contains('guestShell'));
    });

    test('key present: only that CLI is offered', () {
      const avail =
          ToolAvailability(guestReady: true, opencodeKeyReady: true);
      expect(avail.toolNames, contains('opencodeRun'));
      expect(avail.toolNames, isNot(contains('claudeRun')));
    });

    test('opencodeRun description disambiguates from guestShell', () {
      final oc = ToolRegistry.byName('opencodeRun')!;
      final sh = ToolRegistry.byName('guestShell')!;
      expect(oc.description, contains('coding'));
      expect(sh.description, contains('opencodeRun'));
    });
  });

  group('plan parser shapes (Gemma/Qwen garbles)', () {
    test('step/action/description keys instead of title', () {
      final plan = AgentPlan.tryParseJson(
          '{"goal":"research","steps":[{"step":"search the web",'
          '"tool":"webSearch"},{"action":"open result"}]}');
      expect(plan?.steps.length, 2);
      expect(plan?.steps.first.toolHint, 'webSearch');
    });

    test('wrapped plan, objective goal, steps as object', () {
      final plan = AgentPlan.tryParseJson(
          '{"plan":{"objective":"code","steps":{"1":"run opencode",'
          '"2":{"description":"verify","tool_hint":"opencodeRun"}}}}');
      expect(plan?.goal, 'code');
      expect(plan?.steps.length, 2);
      expect(plan?.steps.last.toolHint, 'opencodeRun');
    });

    test('comma slips: doubled, after bracket, missing between steps',
        () {
      final plan = AgentPlan.tryParseJson(
          '{"goal":"g",,"steps":[,{"title":"a"} {"title":"b"},]}');
      expect(plan?.steps.map((s) => s.text), ['a', 'b']);
    });

    test('stray comma in webSearch plan shape', () {
      final plan = AgentPlan.tryParseJson(
          '{"goal": "find flutter version", "steps": ['
          '{"id": 1, "title": "search", "toolHint": "webSearch",},'
          '{"id": 2, "title": "answer",}]}');
      expect(plan?.steps.length, 2);
    });
  });

  group('context budget fit', () {
    test('packet never exceeds budget; current turn kept', () {
      final packet = ContextBuilder.build(
        systemPrompt: 'S' * 8000,
        history: [
          for (var i = 0; i < 8; i++)
            {'role': 'user', 'content': 'turn $i ${'x' * 2000}'},
          {'role': 'user', 'content': 'current question'},
        ],
        maxEstimatedTokens: 1000,
      );
      expect(packet.estimatedTokens, lessThanOrEqualTo(1000));
      expect(packet.turns.last['content'], 'current question');
    });

    test('four skill blocks fit a 4096 window with reply reserve', () {
      final system = 'base ${'skill block. ' * 900} PLAN FORMAT TAIL';
      final packet = ContextBuilder.build(
        systemPrompt: system,
        history: [
          {'role': 'user', 'content': 'opencodeRun compute 2 plus 2'}
        ],
        maxEstimatedTokens: 4096 - 640 - 128,
      );
      expect(packet.estimatedTokens, lessThanOrEqualTo(3328));
      expect(packet.systemPrompt, contains('PLAN FORMAT TAIL'));
    });
  });

  group('intent: plain fact statement is chat, not a plan', () {
    test('favorite color statement and question classify chat', () {
      expect(IntentRouter.classify('My favorite color is teal'),
          AgentIntent.chat);
      expect(IntentRouter.classify('What is my favorite color?'),
          AgentIntent.chat);
    });
  });
}
