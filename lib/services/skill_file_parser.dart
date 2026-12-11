/// Parses a SKILL.md file (frontmatter + markdown body) into an
/// [AgentSkill].
///
/// Format — the file starts with a `---` frontmatter block, then the
/// markdown body, which becomes the skill's instructions:
///
/// ```markdown
/// ---
/// name: Diagnose and Fix
/// description: One line.
/// category: phone
/// triggers: tap, screen, phone
/// tools: dumpScreen, tap
/// guestTools: python3, curl
/// ---
///
/// # Diagnose and Fix
/// ...
/// ```
///
/// Missing `name`, `description`, `category`, or body → a
/// [FormatException] naming the file and the field: a skill without
/// a name or instructions cannot be selected or loaded honestly.
/// A bad `category` → a [FormatException] (the strict
/// [AgentSkillCategoryLabel.fromName]), never a silent fallback to a
/// wrong category. Missing `triggers` / `tools` / `guestTools`
/// default to empty lists — a skill may legitimately name no tools
/// (Create an Image) and no guest programs (a phone skill runs
/// through app tools, not the guest). `guestTools` declares the
/// Ubuntu-guest programs the body's executable steps invoke.
///
/// Pure Dart — no Flutter — so it is unit-testable on its own.
library;

import '../models/agent_skill.dart';

/// Parses [content] (one SKILL.md file) into an [AgentSkill] with
/// id `agent_skill_<slug>` and [sortOrder]. Throws [FormatException]
/// on a missing frontmatter block, a missing required field, or an
/// unknown category.
AgentSkill parseSkillFile(
  String slug,
  String content, {
  int sortOrder = 0,
}) {
  final lines = content.split('\n');
  var i = 0;
  // Skip leading blank lines, then the opening fence must be there.
  while (i < lines.length && lines[i].trim().isEmpty) {
    i++;
  }
  if (i >= lines.length || lines[i].trim() != '---') {
    throw FormatException(
        'SKILL.md for "$slug": missing opening --- frontmatter block');
  }
  i++;
  final fields = <String, String>{};
  var closed = false;
  for (; i < lines.length; i++) {
    final line = lines[i];
    if (line.trim() == '---') {
      closed = true;
      i++;
      break;
    }
    if (line.trim().isEmpty) continue;
    final colon = line.indexOf(':');
    if (colon <= 0) {
      throw FormatException(
          'SKILL.md for "$slug": frontmatter line has no key: "$line"');
    }
    final key = line.substring(0, colon).trim();
    final value = line.substring(colon + 1).trim();
    fields[key] = value;
  }
  if (!closed) {
    throw FormatException(
        'SKILL.md for "$slug": frontmatter block is never closed');
  }
  final body = lines.sublist(i).join('\n').trim();
  if (body.isEmpty) {
    throw FormatException(
        'SKILL.md for "$slug": empty instruction body after frontmatter');
  }
  final name = fields['name']?.trim() ?? '';
  if (name.isEmpty) {
    throw FormatException('SKILL.md for "$slug": missing "name" in frontmatter');
  }
  final description = fields['description']?.trim() ?? '';
  if (description.isEmpty) {
    throw FormatException(
        'SKILL.md for "$slug": missing "description" in frontmatter');
  }
  final categoryRaw = fields['category']?.trim();
  if (categoryRaw == null || categoryRaw.isEmpty) {
    throw FormatException(
        'SKILL.md for "$slug": missing "category" in frontmatter');
  }
  late final AgentSkillCategory category;
  try {
    category = AgentSkillCategoryLabel.fromName(categoryRaw);
  } on FormatException {
    throw FormatException(
        'SKILL.md for "$slug": unknown category "$categoryRaw"');
  }
  return AgentSkill(
    id: 'agent_skill_$slug',
    name: name,
    description: description,
    category: category,
    triggers: _parseList(fields['triggers']),
    instructions: body,
    allowedTools: _parseList(fields['tools']),
    guestTools: _parseList(fields['guestTools']),
    sortOrder: sortOrder,
    isBuiltIn: true,
  );
}

/// One comma-separated list, optionally wrapped in `[...]`.
/// Empty entries are dropped; duplicates collapse in order.
List<String> _parseList(String? raw) {
  if (raw == null) return const [];
  var text = raw.trim();
  if (text.startsWith('[') && text.endsWith(']')) {
    text = text.substring(1, text.length - 1);
  }
  final result = <String>[];
  for (final part in text.split(',')) {
    final item = part.trim();
    if (item.isEmpty || result.contains(item)) continue;
    result.add(item);
  }
  return result;
}
