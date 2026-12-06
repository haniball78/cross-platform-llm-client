import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/models/skill.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/tool_registry.dart';
import 'package:privatelm/views/create_skill_sheet.dart';
import 'package:privatelm/views/skills_view.dart';

/// Skills, slice 2 — the management page and the create/edit sheet.
///
/// Widget tests on the in-memory Hive double: the page renders the
/// five categories with the built-in skills, the switch flips
/// enabled, the sheet validates name and tools, creating a skill
/// persists it and lists it, and built-ins never show edit/delete.
/// The real Hive store is covered by the plain tests in
/// skill_test.dart; no widget test here does a real Hive write.
void main() {
  late Directory dir;
  late _RecordingHive hive;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('skills_view_test');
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
    // already populated; seed it exactly like bot_settings_test.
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
    await tester.pumpWidget(const MaterialApp(home: SkillsPage()));
    await tester.pumpAndSettle();
  }

  Future<void> pumpPageWithGet(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // GetMaterialApp, not MaterialApp: the delete flow ends with a
    // Get.snackbar toast, which throws without Get's overlay.
    await tester.pumpWidget(const GetMaterialApp(home: SkillsPage()));
    await tester.pumpAndSettle();
  }

  testWidgets('the page renders all five categories with the built-ins',
      (tester) async {
    await pumpPage(tester);

    expect(find.text('Create skill'), findsOneWidget);
    for (final category in SkillCategory.values) {
      expect(find.text('${category.labelAr} · ${category.label}'),
          findsOneWidget,
          reason: category.name);
    }
    for (final name in [
      'Phone Control',
      'Browser',
      'Files & Linux',
      'Memory',
      'CLI Coders',
    ]) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    // Tool counts ride in the row subtitles.
    expect(find.textContaining('9 tools'), findsOneWidget);
    expect(find.textContaining('10 tools'), findsOneWidget);
    expect(find.textContaining('7 tools'), findsOneWidget);
    expect(find.textContaining('1 tool'), findsOneWidget);
    expect(find.textContaining('2 tools'), findsOneWidget);
  });

  testWidgets('built-in rows show no edit or delete action',
      (tester) async {
    await pumpPage(tester);

    expect(find.byIcon(Icons.edit_outlined), findsNothing);
    expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);
    // But every built-in has its enabled switch.
    for (final skill in Skill.builtIns) {
      expect(find.byKey(Key('skill_switch_${skill.id}')), findsOneWidget,
          reason: skill.id);
    }
  });

  testWidgets('toggling a switch flips enabled and persists it',
      (tester) async {
    await pumpPage(tester);

    const key = Key('skill_switch_${Skill.memorySkillId}');
    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();

    expect(hive.savedSkills, isNotEmpty);
    final saved = hive.savedSkills.last;
    expect(saved.id, Skill.memorySkillId);
    expect(saved.enabled, isFalse);

    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();
    expect(hive.savedSkills.last.enabled, isTrue);
  });

  testWidgets('the sheet blocks an empty name, then no tools, then creates',
      (tester) async {
    await pumpPage(tester);

    await tester.tap(find.byKey(const Key('create_skill_row')));
    await tester.pumpAndSettle();

    // The sheet is taller than the viewport (29 tool rows), so the
    // submit button starts off-screen — scroll it into view before
    // every tap on it.
    Future<void> tapSubmit() async {
      await tester.scrollUntilVisible(
          find.byKey(const Key('save_skill_submit')), 200,
          scrollable: find.byType(Scrollable).last);
      await tester.tap(find.byKey(const Key('save_skill_submit')));
      await tester.pumpAndSettle();
    }

    // Empty name: inline error, sheet stays open.
    await tapSubmit();
    expect(find.text('Enter a name for your skill.'), findsOneWidget);
    expect(find.byKey(const Key('skill_name_field')), findsOneWidget);

    // A name, but no tools: the tools error, sheet stays open.
    await tester.enterText(
        find.byKey(const Key('skill_name_field')), 'My Skill');
    await tester.pumpAndSettle();
    await tapSubmit();
    expect(find.text('Choose at least one tool.'), findsOneWidget);
    expect(find.byKey(const Key('skill_name_field')), findsOneWidget);

    // One tool from the first category, then create.
    await tester.scrollUntilVisible(find.text('tap'), 200,
        scrollable: find.byType(Scrollable).last);
    await tester.tap(find.text('tap'));
    await tester.pumpAndSettle();
    await tapSubmit();

    // The sheet closed and the skill is listed, with its tool count.
    expect(find.byKey(const Key('skill_name_field')), findsNothing);
    expect(find.text('My Skill'), findsOneWidget);
    expect(find.textContaining('1 tool'), findsWidgets);
    expect(hive.savedSkills, isNotEmpty);
    final created = hive.savedSkills.last;
    expect(created.name, 'My Skill');
    expect(created.category, SkillCategory.phone);
    expect(created.isBuiltIn, isFalse);
    expect(created.toolNames, ['tap']);
  });

  testWidgets('the category chips pick the skill category',
      (tester) async {
    await pumpPage(tester);

    await tester.tap(find.byKey(const Key('create_skill_row')));
    await tester.pumpAndSettle();

    await tester.enterText(
        find.byKey(const Key('skill_name_field')), 'Web Helper');
    await tester.tap(find.byKey(const Key('skill_category_browser')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('guestSearch'), 200,
        scrollable: find.byType(Scrollable).last);
    await tester.tap(find.text('guestSearch'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
        find.byKey(const Key('save_skill_submit')), 200,
        scrollable: find.byType(Scrollable).last);
    await tester.tap(find.byKey(const Key('save_skill_submit')));
    await tester.pumpAndSettle();

    expect(find.text('Web Helper'), findsOneWidget);
    final created = hive.savedSkills.last;
    expect(created.category, SkillCategory.browser);
    expect(created.toolNames, ['guestSearch']);
  });

  testWidgets('editing a custom skill prefills and saves',
      (tester) async {
    hive.seedCustom(const Skill(
      id: 'skill_custom_abcdef01',
      name: 'Temp Skill',
      description: 'Custom skill',
      category: SkillCategory.phone,
      systemCard: 'Do phone things.',
      toolNames: ['tap'],
      isBuiltIn: false,
    ));
    await pumpPage(tester);

    await tester.scrollUntilVisible(
        find.byKey(const Key('edit_skill_skill_custom_abcdef01')), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.byKey(const Key('edit_skill_skill_custom_abcdef01')));
    await tester.pumpAndSettle();

    expect(find.text('Edit Temp Skill'), findsOneWidget);
    final nameField = tester.widget<TextField>(
        find.byKey(const Key('skill_name_field')));
    expect(nameField.controller!.text, 'Temp Skill');
    final instructionsField = tester.widget<TextField>(
        find.byKey(const Key('skill_instructions_field')));
    expect(instructionsField.controller!.text, 'Do phone things.');
    // The saved tool is checked.
    final tapCheckbox = tester.widget<Checkbox>(
        find.byKey(const Key('skill_tool_tap')));
    expect(tapCheckbox.value, isTrue);

    await tester.enterText(
        find.byKey(const Key('skill_name_field')), 'Renamed Skill');
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
        find.byKey(const Key('save_skill_submit')), 200,
        scrollable: find.byType(Scrollable).last);
    await tester.tap(find.byKey(const Key('save_skill_submit')));
    await tester.pumpAndSettle();

    expect(find.text('Renamed Skill'), findsOneWidget);
    expect(find.text('Temp Skill'), findsNothing);
    final saved = hive.savedSkills.last;
    expect(saved.id, 'skill_custom_abcdef01');
    expect(saved.name, 'Renamed Skill');
    expect(saved.systemCard, 'Do phone things.');
  });

  testWidgets('deleting a custom skill removes it from the list',
      (tester) async {
    hive.seedCustom(const Skill(
      id: 'skill_custom_abcdef02',
      name: 'Gone Skill',
      description: 'Custom skill',
      category: SkillCategory.memory,
      systemCard: 'Remember things.',
      toolNames: ['remember'],
      isBuiltIn: false,
    ));
    await pumpPageWithGet(tester);

    expect(find.text('Gone Skill'), findsOneWidget);
    await tester.scrollUntilVisible(
        find.byKey(const Key('delete_skill_skill_custom_abcdef02')), 200,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(
        find.byKey(const Key('delete_skill_skill_custom_abcdef02')));
    await tester.pumpAndSettle();

    expect(find.text('Delete Gone Skill?'), findsOneWidget);
    expect(find.text('Chats using this skill will lose it.'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(find.text('Gone Skill'), findsNothing);
    expect(hive.deleteRequests, ['skill_custom_abcdef02']);
    for (final name in ['Phone Control', 'Browser', 'Files & Linux']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    // The delete toast runs a 3 s timer: let it dismiss first, or
    // the binding fails the test on a pending timer.
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });

  test('toolsByCategory covers every registry tool except listTools '
      'exactly once, in catalog order', () {
    final grouped = toolsByCategory();
    final all = grouped.values
        .expand((tools) => tools)
        .map((tool) => tool.name)
        .toList();
    final expected = ToolRegistry.all
        .map((tool) => tool.name)
        .where((name) => name != 'listTools')
        .toList();
    expect(all.toSet().length, all.length, reason: 'no tool twice');
    expect(all.toSet(), expected.toSet());
    // And each group matches its built-in skill's tool list.
    for (final category in SkillCategory.values) {
      final builtIn =
          Skill.builtIns.firstWhere((s) => s.category == category);
      expect(
          grouped[category]!.map((tool) => tool.name).toList(),
          builtIn.toolNames,
          reason: category.name);
    }
  });

  test('copyWith can move a skill to another category', () {
    final moved =
        Skill.builtIns.first.copyWith(category: SkillCategory.cli);
    expect(moved.category, SkillCategory.cli);
    expect(moved.id, Skill.builtIns.first.id);
    expect(moved.name, Skill.builtIns.first.name);
    // Without the argument the category is unchanged.
    expect(Skill.builtIns.first.copyWith().category,
        Skill.builtIns.first.category);
  });
}

/// A HiveService whose skill writes complete immediately: Hive's real
/// writes can stall under testWidgets' fake async and keep the test
/// alive past its body. Reads still come from the real seeded boxes,
/// except custom skills, which live in memory here — the real skill
/// store is covered by the plain tests in skill_test.dart.
class _RecordingHive extends HiveService {
  final _skills = <String, Skill>{};
  final savedSkills = <Skill>[];
  final deleteRequests = <String>[];

  @override
  Future<void> saveSkill(Skill skill) async {
    _skills[skill.id] = skill;
    savedSkills.add(skill);
    skillsVersion.value++;
  }

  @override
  List<Skill> getSkills() {
    final result = super.getSkills();
    // An in-memory save overrides the real-box row with the same id
    // (a toggled built-in), not just a custom the box never saw.
    return [
      for (final skill in result) _skills[skill.id] ?? skill,
      ..._skills.values
          .where((s) => !result.any((r) => r.id == s.id))
          .toList()
        ..sort((a, b) => a.name.compareTo(b.name)),
    ];
  }

  @override
  Future<bool> deleteSkill(String id) async {
    deleteRequests.add(id);
    if (Skill.builtIns.any((s) => s.id == id)) return false;
    final removed = _skills.remove(id) != null;
    if (removed) skillsVersion.value++;
    return removed;
  }

  /// Seeds a custom skill straight into memory — no Hive write.
  void seedCustom(Skill skill) => _skills[skill.id] = skill;
}
