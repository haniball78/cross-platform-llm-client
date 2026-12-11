import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/models/agent_skill.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/views/agent_skill_sheet.dart';
import 'package:privatelm/views/agent_skills_view.dart';

/// Agent skills, Part B — the management page and the create/edit
/// sheet, including the AI-classify confirm flow.
///
/// Widget tests on the in-memory Hive double, mirroring
/// tools_view_test: the page renders the seven categories with the
/// six built-in task skills, the switch flips enabled, reorder
/// moves a skill, the sheet validates name and instructions, and
/// built-ins never show edit/delete. The real Hive store is
/// covered by agent_skill_store_test; no widget test here does a
/// real Hive write for a skill (saves go to the recording double).
class _FakeBrain extends InferenceService {
  String reply = '{"category": "planning", "triggers": ["zebra", "stripe"]}';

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
  }) async =>
      reply;
}

void main() {
  late Directory dir;
  late _RecordingHive hive;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('agent_skills_view_test');
    Hive.init(dir.path);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async {
        if (call.method == 'getApplicationDocumentsDirectory' ||
            call.method == 'getApplicationSupportDirectory') {
          return dir.path;
        }
        return null;
      },
    );
    // google_fonts fetches Inter at runtime unless its on-disk cache is
    // already populated; seed it exactly like tools_view_test.
    final iconBytes =
        (await rootBundle.load('fonts/MaterialIcons-Regular.otf'))
            .buffer
            .asUint8List();
    const fontHashes = <String, String>{
      'regular':
          'ecdb53099b1a68cd24c6900ea5beeafec81bd3c8cb9d0f3c51b9986583ba3982',
      '500':
          '492dec3bc33255f9d81bd5fb18704ad72f96f9b9318e4171bc9f9be9dd4bf44b',
      '600':
          'd7ba633bab7f40576e539a7e934a1301d7618dceea59c743de477c2c493462fc',
      '700':
          'b7e339223d56e8c4210c86f1ba87b3d43d6c47e03956ea56f0a7a938ae61b2a3',
    };
    for (final entry in fontHashes.entries) {
      await File('${dir.path}/Inter_${entry.key}_${entry.value}.ttf')
          .writeAsBytes(iconBytes);
    }

    hive = await _RecordingHive().init() as _RecordingHive;
    Get.put<HiveService>(hive);
  });

  tearDown(() async {
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
  });

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // GetMaterialApp: the delete flow ends with a toast, which
    // needs Get's overlay.
    await tester.pumpWidget(const GetMaterialApp(home: AgentSkillsPage()));
    await tester.pumpAndSettle();
  }

  testWidgets('the page renders the categories with the six built-ins',
      (tester) async {
    await pumpPage(tester);

    expect(find.text('Create skill'), findsOneWidget);
    for (final category in AgentSkillCategory.values) {
      expect(find.text('${category.labelAr} · ${category.label}'),
          findsOneWidget,
          reason: category.name);
    }
    for (final name in [
      'Diagnose and Fix',
      'Research and Answer',
      'Complete a Phone Task',
      'Plan and Execute',
      'Create an Image',
      'Remember and Recall',
    ]) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
  });

  testWidgets('rows show declared guestTools; sheet edits them',
      (tester) async {
    await pumpPage(tester);

    // Built-ins declare their guest programs on the row (Part C).
    expect(find.textContaining('Guest: python3, curl, jq'),
        findsOneWidget);
    expect(find.textContaining('Guest: curl, python3'), findsOneWidget);
    expect(find.textContaining('6 triggers · Guest: python3'),
        findsOneWidget);

    // The create sheet has an editable guestTools field, and what
    // is typed there is stored and shown on the new row.
    await tester.tap(find.byKey(const Key('create_skill_row')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
        find.byKey(const Key('skill_guest_tools_field')), 200,
        scrollable: find.byType(Scrollable).last);
    expect(find.byKey(const Key('skill_guest_tools_field')),
        findsOneWidget);
    await tester.enterText(
        find.byKey(const Key('skill_guest_tools_field')), 'python3, curl');
    await tester.scrollUntilVisible(
        find.byKey(const Key('skill_name_field')), 200,
        scrollable: find.byType(Scrollable).last);
    await tester.enterText(
        find.byKey(const Key('skill_name_field')), 'Guest Skill');
    await tester.enterText(
        find.byKey(const Key('skill_instructions_field')),
        'Run python3 check.py in the guest and report PASS or FAIL.');
    await tester.scrollUntilVisible(
        find.byKey(const Key('save_skill_submit')), 200,
        scrollable: find.byType(Scrollable).last);
    await tester.tap(find.byKey(const Key('save_skill_submit')));
    await tester.pumpAndSettle();

    expect(find.text('Guest Skill'), findsOneWidget);
    expect(hive.savedSkills.last.guestTools, ['python3', 'curl']);
  });

  testWidgets('built-in rows show switch + reorder, no edit or delete',
      (tester) async {
    await pumpPage(tester);

    expect(find.byIcon(Icons.edit_outlined), findsNothing);
    expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);
    for (final id in AgentSkill.builtInIds) {
      expect(find.byKey(Key('skill_switch_$id')), findsOneWidget,
          reason: id);
      expect(find.byKey(Key('skill_move_up_$id')), findsOneWidget,
          reason: id);
      expect(find.byKey(Key('skill_move_down_$id')), findsOneWidget,
          reason: id);
    }
  });

  testWidgets('toggling a switch flips enabled and persists it',
      (tester) async {
    await pumpPage(tester);

    const key = Key('skill_switch_${AgentSkill.rememberAndRecallSkillId}');
    await tester.scrollUntilVisible(find.byKey(key), 200,
        scrollable: find.byType(Scrollable).last);
    await tester.ensureVisible(find.byKey(key));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();

    expect(hive.savedSkills, isNotEmpty);
    expect(hive.savedSkills.last.id, AgentSkill.rememberAndRecallSkillId);
    expect(hive.savedSkills.last.enabled, isFalse);
  });

  testWidgets('move down swaps the order with the next skill',
      (tester) async {
    await pumpPage(tester);

    // Diagnose and Fix is first; moving it down swaps sortOrder with
    // Research and Answer, so Research lists first afterwards.
    const key = Key('skill_move_down_${AgentSkill.diagnoseAndFixSkillId}');
    await tester.scrollUntilVisible(find.byKey(key), 200,
        scrollable: find.byType(Scrollable).last);
    await tester.ensureVisible(find.byKey(key));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();

    expect(hive.savedSkills.length, 2);
    final order = hive.getAgentSkills().map((s) => s.id).toList();
    expect(order.indexOf(AgentSkill.researchAndAnswerSkillId),
        lessThan(order.indexOf(AgentSkill.diagnoseAndFixSkillId)));
  });

  testWidgets('the sheet blocks an empty name and instructions, then creates',
      (tester) async {
    await pumpPage(tester);

    await tester.tap(find.byKey(const Key('create_skill_row')));
    await tester.pumpAndSettle();

    Future<void> tapSubmit() async {
      await tester.scrollUntilVisible(
          find.byKey(const Key('save_skill_submit')), 200,
          scrollable: find.byType(Scrollable).last);
      await tester.tap(find.byKey(const Key('save_skill_submit')));
      await tester.pumpAndSettle();
    }

    await tapSubmit();
    expect(find.text('Enter a name for your skill.'), findsOneWidget);
    expect(find.text('Enter instructions for your skill.'), findsOneWidget);
    expect(find.byKey(const Key('skill_name_field')), findsOneWidget);

    await tester.scrollUntilVisible(
        find.byKey(const Key('skill_name_field')), 200,
        scrollable: find.byType(Scrollable).last);
    await tester.enterText(
        find.byKey(const Key('skill_name_field')), 'My Task Skill');
    await tester.enterText(
        find.byKey(const Key('skill_instructions_field')),
        'Do my task carefully, step by step.');
    await tester.pumpAndSettle();
    await tapSubmit();

    expect(find.byKey(const Key('skill_name_field')), findsNothing);
    expect(find.text('My Task Skill'), findsOneWidget);
  });

  testWidgets('AI classify suggests, and only fills fields on confirm',
      (tester) async {
    final brain = _FakeBrain();
    brain.isModelLoaded.value = true;
    Get.put<InferenceService>(brain);

    await pumpPage(tester);
    await tester.tap(find.byKey(const Key('create_skill_row')));
    await tester.pumpAndSettle();

    await tester.enterText(
        find.byKey(const Key('skill_name_field')), 'Zebra Routine');
    await tester.enterText(
        find.byKey(const Key('skill_instructions_field')),
        'Stripe the zebra carefully.');
    await tester.scrollUntilVisible(
        find.byKey(const Key('skill_classify_button')), 200,
        scrollable: find.byType(Scrollable).last);
    await tester.tap(find.byKey(const Key('skill_classify_button')));
    await tester.pumpAndSettle();

    // The suggestion is shown, not applied: the triggers field is
    // still empty until the user confirms.
    expect(find.byKey(const Key('skill_classify_suggestion')),
        findsOneWidget);
    final triggersField = tester.widget<TextField>(
        find.byKey(const Key('skill_triggers_field')));
    expect(triggersField.controller!.text, isEmpty);

    await tester.tap(find.byKey(const Key('skill_classify_apply')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('skill_classify_suggestion')), findsNothing);
    final triggersAfter = tester.widget<TextField>(
        find.byKey(const Key('skill_triggers_field')));
    expect(triggersAfter.controller!.text, 'zebra, stripe');
    final planningChip = tester.widget<ChoiceChip>(
        find.byKey(const Key('skill_category_planning')));
    expect(planningChip.selected, isTrue);
  });

  group('parseSkillClassifyReply', () {
    test('parses bare JSON and JSON inside prose', () {
      final bare =
          parseSkillClassifyReply('{"category": "media", "triggers": ["draw"]}');
      expect(bare?.category, AgentSkillCategory.media);
      expect(bare?.triggers, ['draw']);

      final prose = parseSkillClassifyReply(
          'Sure! {"category": "cli", "triggers": ["fix", ""]} done');
      expect(prose?.category, AgentSkillCategory.cli);
      expect(prose?.triggers, ['fix']);
    });

    test('unknown category or garbage returns null, never a guess', () {
      expect(
          parseSkillClassifyReply('{"category": "nope", "triggers": []}'),
          isNull);
      expect(parseSkillClassifyReply('I cannot classify this.'), isNull);
      expect(parseSkillClassifyReply(''), isNull);
      expect(
          parseSkillClassifyReply('{"category": "phone"}'), isNull);
    });
  });
}

