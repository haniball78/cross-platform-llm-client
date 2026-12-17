import 'package:flutter/material.dart';
import '../core/l10n.dart';
import 'package:get/get.dart';

import '../core/ui.dart';
import '../models/tool_bundle.dart';
import '../services/hive_service.dart';
import '../services/tool_registry.dart';

/// Creates or edits a custom tool bundle: name, category, instructions,
/// and the tools it provides.
///
/// Opens as an app sheet from the Tools page. Returns the tool bundle's
/// id, or null when the sheet is dismissed without saving. The
/// caller switches nothing — the list rebuilds through
/// [HiveService.toolBundlesVersion], so the new or edited tool bundle just
/// shows up. Built-ins are never edited here: the page offers no
/// edit action for them, and [_save] refuses one defensively.
///
/// A tool bundle's tools are picked from every [ToolRegistry.all] tool
/// except `listTools`, grouped by the same five categories as the
/// catalog — a tool already in another built-in tool bundle is still
/// pickable; tool bundles may overlap, and the engine loads the union.
/// At least one tool is required: a tool bundle with no tools promises
/// nothing and only costs the model a prompt line.
Future<String?> showCreateToolSheet(
  BuildContext context, {
  ToolBundle? toolBundle,
  ToolCategory initialCategory = ToolCategory.phone,
}) {
  return showAppSheet<String>(
    context,
    title: toolBundle == null ? 'Create tool bundle' : 'Edit ${toolBundle.name}',
    subtitle: 'ui_name_category_instructions_and_tools_for_a_tool_'.loc,
    builder: (ctx) => _CreateToolForm(
      toolBundle: toolBundle,
      initialCategory: toolBundle?.category ?? initialCategory,
    ),
  );
}

/// The registry tools grouped by the catalog category that provides
/// them, in the catalog's order within each category. `listTools`
/// belongs to no tool bundle and is never listed. A tool the catalog does
/// not cover (a registry addition the catalog has not caught up
/// with) is dropped here — [tool_bundle_test] asserts the catalog covers
/// every registry tool exactly once, so that case cannot happen
/// without a failing test.
Map<ToolCategory, List<ToolDefinition>> toolsByCategory() {
  final grouped = <ToolCategory, List<ToolDefinition>>{
    for (final c in ToolCategory.values) c: [],
  };
  for (final category in ToolCategory.values) {
    final builtIn =
        ToolBundle.builtIns.firstWhere((s) => s.category == category);
    for (final name in builtIn.toolNames) {
      final tool = ToolRegistry.byName(name);
      if (tool != null) grouped[category]!.add(tool);
    }
  }
  return grouped;
}

class _CreateToolForm extends StatefulWidget {
  const _CreateToolForm({required this.toolBundle, required this.initialCategory});

  final ToolBundle? toolBundle;
  final ToolCategory initialCategory;

  @override
  State<_CreateToolForm> createState() => _CreateToolFormState();
}

class _CreateToolFormState extends State<_CreateToolForm> {
  late final TextEditingController _name;
  late final TextEditingController _instructions;
  late ToolCategory _category;
  late final Set<String> _selected;
  String? _nameError;
  String? _toolsError;

  @override
  void initState() {
    super.initState();
    final toolBundle = widget.toolBundle;
    _name = TextEditingController(text: toolBundle?.name ?? '');
    _instructions = TextEditingController(text: toolBundle?.systemCard ?? '');
    _category = widget.initialCategory;
    _selected = {...?toolBundle?.toolNames};
  }

  @override
  void dispose() {
    _name.dispose();
    _instructions.dispose();
    super.dispose();
  }

  /// The one-line description for a tool bundle, derived from its
  /// instructions exactly like [HiveService.createToolBundle] derives
  /// it: the first line, or 'Custom tool bundle' when there are none.
  static String _descriptionFor(String instructions) {
    final first = instructions.trim().split('\n').first.trim();
    if (first.isEmpty) return 'Custom tool bundle';
    return first.length > 80 ? '${first.substring(0, 80)}…' : first;
  }

