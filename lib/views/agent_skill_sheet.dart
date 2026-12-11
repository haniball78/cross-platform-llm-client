import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../core/ui.dart';
import '../models/agent_skill.dart';
import '../models/tool_bundle.dart';
import '../services/hive_service.dart';
import '../services/inference_service.dart';
import 'create_tool_sheet.dart';

/// Creates or edits a custom agent skill: name, description,
/// category, triggers, instructions, and the (advisory) tools its
/// instructions refer to.
///
/// Opens as an app sheet from the Skills page. Returns the skill's
/// id, or null when the sheet is dismissed without saving. The
/// caller switches nothing — the list rebuilds through
/// [HiveService.agentSkillsVersion], so the new or edited skill just
/// shows up. Built-ins are never edited here: the page offers no
/// edit action for them, and [_save] refuses one defensively.
///
/// The tools are advisory only: they name the registry tools the
/// instructions refer to, so the sheet can show them. Picking a tool
/// here never grants it to a run — the bot / space / tool-bundle
/// policy stays authoritative, and [HiveService.createAgentSkill]
/// drops any name that is not a real registry tool.
///
/// AI classify ("صنّف بالذكاء"): asks the currently loaded local
/// model to suggest a category + triggers from the typed
/// name/description/instructions, and shows the suggestion for the
/// user to confirm. Applying it only fills the fields — the skill
/// is saved only when the user taps Save. With no model loaded the
/// button says so and does nothing.
Future<String?> showCreateAgentSkillSheet(
  BuildContext context, {
  AgentSkill? skill,
  AgentSkillCategory initialCategory = AgentSkillCategory.phone,
}) {
  return showAppSheet<String>(
    context,
    title: skill == null ? 'Create skill' : 'Edit ${skill.name}',
    subtitle: 'Name, category, triggers and instructions for a skill',
    builder: (ctx) => _CreateAgentSkillForm(
      skill: skill,
      initialCategory: skill?.category ?? initialCategory,
    ),
  );
}

/// A parsed AI-classify suggestion: the suggested category plus the
/// suggested triggers. Null from [parseSkillClassifyReply] means the
/// model's reply could not be understood — never a guessed category.
typedef SkillClassifySuggestion = ({
  AgentSkillCategory category,
  List<String> triggers,
});

/// Parses the model's classify reply into a suggestion. Accepts a
/// bare JSON object or JSON embedded in surrounding text; the
/// category must be one of the seven [AgentSkillCategory] names,
/// and triggers must be a list of non-empty strings. Anything else
/// (no JSON, unknown category, wrong shapes) returns null.
SkillClassifySuggestion? parseSkillClassifyReply(String reply) {
  final start = reply.indexOf('{');
  final end = reply.lastIndexOf('}');
  if (start < 0 || end <= start) return null;
  try {
    final decoded = jsonDecode(reply.substring(start, end + 1));
    if (decoded is! Map) return null;
    final category =
        AgentSkillCategoryLabel.tryFromName(decoded['category'] as String?);
    if (category == null) return null;
    final rawTriggers = decoded['triggers'];
    if (rawTriggers is! List) return null;
    final triggers = <String>[
      for (final t in rawTriggers)
        if (t is String && t.trim().isNotEmpty) t.trim(),
    ];
    return (category: category, triggers: triggers);
  } catch (_) {
    return null;
  }
}

class _CreateAgentSkillForm extends StatefulWidget {
  const _CreateAgentSkillForm({required this.skill, required this.initialCategory});

  final AgentSkill? skill;
  final AgentSkillCategory initialCategory;

  @override
  State<_CreateAgentSkillForm> createState() => _CreateAgentSkillFormState();
}

class _CreateAgentSkillFormState extends State<_CreateAgentSkillForm> {
  late final TextEditingController _name;
  late final TextEditingController _description;
  late final TextEditingController _triggers;
  late final TextEditingController _guestTools;
  late final TextEditingController _instructions;
  late AgentSkillCategory _category;
  late final Set<String> _selectedTools;
  String? _nameError;
  String? _instructionsError;
  bool _classifying = false;
  SkillClassifySuggestion? _suggestion;

