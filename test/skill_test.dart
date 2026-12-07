import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/models/skill.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/tool_registry.dart';

/// Skills — slice 1 (foundation: model + catalog + store).
///
/// The catalog is grounded in the real registry: every catalog tool
/// exists, and together the five built-ins cover every registry tool
/// exactly once, except `listTools`, which belongs to no skill.
/// The store tests run on the real Hive store, mirroring the
/// custom-bot tests.
void main() {
  group('catalog', () {
    test('every catalog tool exists in the registry', () {
      for (final skill in Skill.builtIns) {
        for (final tool in skill.toolNames) {
          expect(ToolRegistry.byName(tool), isNotNull,
              reason: '${skill.id} names $tool');
        }
      }
    });

    test('the catalog covers every registry tool exactly once',
        () {
      final covered = Skill.builtIns.expand((s) => s.toolNames).toList();
      final expected = ToolRegistry.all
          .map((d) => d.name)
          .where((name) => name != 'listTools')
          .toList();

      // Exactly once: no tool in two skills, none missing, none extra.
      expect(covered.toSet().length, covered.length,
          reason: 'a tool is listed in two skills');
      expect(covered.toSet(), expected.toSet());
      expect(covered.length, 30);
    });

    test('listTools belongs to no skill', () {
      for (final skill in Skill.builtIns) {
        expect(skill.allowsTool('listTools'), isFalse);
      }
      expect(Skill.toolsForSkillIds(Skill.builtIns.map((s) => s.id)),
          isNot(contains('listTools')));
    });

    test('skillsByCategory groups the five built-ins, one per category',
        () {
      final grouped = Skill.skillsByCategory;
      expect(grouped.keys, SkillCategory.values.toSet());
      for (final category in SkillCategory.values) {
        expect(grouped[category]!.length, 1);
        expect(grouped[category]!.first.category, category);
      }
    });

    test('category labels are English + Arabic', () {
      expect(SkillCategory.phone.label, 'phone');
      expect(SkillCategory.phone.labelAr, 'الهاتف');
      expect(SkillCategory.browser.labelAr, 'المتصفح');
      expect(SkillCategory.files.labelAr, 'الملفات');
      expect(SkillCategory.memory.labelAr, 'الذاكرة');
      expect(SkillCategory.cli.labelAr, 'أدوات سطر الأوامر');
      expect(SkillCategoryLabel.fromName('nope'), SkillCategory.phone);
    });

    test('toolsForSkillIds unions in catalog order, ignores unknown ids',
        () {
      expect(
        Skill.toolsForSkillIds(
            [Skill.memorySkillId, Skill.phoneSkillId]),
        [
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
          'remember',
        ],
      );
      expect(Skill.toolsForSkillIds(['gone']), isEmpty);
      expect(Skill.toolsForSkillIds([]), isEmpty);
      expect(
        Skill.toolsForSkillIds(
            Skill.builtIns.map((s) => s.id)).length,
        30,
      );
    });

    test('allowsTool and toolPolicyLine', () {
      final phone = Skill.byId(Skill.phoneSkillId)!;
      expect(phone.allowsTool('tap'), isTrue);
      expect(phone.allowsTool('remember'), isFalse);
      expect(phone.allowsTool('listTools'), isFalse);
      expect(phone.toolPolicyLine, contains('tap'));
      expect(phone.promptCard, contains('Phone Control'));
    });
  });

  group('model', () {
    test('toMap/fromMap round-trips every field', () {
      const original = Skill(
        id: 'skill_custom_abcdef01',
        name: 'My Skill',
        description: 'First line.',
        category: SkillCategory.files,
        systemCard: 'Do file things.',
        toolNames: ['guestRead', 'guestWrite'],
        isBuiltIn: false,
        enabled: false,
      );

      final restored = Skill.fromMap(original.toMap());

      expect(restored.id, original.id);
      expect(restored.name, original.name);
      expect(restored.description, original.description);
      expect(restored.category, original.category);
      expect(restored.systemCard, original.systemCard);
      expect(restored.toolNames, original.toolNames);
      expect(restored.isBuiltIn, isFalse);
      expect(restored.enabled, isFalse);
    });

    test('fromMap defaults: enabled true, empty tools, phone category',
        () {
      final restored = Skill.fromMap({
        'id': 'skill_phone',
        'name': 'Phone Control',
        'description': 'x',
        'category': 'nope',
        'systemCard': 'y',
      });

      expect(restored.enabled, isTrue);
      expect(restored.toolNames, isEmpty);
      expect(restored.category, SkillCategory.phone);
      expect(restored.isBuiltIn, isTrue);
    });

    test('byId returns the built-in or null — never a fallback', () {
      expect(Skill.byId(Skill.cliSkillId)?.name, 'CLI Coders');
      expect(Skill.byId('gone'), isNull);
      expect(Skill.byId(null), isNull);
    });
  });

  group('store', () {
    late Directory dir;
    late HiveService hive;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      dir = await Directory.systemTemp.createTemp('skill_test');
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
      hive = await HiveService().init();
    });

    tearDown(() async {
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'), null);
    });

    test('seeding stores the five built-ins', () {
      final skills = hive.getSkills();
      expect(skills.length, 5);
      expect(
        skills.map((s) => s.id),
        [
          Skill.phoneSkillId,
          Skill.browserSkillId,
          Skill.filesSkillId,
          Skill.memorySkillId,
          Skill.cliSkillId,
        ],
      );
      expect(skills.every((s) => s.isBuiltIn), isTrue);
      expect(skills.every((s) => s.enabled), isTrue);
    });

    test('createSkill stores a custom skill with a stable custom id',
        () async {
      final skill = await hive.createSkill(
        name: 'My Search',
        category: SkillCategory.files,
        instructions: 'Search files fast.\nSecond line stays out.',
        toolNames: ['guestSearch', 'guestRead', 'nope', 'guestSearch'],
      );

      expect(skill.id, startsWith('skill_custom_'));
      expect(skill.id.length, 'skill_custom_'.length + 8);
      expect(skill.isBuiltIn, isFalse);
      expect(skill.enabled, isTrue);
      expect(skill.category, SkillCategory.files);
      expect(skill.name, 'My Search');
      expect(skill.description, 'Search files fast.');
      expect(skill.systemCard, 'Search files fast.\nSecond line stays out.');
      // Unknown tools are dropped, duplicates collapse, order kept.
      expect(skill.toolNames, ['guestSearch', 'guestRead']);

      final stored = hive.getSkill(skill.id);
      expect(stored, isNotNull);
      expect(stored!.name, 'My Search');
      expect(stored.toolNames, skill.toolNames);
      final all = hive.getSkills();
      expect(all.length, 6);
      expect(
        all.sublist(0, 5).map((s) => s.id),
        [
          Skill.phoneSkillId,
          Skill.browserSkillId,
          Skill.filesSkillId,
          Skill.memorySkillId,
          Skill.cliSkillId,
        ],
      );
      expect(all.last.id, skill.id);
    });

    test('custom skills sort by name after the built-ins', () async {
      await hive.createSkill(name: 'Zebra', category: SkillCategory.cli);
      await hive.createSkill(name: 'Alpha', category: SkillCategory.cli);
      await hive.createSkill(name: 'Middle', category: SkillCategory.cli);

      final names = hive.getSkills().map((s) => s.name).toList();
      expect(names.sublist(5), ['Alpha', 'Middle', 'Zebra']);
    });

    test('every creation gets a unique id; duplicate names are allowed',
        () async {
      final a = await hive.createSkill(
          name: 'Same Name', category: SkillCategory.memory);
      final b = await hive.createSkill(
          name: 'Same Name', category: SkillCategory.memory);

      expect(a.id, isNot(b.id));
      expect(
          hive.getSkills().where((s) => s.name == 'Same Name').length, 2);
    });

    test('a created skill survives a relaunch', () async {
      final created = await hive.createSkill(
        name: 'Keeper',
        category: SkillCategory.browser,
        instructions: 'Keep me.',
        toolNames: ['guestBrowserDump'],
      );

      final relaunched = await HiveService().init();
      final again = relaunched.getSkill(created.id);
      expect(again, isNotNull);
      expect(again!.name, 'Keeper');
      expect(again.systemCard, 'Keep me.');
      expect(again.toolNames, ['guestBrowserDump']);
      expect(again.id, created.id);
      expect(relaunched.getSkills().any((s) => s.id == created.id), isTrue);
    });

    test('deleteSkill removes a custom skill and refuses built-ins',
        () async {
      final custom = await hive.createSkill(
          name: 'Temp', category: SkillCategory.phone);

      expect(await hive.deleteSkill(custom.id), isTrue);
      expect(hive.getSkill(custom.id), isNull);
      expect(hive.getSkills().any((s) => s.id == custom.id), isFalse);

      for (final builtIn in Skill.builtIns) {
        expect(await hive.deleteSkill(builtIn.id), isFalse);
      }
      expect(hive.getSkills().length, 5);
      expect(await hive.deleteSkill('gone'), isFalse);
      expect(await hive.deleteSkill(''), isFalse);
    });

    test('a deleted skill id is never reused', () async {
      final first = await hive.createSkill(
          name: 'Gone', category: SkillCategory.files);
      await hive.deleteSkill(first.id);

      final second = await hive.createSkill(
          name: 'Gone Again', category: SkillCategory.files);
      expect(second.id, isNot(first.id));
      expect(hive.getSkill(first.id), isNull);
    });

    test('empty instructions get the default card and Custom description',
        () async {
      final skill = await hive.createSkill(
          name: 'Plain', category: SkillCategory.memory);
      expect(skill.description, 'Custom skill');
      expect(skill.systemCard, contains('tools'));
      expect(skill.toolNames, isEmpty);
    });

    test('skillsVersion bumps on save and delete', () async {
      final before = hive.skillsVersion.value;
      final skill = await hive.createSkill(
          name: 'Watched', category: SkillCategory.cli);
      expect(hive.skillsVersion.value, greaterThan(before));
      final afterCreate = hive.skillsVersion.value;
      await hive.deleteSkill(skill.id);
      expect(hive.skillsVersion.value, greaterThan(afterCreate));
    });
  });
}
