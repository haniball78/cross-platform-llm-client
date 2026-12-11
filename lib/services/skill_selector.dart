/// Selects the agent skills for one task: pure, no Flutter, no Hive.
///
/// A skill is selected when the task text (case-insensitive)
/// matches it — against its name, its description, or any of its
/// triggers. Only enabled skills are ever selected; the result is
/// in [AgentSkill.sortOrder] order (ties by name), so the prompt
/// blocks are deterministic. No match selects none: a run with no
/// matching skill loads no skill blocks at all.
///
/// Matching rules, in order:
/// - a trigger (trimmed, non-empty) appears in the task text;
/// - the skill name appears in the task text;
/// - a word of 4+ letters from the description appears in the task
///   text (so "check the wireless status" still finds the Phone
///   Operator through its description, not only through a trigger).
///
/// Selection never widens the tool universe — it only returns
/// skills; which tools exist is decided elsewhere (bot / space /
/// tool-bundle policy), and a selected skill's [AgentSkill.allowedTools]
/// grants nothing.
library;

import '../models/agent_skill.dart';

/// The enabled skills in [allSkills] whose name, description, or
/// triggers match [taskText] (case-insensitive), in sortOrder order.
List<AgentSkill> selectSkillsForTask(
  String taskText,
  List<AgentSkill> allSkills,
) {
  final task = taskText.toLowerCase();
  if (task.trim().isEmpty) return const [];
  final selected = <AgentSkill>[];
  for (final skill in allSkills) {
    if (!skill.enabled) continue;
    if (_matches(skill, task)) selected.add(skill);
  }
  selected.sort((a, b) {
    final order = a.sortOrder.compareTo(b.sortOrder);
    return order != 0 ? order : a.name.compareTo(b.name);
  });
  return selected;
}

bool _matches(AgentSkill skill, String task) {
  for (final trigger in skill.triggers) {
    final t = trigger.trim().toLowerCase();
    if (t.isNotEmpty && task.contains(t)) return true;
  }
  if (skill.name.toLowerCase().isNotEmpty &&
      task.contains(skill.name.toLowerCase())) {
    return true;
  }
  for (final word in skill.description.toLowerCase().split(RegExp(r'[^a-z0-9]+'))) {
    if (word.length >= 4 && task.contains(word)) return true;
  }
  return false;
}
