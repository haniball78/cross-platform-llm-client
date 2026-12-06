import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../core/ui.dart';
import '../models/skill.dart';
import '../services/hive_service.dart';
import '../services/tool_registry.dart';

/// Creates or edits a custom skill: name, category, instructions,
/// and the tools it provides.
///
/// Opens as an app sheet from the Skills page. Returns the skill's
/// id, or null when the sheet is dismissed without saving. The
/// caller switches nothing — the list rebuilds through
/// [HiveService.skillsVersion], so the new or edited skill just
/// shows up. Built-ins are never edited here: the page offers no
/// edit action for them, and [_save] refuses one defensively.
///
/// A skill's tools are picked from every [ToolRegistry.all] tool
/// except `listTools`, grouped by the same five categories as the
/// catalog — a tool already in another built-in skill is still
/// pickable; skills may overlap, and the engine loads the union.
/// At least one tool is required: a skill with no tools promises
/// nothing and only costs the model a prompt line.
Future<String?> showCreateSkillSheet(
  BuildContext context, {
  Skill? skill,
  SkillCategory initialCategory = SkillCategory.phone,
}) {
  return showAppSheet<String>(
    context,
    title: skill == null ? 'Create skill' : 'Edit ${skill.name}',
    subtitle: 'Name, category, instructions and tools for a skill',
    builder: (ctx) => _CreateSkillForm(
      skill: skill,
      initialCategory: skill?.category ?? initialCategory,
    ),
  );
}

/// The registry tools grouped by the catalog category that provides
/// them, in the catalog's order within each category. `listTools`
/// belongs to no skill and is never listed. A tool the catalog does
/// not cover (a registry addition the catalog has not caught up
/// with) is dropped here — [skill_test] asserts the catalog covers
/// every registry tool exactly once, so that case cannot happen
/// without a failing test.
Map<SkillCategory, List<ToolDefinition>> toolsByCategory() {
  final grouped = <SkillCategory, List<ToolDefinition>>{
    for (final c in SkillCategory.values) c: [],
  };
  for (final category in SkillCategory.values) {
    final builtIn =
        Skill.builtIns.firstWhere((s) => s.category == category);
    for (final name in builtIn.toolNames) {
      final tool = ToolRegistry.byName(name);
      if (tool != null) grouped[category]!.add(tool);
    }
  }
  return grouped;
}

class _CreateSkillForm extends StatefulWidget {
  const _CreateSkillForm({required this.skill, required this.initialCategory});

  final Skill? skill;
  final SkillCategory initialCategory;

  @override
  State<_CreateSkillForm> createState() => _CreateSkillFormState();
}

class _CreateSkillFormState extends State<_CreateSkillForm> {
  late final TextEditingController _name;
  late final TextEditingController _instructions;
  late SkillCategory _category;
  late final Set<String> _selected;
  String? _nameError;
  String? _toolsError;

  @override
  void initState() {
    super.initState();
    final skill = widget.skill;
    _name = TextEditingController(text: skill?.name ?? '');
    _instructions = TextEditingController(text: skill?.systemCard ?? '');
    _category = widget.initialCategory;
    _selected = {...?skill?.toolNames};
  }

  @override
  void dispose() {
    _name.dispose();
    _instructions.dispose();
    super.dispose();
  }

  /// The one-line description for a skill, derived from its
  /// instructions exactly like [HiveService.createSkill] derives
  /// it: the first line, or 'Custom skill' when there are none.
  static String _descriptionFor(String instructions) {
    final first = instructions.trim().split('\n').first.trim();
    if (first.isEmpty) return 'Custom skill';
    return first.length > 80 ? '${first.substring(0, 80)}…' : first;
  }

