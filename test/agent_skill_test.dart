import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/models/agent_skill.dart';

/// Agent skills, Part B — the model: seven categories of its own
/// (never the tool-bundle taxonomy), strict category parsing, and
/// a Hive round-trip.
void main() {
  group('categories', () {
    test('seven values with English + Arabic labels', () {
      expect(AgentSkillCategory.values.length, 7);
      expect(AgentSkillCategory.phone.label, 'phone');
      expect(AgentSkillCategory.phone.labelAr, 'الهاتف');
      expect(AgentSkillCategory.browser.labelAr, 'المتصفح');
      expect(AgentSkillCategory.files.labelAr, 'الملفات');
      expect(AgentSkillCategory.memory.labelAr, 'الذاكرة');
      expect(AgentSkillCategory.cli.labelAr, 'أدوات سطر الأوامر');
      expect(AgentSkillCategory.media.label, 'media');
      expect(AgentSkillCategory.media.labelAr, 'الوسائط');
      expect(AgentSkillCategory.planning.label, 'planning');
      expect(AgentSkillCategory.planning.labelAr, 'التخطيط');
    });

    test('fromName is strict: unknown category throws, never falls back',
        () {
      expect(AgentSkillCategoryLabel.fromName('phone'),
          AgentSkillCategory.phone);
      expect(AgentSkillCategoryLabel.fromName('media'),
          AgentSkillCategory.media);
      expect(() => AgentSkillCategoryLabel.fromName('nope'),
          throwsFormatException);
      expect(() => AgentSkillCategoryLabel.fromName(null),
          throwsFormatException);
      expect(AgentSkillCategoryLabel.tryFromName('nope'), isNull);
      expect(AgentSkillCategoryLabel.tryFromName('planning'),
          AgentSkillCategory.planning);
    });

    test('skill categories are NOT the tool-bundle categories', () {
      // The two taxonomies are separate enums with different value
      // counts (7 vs 5) — a skill category must never be stored as
      // or read from a tool-bundle category.
      expect(AgentSkillCategory.values.length, isNot(5));
      expect(AgentSkillCategory.values.map((c) => c.name),
          containsAll(['media', 'planning']));
    });
  });

  group('model', () {
    test('toMap/fromMap round-trips every field', () {
      const original = AgentSkill(
        id: 'agent_skill_custom_abcdef01',
        name: 'My Skill',
        description: 'First line.',
        category: AgentSkillCategory.files,
        triggers: ['file', 'read'],
        instructions: 'Read before writing.',
        allowedTools: ['guestRead', 'guestWrite'],
        guestTools: ['python3', 'curl'],
        enabled: false,
        sortOrder: 7,
        isBuiltIn: false,
      );

      final restored = AgentSkill.fromMap(original.toMap());

      expect(restored.id, original.id);
      expect(restored.name, original.name);
      expect(restored.description, original.description);
      expect(restored.category, original.category);
      expect(restored.triggers, original.triggers);
      expect(restored.instructions, original.instructions);
      expect(restored.allowedTools, original.allowedTools);
      expect(restored.guestTools, ['python3', 'curl']);
      expect(restored.enabled, isFalse);
      expect(restored.sortOrder, 7);
      expect(restored.isBuiltIn, isFalse);
    });

    test('fromMap defaults: enabled true, empty lists, sortOrder 0 '
        '(a pre-Part-C stored map has no guestTools key)', () {
      final restored = AgentSkill.fromMap({
        'id': 'agent_skill_phone-task',
        'name': 'Complete a Phone Task',
        'description': 'x',
        'category': 'phone',
        'instructions': 'y',
      });

      expect(restored.enabled, isTrue);
      expect(restored.triggers, isEmpty);
      expect(restored.allowedTools, isEmpty);
      // Backward compatible: no guestTools key reads as [].
      expect(restored.guestTools, isEmpty);
      expect(restored.sortOrder, 0);
      expect(restored.isBuiltIn, isTrue);
    });

    test('fromMap with a bad category throws instead of misfiling', () {
      expect(
        () => AgentSkill.fromMap({
          'id': 'agent_skill_x',
          'name': 'X',
          'description': 'x',
          'category': 'nope',
          'instructions': 'y',
        }),
        throwsFormatException,
      );
    });

    test('promptBlock names the skill, carries the instructions, '
        'and states the no-new-tools rule', () {
      const skill = AgentSkill(
        id: 'agent_skill_phone-task',
        name: 'Complete a Phone Task',
        description: 'x',
        category: AgentSkillCategory.phone,
        instructions: 'Read the screen before acting.',
        allowedTools: ['tap'],
      );
      expect(skill.promptBlock, contains('Skill: Complete a Phone Task.'));
      expect(skill.promptBlock, contains('Read the screen before acting.'));
      expect(skill.promptBlock, contains('never grants a new tool'));
      // No guest tools declared: no guest line in the block.
      expect(skill.promptBlock, isNot(contains('Guest tools')));
    });

    test('promptBlock declares the guest tools the skill uses', () {
      const skill = AgentSkill(
        id: 'agent_skill_diagnose-and-fix',
        name: 'Diagnose and Fix',
        description: 'x',
        category: AgentSkillCategory.cli,
        instructions: 'Run the check.',
        allowedTools: ['guestShell'],
        guestTools: ['python3', 'curl', 'jq'],
      );
      expect(skill.promptBlock,
          contains('Guest tools this skill uses via guestShell: '
              'python3, curl, jq.'));
    });

    test('allowsTool is advisory only', () {
      const skill = AgentSkill(
        id: 'agent_skill_x',
        name: 'X',
        description: 'x',
        category: AgentSkillCategory.cli,
        instructions: 'y',
        allowedTools: ['opencodeRun'],
      );
      expect(skill.allowsTool('opencodeRun'), isTrue);
      expect(skill.allowsTool('tap'), isFalse);
    });

    test('built-in ids and slugs cover the six skills', () {
      expect(AgentSkill.builtInIds.length, 6);
      expect(AgentSkill.builtInSlugs.length, 6);
      expect(AgentSkill.diagnoseAndFixSkillId, 'agent_skill_diagnose-and-fix');
      expect(AgentSkill.researchAndAnswerSkillId, 'agent_skill_research-and-answer');
      expect(AgentSkill.phoneTaskSkillId, 'agent_skill_phone-task');
      expect(AgentSkill.planAndExecuteSkillId, 'agent_skill_plan-and-execute');
      expect(AgentSkill.createImageSkillId, 'agent_skill_create-image');
      expect(AgentSkill.rememberAndRecallSkillId, 'agent_skill_remember-and-recall');
      for (final id in AgentSkill.builtInIds) {
        expect(id, startsWith('agent_skill_'));
      }
    });
  });
}
