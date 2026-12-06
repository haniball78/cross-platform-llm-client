import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../core/ui.dart';
import '../models/bot.dart';
import '../models/skill.dart';
import '../services/hive_service.dart';

/// Per-bot skill assignment (slice 3): which skills a bot loads.
///
/// Opens from a bot's row in Settings → Bots. Checkboxes for every
/// skill, grouped by category. Assignment and enabled are separate:
/// a skill assigned here but switched off in Skills stays off until
/// it is re-enabled there — the row says so, greyed, and stays
/// checkable. Saving writes the bot's skillIds via
/// HiveService.saveBot; built-ins are assignable too, their
/// defaults are just defaults, not locks. When nothing changed,
/// nothing is written, so a bot on "all skills" (null) keeps null
/// instead of turning into an explicit list that would miss a skill
/// added later. The engine reads skillIds in a later slice; this
/// sheet only stores the assignment.
Future<void> showBotSkillsSheet(BuildContext context, Bot bot) async {
  await showAppSheet<void>(
    context,
    title: 'Skills for ${bot.name}',
    subtitle: 'Which skills this bot loads. A skill switched off in '
        'Skills stays off even when assigned here.',
    builder: (ctx) => _BotSkillsForm(bot: bot),
  );
}

class _BotSkillsForm extends StatefulWidget {
  const _BotSkillsForm({required this.bot});

  final Bot bot;

  @override
  State<_BotSkillsForm> createState() => _BotSkillsFormState();
}

class _BotSkillsFormState extends State<_BotSkillsForm> {
  late final List<Skill> _skills;
  late final Set<String> _initial;
  late Set<String> _checked;

  @override
  void initState() {
    super.initState();
    _skills = Get.find<HiveService>().getSkills();
    // Null means all skills: every box starts checked.
    _initial = widget.bot.skillIds == null
        ? {for (final s in _skills) s.id}
        : {...widget.bot.skillIds!};
    _checked = {..._initial};
  }

  bool get _dirty =>
      _checked.length != _initial.length ||
      !_checked.containsAll(_initial);

  Future<void> _save() async {
    if (!_dirty) {
      Navigator.of(context).pop();
      return;
    }
    // Catalog order, so the stored list reads in the same order
    // every time regardless of the tap order.
    final ids = [
      for (final s in _skills)
        if (_checked.contains(s.id)) s.id
    ];
    await Get.find<HiveService>()
        .saveBot(widget.bot.copyWith(skillIds: ids));
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final byCategory = <SkillCategory, List<Skill>>{
      for (final c in SkillCategory.values) c: [],
    };
    for (final skill in _skills) {
      byCategory[skill.category]!.add(skill);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
          child: Text(
            'Assigned skills load when this bot runs. A skill that is '
            'switched off in Skills stays off until you re-enable it '
            'there.',
            style: t.small,
          ),
        ),
        for (final category in SkillCategory.values)
          if (byCategory[category]!.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 8, 6, 4),
              child: Text(
                '${category.labelAr} · ${category.label}',
                style: t.small.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            AppGroup(dividerIndent: 60, children: [
              for (final skill in byCategory[category]!)
                Opacity(
                  // A disabled skill is greyed but still checkable:
                  // assignment and enabled are separate.
                  opacity: skill.enabled ? 1.0 : 0.55,
                  child: AppRow(
                    title: skill.name,
                    subtitle: skill.enabled
                        ? skill.description
                        : '${skill.description} · Off',
                    trailing: Checkbox(
                      key: Key('bot_skill_${skill.id}'),
                      value: _checked.contains(skill.id),
                      onChanged: (v) => setState(() {
                        if (v == true) {
                          _checked.add(skill.id);
                        } else {
                          _checked.remove(skill.id);
                        }
                      }),
                    ),
                    onTap: () => setState(() {
                      if (_checked.contains(skill.id)) {
                        _checked.remove(skill.id);
                      } else {
                        _checked.add(skill.id);
                      }
                    }),
                  ),
                ),
            ]),
          ],
        const SizedBox(height: 16),
        PrimaryButton(
          key: const Key('save_bot_skills'),
          label: 'Save',
          onPressed: _save,
        ),
      ],
    );
  }
}
