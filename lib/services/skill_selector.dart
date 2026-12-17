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
  final scored = <(int, AgentSkill)>[];
  for (final skill in allSkills) {
    if (!skill.enabled) continue;
    // A saved routine is a task, not an instruction pack: it
    // runs by name and is never loaded as guidance.
    if (skill.isRoutine) continue;
    final strength = _matchStrength(skill, task);
    if (strength > 0) scored.add((strength, skill));
  }
  // Strong matches (trigger or name) rank before description-word
  // matches, so a capped selection keeps the skill the task
  // actually named (2026-12-16: a research task loaded Diagnose
  // and Create Image on description words and overflowed context).
  scored.sort((a, b) {
    if (a.$1 != b.$1) return b.$1.compareTo(a.$1);
    final order = a.$2.sortOrder.compareTo(b.$2.sortOrder);
    return order != 0 ? order : a.$2.name.compareTo(b.$2.name);
  });
  return [for (final s in scored) s.$2];
}

/// 2 = trigger or name match, 1 = description-word match, 0 = none.
int _matchStrength(AgentSkill skill, String task) {
  for (final trigger in skill.triggers) {
    final t = trigger.trim().toLowerCase();
    if (t.isNotEmpty && task.contains(t)) return 2;
  }
  if (skill.name.toLowerCase().isNotEmpty &&
      task.contains(skill.name.toLowerCase())) {
    return 2;
  }
  for (final word
      in skill.description.toLowerCase().split(RegExp(r'[^a-z0-9]+'))) {
    if (word.length >= 4 && task.contains(word)) return 1;
  }
  return 0;
}
