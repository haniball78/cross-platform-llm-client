import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../core/ui.dart';
import '../models/skill.dart';
import '../services/hive_service.dart';
import 'create_skill_sheet.dart';

/// Skills slice 2 — the management page: every skill grouped by
/// category, with an enabled switch, and create / edit / delete for
/// custom skills.
///
/// The list observes [HiveService.skillsVersion] through Obx, so a
/// save or delete from the sheet rebuilds it without a navigation
/// round-trip. Built-ins can be switched on and off but never edited
/// or deleted: the catalog is what every skill id in the engine
/// resolves against. A disabled skill is listed but never loaded —
/// the switch is the whole point of the page: a run loads only the
/// skills it needs, and a skill the user never wants costs nothing.
///
/// Per-bot assignment is a later slice: this page manages skills,
/// it does not attach them to bots.
class SkillsPage extends StatelessWidget {
  const SkillsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return Scaffold(
      backgroundColor: t.bg,
      appBar: appScreenBar(context, title: 'Skills'),
      body: ListView(
        padding: kPagePadding,
        children: [
          AppGroup(dividerIndent: 60, children: [
            AppRow(
              key: const Key('create_skill_row'),
              icon: Icons.add_rounded,
              title: 'Create skill',
              subtitle: 'Name, category, instructions and tools',
              chevron: true,
              onTap: () => showCreateSkillSheet(context),
            ),
          ]),
          if (Get.isRegistered<HiveService>())
            Obx(() {
              final hive = Get.find<HiveService>();
              // Read so the list rebuilds on every skill save/delete.
              hive.skillsVersion.value;
              final skills = hive.getSkills();
              final byCategory = <SkillCategory, List<Skill>>{
                for (final c in SkillCategory.values) c: [],
              };
              for (final skill in skills) {
                byCategory[skill.category]!.add(skill);
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final category in SkillCategory.values) ...[
                    SectionHeader(
                        '${category.labelAr} · ${category.label}',
                        padding: const EdgeInsets.fromLTRB(4, 8, 4, 8)),
                    AppGroup(dividerIndent: 60, children: [
                      for (final skill in byCategory[category]!)
                        _SkillRow(skill: skill),
                    ]),
                  ],
                ],
              );
            }),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              'A skill is a named bundle of tools. The agent loads only '
              'the skills a run needs, so it sees fewer tools and stays '
              'focused. Built-in skills ship with the app; custom skills '
              'are yours to edit and delete.',
              style: t.small,
            ),
          ),
        ],
      ),
    );
  }
}

IconData _categoryIcon(SkillCategory category) => switch (category) {
      SkillCategory.phone => Icons.smartphone_rounded,
      SkillCategory.browser => Icons.public_rounded,
      SkillCategory.files => Icons.folder_outlined,
      SkillCategory.memory => Icons.psychology_outlined,
      SkillCategory.cli => Icons.terminal_rounded,
    };

String _toolCountLabel(int count) =>
    count == 1 ? '1 tool' : '$count tools';

/// One skill row: name, description, tool count, and the enabled
/// switch. Custom skills also get edit and delete actions, and
/// tapping the row opens the editor; built-ins get the switch only.
class _SkillRow extends StatelessWidget {
  const _SkillRow({required this.skill});

  final Skill skill;

  Future<void> _toggle() async {
    if (!Get.isRegistered<HiveService>()) return;
    await Get.find<HiveService>()
        .saveSkill(skill.copyWith(enabled: !skill.enabled));
  }

  Future<void> _edit(BuildContext context) async {
    await showCreateSkillSheet(context, skill: skill);
  }

  /// Deletes a custom skill after a confirm sheet. The list rebuilds
  /// through skillsVersion; nothing else points at a skill yet, so
  /// no session migration is needed.
  Future<void> _delete(BuildContext context) async {
    final confirmed = await confirmSheet(
      context,
      title: 'Delete ${skill.name}?',
      message: 'Chats using this skill will lose it.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!confirmed) return;
    final removed =
        await Get.find<HiveService>().deleteSkill(skill.id);
    if (!removed) return;
    if (context.mounted) {
      showToast('Deleted', '${skill.name} removed.',
          tone: ToastTone.success);
    }
  }

  @override
  Widget build(BuildContext context) {
    final toggle = Switch(
      key: Key('skill_switch_${skill.id}'),
      value: skill.enabled,
      onChanged: (_) => _toggle(),
    );
    return AppRow(
      icon: _categoryIcon(skill.category),
      title: skill.name,
      subtitle:
          '${skill.description} · ${_toolCountLabel(skill.toolNames.length)}',
      trailing: skill.isBuiltIn
          ? toggle
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  key: Key('edit_skill_${skill.id}'),
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => _edit(context),
                ),
                IconButton(
                  key: Key('delete_skill_${skill.id}'),
                  icon: const Icon(Icons.delete_outline_rounded),
                  onPressed: () => _delete(context),
                ),
                toggle,
              ],
            ),
      onTap: skill.isBuiltIn ? null : () => _edit(context),
    );
  }
}
