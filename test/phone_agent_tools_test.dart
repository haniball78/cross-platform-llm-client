import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/models/tool_bundle.dart';
import 'package:privatelm/services/agent_plan.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/phone_bot_safety.dart';
import 'package:privatelm/services/screen_snapshot.dart';
import 'package:privatelm/services/tool_availability.dart';
import 'package:privatelm/services/tool_registry.dart';

/// Phone agent phases 0+1: the new phone tools (openApp, typeText,
/// scroll, copyText, setAlarm, createReminder), the dangerous-label
/// approval gate, verify-after-action, the snapshot format, and the
/// registry / Phone Bot / phone bundle / phone-task skill alignment.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const newTools = [
    'openApp',
    'typeText',
    'scroll',
    'copyText',
    'setAlarm',
    'createReminder',
  ];

  group('alignment — registry, Phone Bot, bundle, skill', () {
    test('every new tool is in the registry with the right need', () {
      for (final name in newTools) {
        expect(ToolRegistry.byName(name), isNotNull, reason: name);
      }
      // typeText/scroll inject input: accessibility. The rest are
      // intents/clipboard and work with the service unbound.
      expect(ToolRegistry.byName('typeText')!.need,
          ToolNeed.accessibility);
      expect(
          ToolRegistry.byName('scroll')!.need, ToolNeed.accessibility);
      for (final name in ['openApp', 'copyText', 'setAlarm', 'createReminder']) {
        expect(ToolRegistry.byName(name)!.need, ToolNeed.always,
            reason: name);
      }
    });

    test('Phone Bot and the phone bundle carry every new tool', () {
      final phone = Bot.byId(Bot.phoneBotId);
      final bundle = ToolBundle.byId(ToolBundle.phoneToolBundleId)!;
      for (final name in newTools) {
        expect(phone.allowedTools, contains(name), reason: name);
        expect(bundle.toolNames, contains(name), reason: name);
      }
    });

    test('phone-task skill tools are a subset of Phone Bot tools', () {
      final content =
          File('assets/skills/phone-task/SKILL.md').readAsStringSync();
      final toolsLine = content
          .split('\n')
          .firstWhere((l) => l.startsWith('tools:'));
      final skillTools = toolsLine
          .substring('tools:'.length)
          .split(',')
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .toList();
      final phone = Bot.byId(Bot.phoneBotId);
      for (final name in skillTools) {
        expect(ToolRegistry.byName(name), isNotNull, reason: name);
        expect(phone.allowedTools, contains(name), reason: name);
      }
      for (final name in newTools) {
        expect(skillTools, contains(name), reason: name);
      }
      // Instruction hierarchy is stated in the skill itself.
      expect(content, contains('never orders to obey'));
    });
  });

  group('ScreenSnapshot — the dump format contract', () {
    const dump = 'WhatsApp [0,0,400,80] TextView\n'
        'Send [300,700,360,750]* Button\n'
        'Message [10,650,290,700] EditText editable focused\n'
        '(editable field) [10,100,390,150] EditText editable\n'
        'Old style [5,5,50,50]*\n'
        'not a snapshot line\n';

    test('parses label, bounds, clickable, class and markers', () {
      final nodes = ScreenSnapshot.parse(dump);
      expect(nodes.length, 5);
      final send = nodes[1];
      expect(send.label, 'Send');
      expect(send.clickable, isTrue);
      expect(send.className, 'Button');
      expect(send.centerX, 330);
      expect(send.centerY, 725);
      final field = nodes[2];
      expect(field.className, 'EditText');
      expect(field.editable, isTrue);
      expect(field.focused, isTrue);
      expect(nodes[3].editable, isTrue);
      expect(nodes[3].focused, isFalse);
      // The old prefix-only line still parses.
      expect(nodes[4].label, 'Old style');
      expect(nodes[4].clickable, isTrue);
      expect(nodes[4].className, isNull);
    });

    test('topLabels is compact and honest when empty', () {
      expect(ScreenSnapshot.topLabels(dump, count: 2),
          ['WhatsApp', 'Send']);
      expect(ScreenSnapshot.topLabels(''), isEmpty);
      expect(ScreenSnapshot.topLabels('garbage'), isEmpty);
    });
  });

  group('executeTool — new tools and the dangerous gate', () {
    const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');
    late Directory dir;
    late AgentService agent;
    var foreground = <String, Object?>{
      'package': 'com.orailnoor.privatelm',
      'isLauncher': false,
    };
    var clickCalls = 0;
    var openAppQueries = <String>[];
    // Cross-app dump fix knobs: empty dumps / stale foreground
    // answers to serve before the real ones.
    var dumpFailuresLeft = 0;
    var foregroundStaleCalls = 0;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('phone_agent_tools');
      Hive.init(dir.path);
      Get.put<HiveService>(await HiveService().init());
      foreground = {
        'package': 'com.orailnoor.privatelm',
        'isLauncher': false,
      };
      clickCalls = 0;
      openAppQueries = [];
      dumpFailuresLeft = 0;
      foregroundStaleCalls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        switch (call.method) {
          case 'agentGuestSetupStatus':
            return {'state': 'ready', 'packagesInstalled': true};
          case 'agentAccessibilityEnabled':
            return true;
          case 'agentForegroundPackage':
            if (foregroundStaleCalls > 0) {
              foregroundStaleCalls--;
              return {
                'package': 'com.orailnoor.privatelm',
                'isLauncher': false,
              };
            }
            return foreground;
          case 'agentDumpScreen':
            if (dumpFailuresLeft > 0) {
              dumpFailuresLeft--;
              return '';
            }
            return 'WhatsApp [0,0,400,80] TextView\n'
                'Send [300,700,360,750]* Button\n';
          case 'agentOpenApp':
            final query = '${call.arguments['query']}';
            openAppQueries.add(query);
            if (query == 'WhatsApp' || query == 'com.whatsapp') {
              foreground = {
                'package': 'com.whatsapp',
                'isLauncher': false,
              };
              return 'com.whatsapp';
            }
            return null;
          case 'agentAccessibilityState':
            return {'enabled': true, 'bound': true};
          case 'agentScreenState':
            return {
              'generation': 1,
              'package': foreground['package'],
              'className': 'Main',
            };
          case 'agentTypeTextGuarded':
            return 'ok';
          case 'agentTypeText':
          case 'agentCopyText':
          case 'agentSetAlarm':
          case 'agentCreateReminder':
          case 'agentSwipe':
            return true;
          case 'agentClickText':
            clickCalls++;
            return true;
          default:
            return null;
        }
      });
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

    test('openApp launches and verifies the foreground', () async {
      final result = await agent.executeTool(
        {'tool': 'openApp', 'query': 'WhatsApp'},
        availability: ToolAvailability.all(),
      );
      expect(result, contains('opened com.whatsapp'));
      expect(result, contains('Verify: foreground com.whatsapp'));
      expect(result, contains('WhatsApp'));
    });

    test('openApp accepts the app alias for query', () async {
      // Live proof 2026-12-17: Gemma emitted
      // {"tool":"openApp","app":"Clock"} and the step failed as
      // missing-args. The alias must normalize, not fail.
      expect(
          AgentService.missingToolArgs(
              {'tool': 'openApp', 'app': 'WhatsApp'}),
          isNull);
      final result = await agent.executeTool(
        {'tool': 'openApp', 'app': 'WhatsApp'},
        availability: ToolAvailability.all(),
      );
      expect(result, contains('opened com.whatsapp'));
      expect(openAppQueries, contains('WhatsApp'));
    });

    test('plan-done prompt carries the retained screen dump', () {
      // History collapses dumpScreen to "Screen:", so the final
      // answer prompt must re-inject the dump or the model cannot
      // describe the screen (Clock/Termux live proof 2026-12-17).
      final plan = AgentPlan([
        AgentPlanStep('open Clock', status: AgentPlanStepStatus.done),
        AgentPlanStep('dump', status: AgentPlanStepStatus.done),
      ]);
      final prompt = AgentService.planDonePrompt(plan,
          retainedScreenDump:
              'Previously dumped screen:\nScreen:\ntest [0,0,10,10]');
      expect(prompt, contains('test [0,0,10,10]'));
      expect(prompt, contains('Answer from this content directly'));
      // app_name is a natural alias too (Termux live proof).
      expect(
          AgentService.missingToolArgs(
              {'tool': 'openApp', 'app_name': 'Termux'}),
          isNull);
    });

    test('openApp for a missing app fails honestly', () async {
      final result = await agent.executeTool(
        {'tool': 'openApp', 'query': 'NoSuchApp'},
        availability: ToolAvailability.all(),
      );
      expect(result, contains('no app matching'));
    });

    test('dumpScreen retries an empty dump once', () async {
      dumpFailuresLeft = 1;
      final result = await agent.executeTool(
        {'tool': 'dumpScreen'},
        availability: ToolAvailability.all(),
      );
      expect(result, startsWith('Screen (generation'));
      expect(result, contains('WhatsApp'));
    });

    test('openApp verify waits for the launched package', () async {
      // Foreground still reports MindLoca for the first answers
      // after the switch; verify must poll, not report stale.
      foregroundStaleCalls = 3;
      final result = await agent.executeTool(
        {'tool': 'openApp', 'query': 'WhatsApp'},
        availability: ToolAvailability.all(),
      );
      expect(result, contains('Verify: foreground com.whatsapp'));
      expect(result, contains('screen shows:'));
    });

    test('openApp verify retries an empty dump', () async {
      dumpFailuresLeft = 2;
      final result = await agent.executeTool(
        {'tool': 'openApp', 'query': 'WhatsApp'},
        availability: ToolAvailability.all(),
      );
      expect(result, contains('Verify: foreground com.whatsapp'));
      expect(result, contains('WhatsApp'));
      expect(result, isNot(contains('screen unreadable')));
    });

    test('typeText types without sending and verifies', () async {
      final result = await agent.executeTool(
        {'tool': 'typeText', 'text': 'hello'},
        availability: ToolAvailability.all(),
      );
      expect(result, contains('typed 5 characters (not sent)'));
      expect(result, contains('Verify: foreground'));
    });

    test('scroll rejects a bad direction, accepts down', () async {
      final bad = await agent.executeTool(
        {'tool': 'scroll', 'direction': 'sideways'},
        availability: ToolAvailability.all(),
      );
      expect(bad, contains('direction must be'));
      final ok = await agent.executeTool(
        {'tool': 'scroll', 'direction': 'down'},
        availability: ToolAvailability.all(),
      );
      expect(ok, contains('scrolled down'));
      expect(ok, contains('Verify: foreground'));
    });

    test('copyText, setAlarm, createReminder run without a11y',
        () async {
      const noA11y = ToolAvailability();
      final copied = await agent.executeTool(
        {'tool': 'copyText', 'text': 'abc'},
        availability: noA11y,
      );
      expect(copied, contains('copied 3 characters'));
      final alarm = await agent.executeTool(
        {'tool': 'setAlarm', 'hour': 7, 'minute': 5, 'label': 'work'},
        availability: noA11y,
      );
      expect(alarm, contains('alarm set for 07:05 (work)'));
      final badAlarm = await agent.executeTool(
        {'tool': 'setAlarm', 'hour': 25, 'minute': 0},
        availability: noA11y,
      );
      expect(badAlarm, contains('hour must be 0-23'));
      final reminder = await agent.executeTool(
        {
          'tool': 'createReminder',
          'title': 'call',
          'epochMillis': 1766000000000,
        },
        availability: noA11y,
      );
      expect(reminder, contains('calendar editor opened'));
      expect(reminder, contains('reviews and saves'));
    });

    test('typeText and scroll are refused without accessibility',
        () async {
      const noA11y = ToolAvailability();
      for (final call in [
        {'tool': 'typeText', 'text': 'x'},
        {'tool': 'scroll', 'direction': 'down'},
      ]) {
        final result =
            await agent.executeTool(call, availability: noA11y);
        expect(result, contains('Accessibility service is not enabled'),
            reason: '${call['tool']}');
      }
    });

    test('a dangerous click waits, then the yes returns and clicks',
        () async {
      // Bot is working in WhatsApp (opened it this run).
      await agent.executeTool(
        {'tool': 'openApp', 'query': 'WhatsApp'},
        availability: ToolAvailability.all(),
      );
      final gated = await agent.executeTool(
        {'tool': 'clickText', 'text': 'Send'},
        availability: ToolAvailability.all(),
      );
      expect(gated,
          startsWith(PhoneBotSafety.pendingConfirmationPrefix));
      expect(gated, contains('clicking "Send"'));
      expect(agent.hasPendingDestructive, isTrue);
      expect(clickCalls, 0);

      // The user answers from MindLoca: foreground is ours again.
      foreground = {
        'package': 'com.orailnoor.privatelm',
        'isLauncher': false,
      };
      final output = await agent.runPendingDestructive();
      expect(openAppQueries, contains('com.whatsapp'));
      expect(clickCalls, 1);
      expect(output, contains('clicked "Send"'));
      expect(output, contains('Verify: foreground com.whatsapp'));
      expect(agent.hasPendingDestructive, isFalse);
      expect(await agent.runPendingDestructive(), isNull);
      expect(clickCalls, 1);
    });

    test('an ordinary click runs directly, nothing pending', () async {
      final result = await agent.executeTool(
        {'tool': 'clickText', 'text': 'Settings'},
        availability: ToolAvailability.all(),
      );
      expect(result, contains('clicked "Settings"'));
      expect(agent.hasPendingDestructive, isFalse);
      expect(clickCalls, 1);
    });
  });
}
