import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:image/image.dart' as img;
import 'package:privatelm/models/agent_skill.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/models/tool_bundle.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/phone_bot_safety.dart';
import 'package:privatelm/services/phone_routine.dart';
import 'package:privatelm/services/screen_vision.dart';
import 'package:privatelm/services/skill_selector.dart';
import 'package:privatelm/services/tool_availability.dart';
import 'package:privatelm/services/tool_registry.dart';

/// Phone agent phases 4+5: vision fallback (poor-tree threshold,
/// local-only honesty, image-tap brakes) and saved routines
/// (one-word name, run/list/delete intents, Hive persistence).
class _VisionInference extends InferenceService {
  @override
  bool get localVisionReady => true;
}

AgentSkill _routine(String name, String task) => AgentSkill(
      id: 'agent_skill_custom_$name',
      name: name,
      description: 'روتين محفوظ · Saved routine',
      category: AgentSkillCategory.phone,
      triggers: [name],
      instructions: task,
      isBuiltIn: false,
      isRoutine: true,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('screen tree quality threshold', () {
    test('empty and near-empty trees are poor', () {
      expect(screenTreeQuality('').isPoor, isTrue);
      expect(screenTreeQuality('OK [10,10,60,40]* Button\n').isPoor, isTrue);
      // A picture with a caption: labels, nothing clickable.
      final caption = [
        for (var i = 0; i < 6; i++)
          'caption line number $i [0,${i * 30},300,${i * 30 + 20}] TextView',
      ].join('\n');
      expect(screenTreeQuality(caption).isPoor, isTrue);
    });

    test('a normal app screen is rich', () {
      final rich = [
        for (var i = 0; i < 12; i++)
          'Setting item $i [0,${i * 60},400,${i * 60 + 50}]* Button',
      ].join('\n');
      final q = screenTreeQuality(rich);
      expect(q.isPoor, isFalse);
      expect(q.clickableNodes, 12);
    });

    test('fallback message is honest in Arabic and English', () {
      final msg = visionUnavailableMessage(
        quality: screenTreeQuality(''),
        imageWidth: 1440,
        imageHeight: 3120,
        forced: false,
      );
      expect(msg, contains('لا يوجد نموذج رؤية محلي'));
      expect(msg, contains('لم تُرسل الصورة إلى أي سحابة'));
      expect(msg, contains('no local vision model is loaded'));
      expect(msg, contains('not sent to any cloud'));
      expect(msg, contains('1440x3120'));
    });

    test('image point maps to dp and clamps', () {
      final c = mapVisionPointToDp(
        imageWidth: 354,
        imageHeight: 768,
        screenWidthDp: 360,
        screenHeightDp: 780,
        x: 177,
        y: 384,
      );
      expect(c.x, closeTo(180, 1));
      expect(c.y, closeTo(390, 1));
      final edge = mapVisionPointToDp(
        imageWidth: 354,
        imageHeight: 768,
        screenWidthDp: 360,
        screenHeightDp: 780,
        x: 9999,
        y: -5,
      );
      expect(edge.x, 359);
      expect(edge.y, 0);
    });

    test('dangerous vision label gates from either source', () {
      expect(
        dangerousVisionTapLabel(
            visionLabel: 'Send', retainedDump: '', xDp: 10, yDp: 10),
        'Send',
      );
      expect(
        dangerousVisionTapLabel(
            visionLabel: 'إرسال', retainedDump: '', xDp: 10, yDp: 10),
        'إرسال',
      );
      expect(
        dangerousVisionTapLabel(
            visionLabel: 'the blue icon',
            retainedDump: 'Pay [0,0,100,100]* Button\n',
            xDp: 50,
            yDp: 50),
        'Pay',
      );
      expect(
        dangerousVisionTapLabel(
            visionLabel: 'the blue icon', retainedDump: '', xDp: 50, yDp: 50),
        isNull,
      );
    });

    test('registry, Phone Bot, bundle and idle gate carry visionScreen', () {
      final def = ToolRegistry.byName('visionScreen');
      expect(def, isNotNull);
      expect(def!.need, ToolNeed.accessibility);
      expect(Bot.byId(Bot.phoneBotId).allowedTools, contains('visionScreen'));
      expect(ToolBundle.byId(ToolBundle.phoneToolBundleId)!.toolNames,
          contains('visionScreen'));
      expect(PhoneBotSafety.tapTools, contains('visionScreen'));
      expect(const ToolAvailability(accessibility: true).toolNames,
          contains('visionScreen'));
    });
  });

  group('routines — names and intents', () {
    final routines = [
      _routine('صباح', 'افتح الساعة واقرأ المنبهات'),
      _routine('morning', 'open Clock and read the alarms'),
    ];

    test('one-word name validation', () {
      expect(PhoneRoutines.isValidName('صباح'), isTrue);
      expect(PhoneRoutines.isValidName('morning-1'), isTrue);
      expect(PhoneRoutines.isValidName('two words'), isFalse);
      expect(PhoneRoutines.isValidName('x'), isFalse);
      expect(PhoneRoutines.isValidName(''), isFalse);
    });

    test('bare name and verb forms run the routine', () {
      expect(PhoneRoutines.parse('صباح', routines), isA<RunRoutineIntent>());
      expect(
          PhoneRoutines.parse('شغّل صباح', routines), isA<RunRoutineIntent>());
      expect(PhoneRoutines.parse('روتين morning', routines),
          isA<RunRoutineIntent>());
      expect(PhoneRoutines.parse('run routine morning', routines),
          isA<RunRoutineIntent>());
      expect(PhoneRoutines.parse('MORNING', routines), isA<RunRoutineIntent>());
    });

    test('ordinary chat is never swallowed', () {
      expect(PhoneRoutines.parse('صباح الخير', routines), isNull);
      expect(PhoneRoutines.parse('hello', routines), isNull);
      expect(PhoneRoutines.parse('run fast', routines), isNull);
      expect(PhoneRoutines.parse('شغّل الموسيقى', routines), isNull);
      expect(PhoneRoutines.parse('', routines), isNull);
    });

    test('save, list and delete intents', () {
      final save =
          PhoneRoutines.parse('احفظ روتين مساء: افتح التقويم', routines);
      expect(save, isA<SaveRoutineIntent>());
      expect((save! as SaveRoutineIntent).name, 'مساء');
      expect((save as SaveRoutineIntent).task, 'افتح التقويم');
      final saveEn =
          PhoneRoutines.parse('save routine night: open Calendar', routines);
      expect(saveEn, isA<SaveRoutineIntent>());
      expect(PhoneRoutines.parse('الروتينات', routines),
          isA<ListRoutinesIntent>());
      expect(PhoneRoutines.parse('list routines', routines),
          isA<ListRoutinesIntent>());
      expect(PhoneRoutines.parse('احذف روتين صباح', routines),
          isA<DeleteRoutineIntent>());
      expect(PhoneRoutines.parse('delete routine morning', routines),
          isA<DeleteRoutineIntent>());
      expect(PhoneRoutines.parse('احذف روتين مجهول', routines), isNull);
    });

    test('expansion carries the saved task verbatim', () {
      final text = PhoneRoutines.expansionFor(routines.first);
      expect(text, contains('صباح'));
      expect(text, contains('افتح الساعة واقرأ المنبهات'));
    });

    test('a routine is never selected as a skill', () {
      final selected = selectSkillsForTask('صباح', routines);
      expect(selected, isEmpty);
    });
  });

  group('executeTool — visionScreen and image taps', () {
    const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');
    late Directory dir;
    late HiveService hive;
    late AgentService agent;
    var dump = '';
    var screenshotCalls = 0;
    var tapCalls = <Map<dynamic, dynamic>>[];

    Uint8List pngBytes() {
      final image = img.Image(width: 720, height: 1560);
      img.fill(image, color: img.ColorRgb8(20, 40, 60));
      return Uint8List.fromList(img.encodePng(image));
    }

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('vision_routines');
      Hive.init(dir.path);
      hive = await HiveService().init();
      Get.put<HiveService>(hive);
      dump = '';
      screenshotCalls = 0;
      tapCalls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        switch (call.method) {
          case 'agentGuestSetupStatus':
            return {'state': 'ready', 'packagesInstalled': true};
          case 'agentAccessibilityEnabled':
            return true;
          case 'agentForegroundPackage':
            return {
              'package': 'com.orailnoor.privatelm',
              'isLauncher': false,
            };
          case 'agentDumpScreen':
            return dump;
          case 'agentVisionScreen':
            screenshotCalls++;
            return {
              'bytes': pngBytes(),
              'width': 720,
              'height': 1560,
              'density': 2.0,
            };
          case 'agentTap':
            tapCalls.add(call.arguments as Map);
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

    test('poor tree, no local vision: captured, honest fallback', () async {
      dump = '';
      final result = await agent.executeTool({'tool': 'visionScreen'},
          availability: ToolAvailability.all());
      expect(screenshotCalls, 1);
      expect(result, contains('لا يوجد نموذج رؤية محلي'));
      expect(result, contains('720x1560'));
      expect(result, contains('not sent to any cloud'));
    });

    test('rich tree: vision not needed, no screenshot', () async {
      dump = [
        for (var i = 0; i < 12; i++)
          'Setting item $i [0,${i * 60},400,${i * 60 + 50}]* Button',
      ].join('\n');
      final result = await agent.executeTool({'tool': 'visionScreen'},
          availability: ToolAvailability.all());
      expect(screenshotCalls, 0);
      expect(result, contains('Vision not needed'));
    });

    test('forced on rich tree: captured and labelled forced', () async {
      dump = [
        for (var i = 0; i < 12; i++)
          'Setting item $i [0,${i * 60},400,${i * 60 + 50}]* Button',
      ].join('\n');
      final result = await agent.executeTool(
          {'tool': 'visionScreen', 'force': true},
          availability: ToolAvailability.all());
      expect(screenshotCalls, 1);
      expect(result, contains('forced'));
    });

    test('local vision loaded: picture attaches, image tap brakes', () async {
      final inference = _VisionInference();
      inference.isModelLoaded.value = true;
      Get.put<InferenceService>(inference);
      dump = '';
      final result = await agent.executeTool({'tool': 'visionScreen'},
          availability: ToolAvailability.all());
      expect(result, contains('Screenshot captured'));
      expect(result, contains('ONLY by the local'));
      expect(result, contains('space'));

      // No label: refused, nothing tapped.
      final unlabelled = await agent.executeTool(
        {'tool': 'tap', 'x': 100, 'y': 200, 'space': 'image'},
        availability: ToolAvailability.all(),
      );
      expect(unlabelled, contains('needs "label"'));
      expect(tapCalls, isEmpty);

      // Dangerous label: waits for approval, nothing tapped.
      final gated = await agent.executeTool(
        {
          'tool': 'tap',
          'x': 300,
          'y': 700,
          'space': 'image',
          'label': 'Send',
        },
        availability: ToolAvailability.all(),
      );
      expect(gated, startsWith(PhoneBotSafety.pendingConfirmationPrefix));
      expect(gated, contains('Send'));
      expect(tapCalls, isEmpty);
      expect(agent.hasPendingDestructive, isTrue);
      agent.clearPendingDestructive();

      // Safe label: mapped to dp, tapped, verified.
      final tapped = await agent.executeTool(
        {
          'tool': 'tap',
          'x': 177,
          'y': 384,
          'space': 'image',
          'label': 'the blue icon',
        },
        availability: ToolAvailability.all(),
      );
      expect(tapped, contains('tapped'));
      expect(tapped, contains('Verify:'));
      expect(tapCalls.length, 1);
      expect((tapCalls.single['x'] as num).toDouble(), closeTo(180, 2));
      expect((tapCalls.single['y'] as num).toDouble(), closeTo(390, 2));
    });

    test('routines persist, replace by name, delete by name', () async {
      final saved = await hive.saveRoutine(name: 'صباح', task: 'افتح الساعة');
      expect(saved, isNotNull);
      expect(saved!.isRoutine, isTrue);
      expect(hive.getRoutines().length, 1);
      // Same name replaces the task, never duplicates.
      await hive.saveRoutine(name: 'صباح', task: 'افتح التقويم');
      expect(hive.getRoutines().length, 1);
      expect(hive.getRoutines().single.instructions, 'افتح التقويم');
      // Invalid saves are refused.
      expect(await hive.saveRoutine(name: 'two words', task: 'x'), isNull);
      expect(await hive.saveRoutine(name: 'ok', task: '  '), isNull);
      // Ordinary skills are untouched by routine deletion.
      expect(await hive.deleteRoutineByName('مجهول'), isFalse);
      expect(await hive.deleteRoutineByName('صباح'), isTrue);
      expect(hive.getRoutines(), isEmpty);
    });
  });
}