  @override
  void initState() {
    super.initState();
    final skill = widget.skill;
    _name = TextEditingController(text: skill?.name ?? '');
    _description = TextEditingController(text: skill?.description ?? '');
    _triggers = TextEditingController(text: skill?.triggers.join(', ') ?? '');
    _guestTools =
        TextEditingController(text: skill?.guestTools.join(', ') ?? '');
    _instructions =
        TextEditingController(text: skill?.instructions ?? '');
    _category = widget.initialCategory;
    _selectedTools = {...?skill?.allowedTools};
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _triggers.dispose();
    _guestTools.dispose();
    _instructions.dispose();
    super.dispose();
  }

  static List<String> _parseTriggers(String text) => [
        for (final part in text.split(','))
          if (part.trim().isNotEmpty) part.trim(),
      ];

  /// Asks the currently loaded local model for a category + triggers
  /// suggestion. Uses [InferenceService.generate] directly — the
  /// same one-shot local call the chat uses — with a JSON-only
  /// instruction and a small token budget. The suggestion is shown,
  /// never applied silently: the user taps Apply to fill the fields.
  Future<void> _classify() async {
    if (_classifying) return;
    if (!Get.isRegistered<InferenceService>()) {
      showToast('No model', 'Load a model first to classify with AI.',
          tone: ToastTone.warning);
      return;
    }
    final inference = Get.find<InferenceService>();
    if (!inference.isModelLoaded.value) {
      showToast('No model loaded',
          'Load a model first to classify with AI.',
          tone: ToastTone.warning);
      return;
    }
    setState(() {
      _classifying = true;
      _suggestion = null;
    });
    try {
      final categories =
          AgentSkillCategory.values.map((c) => c.name).join(', ');
      final reply = await inference.generate(
        prompt: 'Classify this agent skill. Name: ${_name.text.trim()}\n'
            'Description: ${_description.text.trim()}\n'
            'Instructions: ${_instructions.text.trim()}\n'
            'Reply with JSON only, no other text: '
            '{"category": "<one of: $categories>", '
            '"triggers": ["<word or short phrase>", ...]} '
            'Pick the category that best fits what the skill does, '
            'and up to 8 trigger words or short phrases from the text.',
        systemPrompt:
            'You classify agent skills. Answer with JSON only, no other text.',
        maxTokens: 200,
      );
      if (!mounted) return;
      if (reply.startsWith('ERROR:')) {
        showToast('Classify failed', reply, tone: ToastTone.error);
        return;
      }
      final suggestion = parseSkillClassifyReply(reply);
      if (suggestion == null) {
        showToast('Classify failed',
            'The model did not answer with a usable category. Try again.',
            tone: ToastTone.warning);
        return;
      }
      setState(() => _suggestion = suggestion);
    } finally {
      if (mounted) setState(() => _classifying = false);
    }
  }

