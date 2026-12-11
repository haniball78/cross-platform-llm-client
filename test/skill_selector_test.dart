import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/models/agent_skill.dart';
import 'package:privatelm/services/skill_selector.dart';

/// Agent skills, Part B — the selector: pure task-text matching.
///
/// Case-insensitive, against name / description / triggers; only
/// enabled skills; sortOrder order; no match selects none.
const _phone = AgentSkill(
  id: 'agent_skill_phone-task',
  name: 'Complete a Phone Task',
  description: 'Control this phone: taps, screens, wireless adb.',
  category: AgentSkillCategory.phone,
  triggers: ['tap', 'screen', 'phone'],
  instructions: 'Read the screen before acting.',
  sortOrder: 0,
);

const _web = AgentSkill(
  id: 'agent_skill_research-and-answer',
  name: 'Research and Answer',
  description: 'Research on the web: search, open pages, verify claims.',
  category: AgentSkillCategory.browser,
  triggers: ['search the web', 'look up'],
  instructions: 'Verify every claim from the page text.',
  sortOrder: 1,
);

const _memory = AgentSkill(
  id: 'agent_skill_remember-and-recall',
  name: 'Remember and Recall',
  description: 'Remember facts worth keeping.',
  category: AgentSkillCategory.memory,
  triggers: ['remember'],
  instructions: 'Save facts with the remember tool.',
  sortOrder: 5,
);

void main() {
  test('a trigger word selects the skill, case-insensitively', () {
    expect(
      selectSkillsForTask('Please TAP the settings icon', [_phone, _web]),
      [_phone],
    );
    expect(
      selectSkillsForTask('dump the SCREEN first', [_phone, _web]),
      [_phone],
    );
  });

  test('a multi-word trigger matches as a phrase', () {
    expect(
      selectSkillsForTask('search the web for the price', [_phone, _web]),
      [_web],
    );
    expect(
      selectSkillsForTask('find the price', [_phone, _web]),
      isEmpty,
      reason: 'the phrase trigger needs the whole phrase',
    );
  });

  test('the skill name itself matches', () {
    expect(
      selectSkillsForTask('act as the Remember and Recall', [_phone, _memory]),
      [_memory],
    );
  });

  test('a description word matches', () {
    expect(
      selectSkillsForTask('check the wireless status', [_phone, _web]),
      [_phone],
      reason: '"wireless" is a description word of Complete a Phone Task',
    );
  });

  test('disabled skills never load', () {
    final disabled = _phone.copyWith(enabled: false);
    expect(selectSkillsForTask('tap the screen', [disabled]), isEmpty);
    expect(
      selectSkillsForTask('tap the screen', [disabled, _web]),
      isEmpty,
    );
  });

  test('no match loads none', () {
    expect(selectSkillsForTask('hello', [_phone, _web, _memory]), isEmpty);
    expect(selectSkillsForTask('', [_phone, _web]), isEmpty);
    expect(selectSkillsForTask('   ', [_phone]), isEmpty);
  });

  test('matches come back in sortOrder order, ties by name', () {
    final late = _web.copyWith(sortOrder: 9);
    final early = _memory.copyWith(sortOrder: 0, triggers: ['screen']);
    final result = selectSkillsForTask('tap the screen', [_phone, late, early]);
    // Both match; sortOrder ties at 0, so the name decides:
    // "Complete a Phone Task" before "Remember and Recall".
    expect(result.map((s) => s.id), [
      'agent_skill_phone-task',
      'agent_skill_remember-and-recall',
    ]);
  });

  test('several skills can match one task', () {
    final result =
        selectSkillsForTask('remember to tap the screen', [_phone, _memory]);
    expect(result, [_phone, _memory]);
  });
}
