import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/models/agent_skill.dart';
import 'package:privatelm/services/hive_service.dart';

/// Agent skills, Part B — the store: built-ins load from the
/// bundled SKILL.md files at startup (in tests the asset manifest
/// is absent, so the loader falls back to the hardcoded slug list
/// and reads each file through rootBundle), customs live under the
/// new `agent_skill_` prefix, overrides survive a relaunch, and
/// built-ins can never be deleted. Mirrors the tool-bundle store
/// tests in tool_bundle_test.dart.
void main() {
  group('store', () {
    late Directory dir;
    late HiveService hive;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      dir = await Directory.systemTemp.createTemp('agent_skill_store_test');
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

    test('startup load parses the six built-in task skills', () {
      expect(hive.agentSkillsReady.value, isTrue);
      final skills = hive.getAgentSkills();
      expect(skills.length, 6);
      expect(skills.map((s) => s.id), AgentSkill.builtInIds);
      expect(skills.map((s) => s.name), [
        'Diagnose and Fix',
        'Research and Answer',
        'Complete a Phone Task',
        'Plan and Execute',
        'Create an Image',
        'Remember and Recall',
      ]);
      expect(skills.every((s) => s.isBuiltIn), isTrue);
      expect(skills.every((s) => s.enabled), isTrue);
      expect(skills.map((s) => s.category), [
        AgentSkillCategory.cli,
        AgentSkillCategory.browser,
        AgentSkillCategory.phone,
        AgentSkillCategory.planning,
        AgentSkillCategory.media,
        AgentSkillCategory.memory,
      ]);
      // The task skills name the tools they use; create-image names
      // none (LocalImageService runs through Chat, not a tool).
      final image = hive.getAgentSkill(AgentSkill.createImageSkillId)!;
      expect(image.allowedTools, isEmpty);
      final plan = hive.getAgentSkill(AgentSkill.planAndExecuteSkillId)!;
      // Part C: plan verification runs a python3 check in the guest.
      expect(plan.allowedTools, ['listTools', 'guestShell', 'guestWrite']);
      expect(plan.guestTools, ['python3']);
      expect(image.guestTools, isEmpty);
    });

    test('createAgentSkill stores a custom skill after the built-ins',
        () async {
      final skill = await hive.createAgentSkill(
        name: 'My Task',
        description: 'Do my thing.',
        category: AgentSkillCategory.planning,
        triggers: ['my thing', '  spaced  ', ''],
        instructions: 'Do the thing.\nSecond line stays.',
        allowedTools: ['listTools', 'nope', 'listTools'],
        guestTools: ['python3', ' curl ', '', 'python3'],
      );

      expect(skill.id, startsWith('agent_skill_custom_'));
      expect(skill.id.length, 'agent_skill_custom_'.length + 8);
      expect(skill.isBuiltIn, isFalse);
      expect(skill.enabled, isTrue);
      expect(skill.triggers, ['my thing', 'spaced']);
      // Unknown tools dropped, duplicates collapse, order kept.
      expect(skill.allowedTools, ['listTools']);
      // Guest tools trimmed, empties dropped, duplicates collapse.
      expect(skill.guestTools, ['python3', 'curl']);
      expect(skill.sortOrder, greaterThan(5));

      final stored = hive.getAgentSkill(skill.id);
      expect(stored, isNotNull);
      expect(stored!.name, 'My Task');
      expect(stored.guestTools, ['python3', 'curl']);
      expect(stored.instructions, 'Do the thing.\nSecond line stays.');
      final all = hive.getAgentSkills();
      expect(all.length, 7);
      expect(all.last.id, skill.id);
    });

    test('a built-in override (disabled, reordered) survives a relaunch',
        () async {
      final phone = hive.getAgentSkill(AgentSkill.phoneTaskSkillId)!;
      await hive.saveAgentSkill(phone.copyWith(enabled: false, sortOrder: 99));

      final relaunched = await HiveService().init();
      final again = relaunched.getAgentSkill(AgentSkill.phoneTaskSkillId)!;
      expect(again.enabled, isFalse);
      expect(again.sortOrder, 99);
      // The asset version is still the base: name and instructions
      // come from the SKILL.md, the override only changes the flags.
      expect(again.name, 'Complete a Phone Task');
      expect(again.instructions, contains('dumpScreen'));
      // Sorted by sortOrder: the moved skill is last.
      expect(relaunched.getAgentSkills().last.id,
          AgentSkill.phoneTaskSkillId);
    });

    test('deleteAgentSkill removes a custom skill, refuses built-ins',
        () async {
      final custom = await hive.createAgentSkill(name: 'Temp');

      expect(await hive.deleteAgentSkill(custom.id), isTrue);
      expect(hive.getAgentSkill(custom.id), isNull);
      expect(hive.getAgentSkills().any((s) => s.id == custom.id), isFalse);

      for (final id in AgentSkill.builtInIds) {
        expect(await hive.deleteAgentSkill(id), isFalse, reason: id);
      }
      expect(hive.getAgentSkills().length, 6);
      expect(await hive.deleteAgentSkill('gone'), isFalse);
      expect(await hive.deleteAgentSkill(''), isFalse);
    });

    test('skills sort by sortOrder, then name', () async {
      final b = await hive.createAgentSkill(name: 'Beta');
      final a = await hive.createAgentSkill(name: 'Alpha');
      await hive.saveAgentSkill(b.copyWith(sortOrder: 50));
      await hive.saveAgentSkill(a.copyWith(sortOrder: 50));

      final names = hive.getAgentSkills().map((s) => s.name).toList();
      expect(names.sublist(6), ['Alpha', 'Beta']);
    });

    test('agentSkillsVersion bumps on load, save and delete', () async {
      final before = hive.agentSkillsVersion.value;
      final skill = await hive.createAgentSkill(name: 'Watched');
      expect(hive.agentSkillsVersion.value, greaterThan(before));
      final afterCreate = hive.agentSkillsVersion.value;
      await hive.deleteAgentSkill(skill.id);
      expect(hive.agentSkillsVersion.value, greaterThan(afterCreate));
    });

    test('custom skills never collide with the tool-bundle prefix',
        () async {
      // The tool bundles live under `skill_`; agent skills under
      // `agent_skill_`. A custom skill must not appear as a tool
      // bundle and vice versa.
      await hive.createAgentSkill(name: 'Mine');
      expect(hive.getToolBundles().any((s) => s.name == 'Mine'), isFalse);
      expect(hive.getToolBundles().length, 5);
    });
  });
}