  void _applySuggestion() {
    final suggestion = _suggestion;
    if (suggestion == null) return;
    setState(() {
      _category = suggestion.category;
      _triggers.text = suggestion.triggers.join(', ');
      _suggestion = null;
    });
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final instructions = _instructions.text.trim();
    var valid = true;
    if (name.isEmpty) {
      setState(() => _nameError = 'Enter a name for your skill.');
      valid = false;
    }
    if (instructions.isEmpty) {
      setState(
          () => _instructionsError = 'Enter instructions for your skill.');
      valid = false;
    }
    if (!valid) return;
    // In catalog order, so a saved skill lists its tools the same
    // way its category's built-in does.
    final tools = [
      for (final category in ToolCategory.values)
        for (final tool in toolsByCategory()[category]!)
          if (_selectedTools.contains(tool.name)) tool.name,
    ];
    final hive = Get.find<HiveService>();
    final existing = widget.skill;
    if (existing == null) {
      final created = await hive.createAgentSkill(
        name: name,
        description: _description.text,
        category: _category,
        triggers: _parseTriggers(_triggers.text),
        instructions: instructions,
        allowedTools: tools,
        guestTools: _parseTriggers(_guestTools.text),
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
      description: _description.text.trim().isEmpty
          ? existing.description
          : _description.text.trim(),
      category: _category,
      triggers: _parseTriggers(_triggers.text),
      instructions: instructions,
      allowedTools: tools,
      guestTools: _parseTriggers(_guestTools.text),
    );
    await hive.saveAgentSkill(updated);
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
          label: 'Description',
          helper: 'One line for the list.',
          child: TextField(
            key: const Key('skill_description_field'),
            controller: _description,
            style: t.body,
            decoration:
                appInputDecoration(context, hint: 'What this skill is for'),
          ),
        ),
        const SizedBox(height: 12),
        AppField(
          label: 'Category',
          helper: 'Groups the skill in the list. The AI button below can '
              'suggest one from your text.',
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final category in AgentSkillCategory.values)
                ChoiceChip(
                  key: Key('skill_category_${category.name}'),
                  label: Text(category.labelAr),
                  selected: _category == category,
                  onSelected: (_) => setState(() {
                    _category = category;
                    _suggestion = null;
                  }),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          key: const Key('skill_classify_button'),
          width: double.infinity,
          child: TonalButton.neutral(
            context,
            label: _classifying ? '…يصنّف' : 'صنّف بالذكاء',
            onTap: _classify,
          ),
        ),
        if (_suggestion != null) ...[
          const SizedBox(height: 8),
          AppGroup(dividerIndent: 60, children: [
            AppRow(
              key: const Key('skill_classify_suggestion'),
              icon: Icons.auto_awesome_rounded,
              title: 'اقتراح الذكاء: ${_suggestion!.category.labelAr}',
              subtitle: _suggestion!.triggers.isEmpty
                  ? 'No triggers suggested.'
                  : 'Triggers: ${_suggestion!.triggers.join(', ')}',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    key: const Key('skill_classify_dismiss'),
                    onPressed: () => setState(() => _suggestion = null),
                    child: const Text('تجاهل'),
                  ),
                  TextButton(
                    key: const Key('skill_classify_apply'),
                    onPressed: _applySuggestion,
                    child: const Text('تطبيق'),
                  ),
                ],
              ),
            ),
          ]),
        ],
        const SizedBox(height: 12),
        AppField(
          label: 'Triggers',
          helper: 'Words or short phrases, separated by commas. The agent '
              'loads this skill when the task mentions one of them.',
          child: TextField(
            key: const Key('skill_triggers_field'),
            controller: _triggers,
            style: t.body,
            decoration:
                appInputDecoration(context, hint: 'tap, screen, phone'),
          ),
        ),
        const SizedBox(height: 12),
        AppField(
          label: 'Guest tools',
          helper: 'Programs in the Ubuntu guest this skill\'s steps run '
              'through guestShell, separated by commas. Leave empty '
              'when the skill uses app tools or chat only.',
          child: TextField(
            key: const Key('skill_guest_tools_field'),
            controller: _guestTools,
            style: t.body,
            decoration:
                appInputDecoration(context, hint: 'python3, curl'),
          ),
        ),
        const SizedBox(height: 12),
        AppField(
          label: 'Instructions',
          helper: 'How the agent should do this kind of work. Appended to '
              'the prompt when the skill loads — keep it focused, small '
              'local models pay for every token.',
          child: TextField(
            key: const Key('skill_instructions_field'),
            controller: _instructions,
            minLines: 3,
            maxLines: 8,
            style: t.body,
            decoration: appInputDecoration(
                context, hint: 'How should the agent do this work?'),
            onChanged: (_) {
              if (_instructionsError != null) {
                setState(() => _instructionsError = null);
              }
            },
          ),
        ),
        if (_instructionsError != null)
          Padding(
            padding: const EdgeInsets.only(left: 2, top: 6),
            child: Text(_instructionsError!,
                style: t.small.copyWith(color: t.red)),
          ),
        const SizedBox(height: 12),
        const SectionHeader('Tools (advisory)',
            padding: EdgeInsets.fromLTRB(4, 8, 4, 8)),
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
          child: Text(
            'The tools this skill’s instructions refer to. Advisory '
            'only — checking a tool here never grants it to a run.',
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
            AppGroup(dividerIndent: 60, children: [
              for (final tool in grouped[category]!)
                AppRow(
                  title: tool.name,
                  trailing: Checkbox(
                    key: Key('skill_tool_${tool.name}'),
                    value: _selectedTools.contains(tool.name),
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        _selectedTools.add(tool.name);
                      } else {
                        _selectedTools.remove(tool.name);
                      }
                    }),
                  ),
                  onTap: () => setState(() {
                    if (_selectedTools.contains(tool.name)) {
                      _selectedTools.remove(tool.name);
                    } else {
                      _selectedTools.add(tool.name);
                    }
                  }),
                ),
            ]),
          ],
        const SizedBox(height: 16),
        PrimaryButton(
          key: const Key('save_skill_submit'),
          label: widget.skill == null ? 'Create skill' : 'Save',
          onPressed: _save,
        ),
      ],
    );
  }
}