  /// The instructions card, exactly like [HiveService.createSkill]:
  /// the typed instructions, or the default card when empty.
  static String _systemCardFor(String instructions) {
    final trimmed = instructions.trim();
    return trimmed.isEmpty
        ? 'Use this skill\'s tools when the task needs them.'
        : trimmed;
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    var valid = true;
    if (name.isEmpty) {
      setState(() => _nameError = 'Enter a name for your skill.');
      valid = false;
    }
    if (_selected.isEmpty) {
      setState(() => _toolsError = 'Choose at least one tool.');
      valid = false;
    }
    if (!valid) return;
    // In catalog order, so a saved skill lists its tools the same
    // way its category's built-in does.
    final tools = [
      for (final category in SkillCategory.values)
        for (final tool in toolsByCategory()[category]!)
          if (_selected.contains(tool.name)) tool.name,
    ];
    final hive = Get.find<HiveService>();
    final existing = widget.skill;
    if (existing == null) {
      final created = await hive.createSkill(
        name: name,
        category: _category,
        instructions: _instructions.text,
        toolNames: tools,
      );
      if (!mounted) return;
      Navigator.of(context).pop(created.id);
      return;
    }
    // Defensive: the page never opens the sheet for a built-in, but
    // a built-in must never be overwritten through this path.
    if (existing.isBuiltIn) return;
    final updated = existing.copyWith(
      name: name,
      description: _descriptionFor(_instructions.text),
      systemCard: _systemCardFor(_instructions.text),
      toolNames: tools,
      category: _category,
    );
    await hive.saveSkill(updated);
    if (!mounted) return;
    Navigator.of(context).pop(updated.id);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final grouped = toolsByCategory();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        AppField(
          label: 'Name',
          child: TextField(
            key: const Key('skill_name_field'),
            controller: _name,
            textCapitalization: TextCapitalization.words,
            style: t.body,
            decoration: appInputDecoration(context, hint: 'Skill name'),
            onChanged: (_) {
              if (_nameError != null) setState(() => _nameError = null);
            },
          ),
        ),
        if (_nameError != null)
          Padding(
            padding: const EdgeInsets.only(left: 2, top: 6),
            child: Text(_nameError!, style: t.small.copyWith(color: t.red)),
          ),
        const SizedBox(height: 12),
        AppField(
          label: 'Category',
          helper: 'Groups the skill in the list. A skill can still pick '
              'tools from any category below.',
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final category in SkillCategory.values)
                ChoiceChip(
                  key: Key('skill_category_${category.name}'),
                  label: Text(category.labelAr),
                  selected: _category == category,
                  onSelected: (_) => setState(() => _category = category),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        AppField(
          label: 'Instructions',
          helper: 'What this skill is for and how the agent should use '
              'its tools. Prepended to the prompt when the skill loads — '
              'keep it short, small local models pay for every token.',
          child: TextField(
            key: const Key('skill_instructions_field'),
            controller: _instructions,
            minLines: 3,
            maxLines: 8,
            style: t.body,
            decoration: appInputDecoration(
                context, hint: 'How should the agent use this skill?'),
          ),
        ),
        const SizedBox(height: 12),
        const SectionHeader('Tools',
            padding: EdgeInsets.fromLTRB(4, 8, 4, 8)),
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
          child: Text(
            'Only the checked tools exist for the agent when this skill '
            'loads. listTools is always on — it is how the model finds '
            'the rest.',
            style: t.small,
          ),
        ),
        for (final category in SkillCategory.values)
          if (grouped[category]!.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 8, 6, 4),
              child: Text(
                '${category.labelAr} · ${category.label}',
                style: t.small.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            AppGroup(dividerIndent: 60, children: [
              for (final tool in grouped[category]!)
                AppRow(
                  title: tool.name,
                  subtitle: _toolSubtitle(tool),
                  trailing: Checkbox(
                    key: Key('skill_tool_${tool.name}'),
                    value: _selected.contains(tool.name),
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        _selected.add(tool.name);
                        if (_toolsError != null) _toolsError = null;
                      } else {
                        _selected.remove(tool.name);
                      }
                    }),
                  ),
                  onTap: () => setState(() {
                    if (_selected.contains(tool.name)) {
                      _selected.remove(tool.name);
                    } else {
                      _selected.add(tool.name);
                      if (_toolsError != null) _toolsError = null;
                    }
                  }),
                ),
            ]),
          ],
        if (_toolsError != null)
          Padding(
            padding: const EdgeInsets.only(left: 2, top: 6),
            child: Text(_toolsError!, style: t.small.copyWith(color: t.red)),
          ),
        const SizedBox(height: 16),
        PrimaryButton(
          key: const Key('save_skill_submit'),
          label: widget.skill == null ? 'Create skill' : 'Save',
          onPressed: _save,
        ),
      ],
    );
  }

  /// The first sentence of the tool description — the full text names
  /// every argument, which is noise in a checkbox list.
  static String _toolSubtitle(ToolDefinition tool) {
    final text = tool.description.trim();
    final dot = text.indexOf('. ');
    final first = dot > 0 ? text.substring(0, dot + 1) : text;
    if (first.length <= 140) return first;
    return '${first.substring(0, 139)}…';
  }
}