/// In-memory double: saves/deletes stay in memory (no Hive write),
/// mirroring tools_view_test's _RecordingHive. The built-ins come
/// from the real startup asset load in init().
class _RecordingHive extends HiveService {
  final _skills = <String, AgentSkill>{};
  final savedSkills = <AgentSkill>[];
  final deleteRequests = <String>[];

  @override
  Future<void> saveAgentSkill(AgentSkill skill) async {
    _skills[skill.id] = skill;
    savedSkills.add(skill);
    agentSkillsVersion.value++;
  }

  @override
  List<AgentSkill> getAgentSkills() {
    final result = super.getAgentSkills();
    final merged = <AgentSkill>[
      for (final skill in result) _skills[skill.id] ?? skill,
      ..._skills.values.where((s) => !result.any((r) => r.id == s.id)),
    ];
    merged.sort((a, b) {
      final order = a.sortOrder.compareTo(b.sortOrder);
      return order != 0 ? order : a.name.compareTo(b.name);
    });
    return merged;
  }

  @override
  Future<AgentSkill> createAgentSkill({
    required String name,
    String description = '',
    AgentSkillCategory category = AgentSkillCategory.phone,
    List<String> triggers = const [],
    String instructions = '',
    List<String> allowedTools = const [],
    List<String> guestTools = const [],
  }) async {
    final skill = AgentSkill(
      id: 'agent_skill_custom_test0001',
      name: name.trim(),
      description: description.trim().isEmpty ? 'Custom skill' : description.trim(),
      category: category,
      triggers: triggers,
      instructions: instructions.trim(),
      allowedTools: allowedTools,
      guestTools: guestTools,
      isBuiltIn: false,
      sortOrder: 100,
    );
    await saveAgentSkill(skill);
    return skill;
  }

  @override
  Future<bool> deleteAgentSkill(String id) async {
    deleteRequests.add(id);
    if (AgentSkill.builtInIds.contains(id)) return false;
    final removed = _skills.remove(id) != null;
    if (removed) agentSkillsVersion.value++;
    return removed;
  }
}