  /// The instructions card, exactly like [HiveService.createToolBundle]:
  /// the typed instructions, or the default card when empty.
  static String _systemCardFor(String instructions) {
    final trimmed = instructions.trim();
    return trimmed.isEmpty
        ? 'Use this tool bundle\'s tools when the task needs them.'
        : trimmed;
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    var valid = true;
    if (name.isEmpty) {
      setState(() => _nameError = 'Enter a name for your tool bundle.');
      valid = false;
    }
    if (_selected.isEmpty) {
      setState(() => _toolsError = 'Choose at least one tool.');
      valid = false;
    }
    if (!valid) return;
    // In catalog order, so a saved tool bundle lists its tools the same
    // way its category's built-in does.
    final tools = [
      for (final category in ToolCategory.values)
        for (final tool in toolsByCategory()[category]!)
          if (_selected.contains(tool.name)) tool.name,
    ];
    final hive = Get.find<HiveService>();
    final existing = widget.toolBundle;
    if (existing == null) {
      final created = await hive.createToolBundle(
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
    await hive.saveToolBundle(updated);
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
          label: 'ui_name'.loc,
          child: TextField(
            key: const Key('tool_name_field'),
            controller: _name,
            textCapitalization: TextCapitalization.words,
            style: t.body,
            decoration: appInputDecoration(context, hint: 'Tool bundle name'),
            onChanged: (_) {
              if (_nameError != null) setState(() => _nameError = null);
            },
          ),
        ),
        if (_nameError != null)
          Padding(
            padding: EdgeInsets.only(left: 2, top: 6),
            child: Text(_nameError!, style: t.small.copyWith(color: t.red)),
          ),
        SizedBox(height: 12),
        AppField(
          label: 'ui_category'.loc,
          helper: 'Groups the tool bundle in the list. A tool bundle can still pick '
              'tools from any category below.',
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final category in ToolCategory.values)
                ChoiceChip(
                  key: Key('tool_category_${category.name}'),
                  label: Text(category.labelAr),
                  selected: _category == category,
                  onSelected: (_) => setState(() => _category = category),
                ),
            ],
          ),
        ),
        SizedBox(height: 12),
        AppField(
          label: 'ui_instructions'.loc,
          helper: 'What this tool bundle is for and how the agent should use '
              'its tools. Prepended to the prompt when the tool bundle loads — '
              'keep it short, small local models pay for every token.',
          child: TextField(
            key: const Key('tool_instructions_field'),
            controller: _instructions,
            minLines: 3,
            maxLines: 8,
            style: t.body,
            decoration: appInputDecoration(
                context, hint: 'How should the agent use this tool bundle?'),
          ),
        ),
        SizedBox(height: 12),
        SectionHeader('Tools',
            padding: EdgeInsets.fromLTRB(4, 8, 4, 8)),
        Padding(
          padding: EdgeInsets.fromLTRB(6, 0, 6, 8),
          child: Text(
            'ui_only_the_checked_tools_exist_for_the_agent_when_'.loc +
            'loads. listTools is always on — it is how the model finds '
            'the rest.',
            style: t.small,
          ),
        ),
        for (final category in ToolCategory.values)
          if (grouped[category]!.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 8, 6, 4),
              child: Text(
                '${category.labelAr} · ${category.label}',
                style: t.small.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            AppGroup(dividerIndent: 68, children: [
              for (final tool in grouped[category]!)
                AppRow(
                  title: tool.name,
                  subtitle: _toolSubtitle(tool),
                  trailing: Checkbox(
                    key: Key('tool_bundle_tool_${tool.name}'),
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
          key: const Key('save_tool_submit'),
          label: widget.toolBundle == null ? 'Create tool bundle' : 'Save',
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
