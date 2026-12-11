import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../core/ui.dart';
import '../models/agent_skill.dart';
import '../services/hive_service.dart';
import 'agent_skill_sheet.dart';

/// Agent skills — the management page: every skill grouped by
/// category, with an enable switch, up/down reorder, and create /
/// edit / delete for custom skills.
///
/// The list observes [HiveService.agentSkillsVersion] through Obx,
/// so a save or delete from the sheet rebuilds it without a
/// navigation round-trip. Built-ins can be switched on and off and
/// reordered but never edited or deleted: they ship as bundled
/// SKILL.md files. A disabled skill is listed but never selected
/// by the engine — the switch is the whole point of the page.
///
/// While the startup asset load is still running
/// ([HiveService.agentSkillsReady] false) the page shows a loader,
/// never an empty list that would read as "no skills".
class AgentSkillsPage extends StatelessWidget {
  const AgentSkillsPage({super.key});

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
              subtitle: 'Name, category, triggers and instructions',
              chevron: true,
              onTap: () => showCreateAgentSkillSheet(context),
            ),
          ]),
          if (Get.isRegistered<HiveService>())
            Obx(() {
              final hive = Get.find<HiveService>();
              // Read so the list rebuilds on every skill save/delete.
              hive.agentSkillsVersion.value;
              if (!hive.agentSkillsReady.value) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 48),
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              final skills = hive.getAgentSkills();
              final byCategory = <AgentSkillCategory, List<AgentSkill>>{
                for (final c in AgentSkillCategory.values) c: [],
              };
              for (final skill in skills) {
                byCategory[skill.category]!.add(skill);
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final category in AgentSkillCategory.values) ...[
                    SectionHeader(
                        '${category.labelAr} · ${category.label}',
                        padding: const EdgeInsets.fromLTRB(4, 8, 4, 8)),
                    AppGroup(dividerIndent: 60, children: [
                      for (final skill in byCategory[category]!)
                        _AgentSkillRow(skill: skill, allSkills: skills),
                    ]),
                  ],
                ],
              );
            }),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              'A skill is an instruction pack the agent loads when the '
              'task matches it — how to do a kind of work well. A skill '
              'never grants tools: it only guides how the tools the run '
              'already has are used. Built-in skills ship with the app; '
              'custom skills are yours to edit and delete.',
              style: t.small,
            ),
          ),
        ],
      ),
    );
  }
}

IconData _categoryIcon(AgentSkillCategory category) =>
    switch (category) {
      AgentSkillCategory.phone => Icons.smartphone_rounded,
      AgentSkillCategory.browser => Icons.public_rounded,
      AgentSkillCategory.files => Icons.folder_outlined,
      AgentSkillCategory.memory => Icons.psychology_outlined,
      AgentSkillCategory.cli => Icons.terminal_rounded,
      AgentSkillCategory.media => Icons.image_outlined,
      AgentSkillCategory.planning => Icons.checklist_rounded,
    };

/// One skill row: name, description, trigger count, the enable
/// switch, and up/down reorder. Custom skills also get edit and
/// delete actions, and tapping the row opens the editor; built-ins
/// get reorder + the switch only.
class _AgentSkillRow extends StatelessWidget {
  const _AgentSkillRow({required this.skill, required this.allSkills});

  final AgentSkill skill;
  final List<AgentSkill> allSkills;

  Future<void> _toggle() async {
    if (!Get.isRegistered<HiveService>()) return;
    await Get.find<HiveService>()
        .saveAgentSkill(skill.copyWith(enabled: !skill.enabled));
  }

  /// Moves this skill one step in the page order by swapping
  /// [AgentSkill.sortOrder] with the neighbour in that direction.
  /// The first skill cannot move up, the last cannot move down.
  Future<void> _move(int direction) async {
    if (!Get.isRegistered<HiveService>()) return;
    final hive = Get.find<HiveService>();
    final ordered = hive.getAgentSkills();
    final index = ordered.indexWhere((s) => s.id == skill.id);
    final other = index + direction;
    if (index < 0 || other < 0 || other >= ordered.length) return;
    final neighbour = ordered[other];
    await hive.saveAgentSkill(
        skill.copyWith(sortOrder: neighbour.sortOrder));
    await hive.saveAgentSkill(
        neighbour.copyWith(sortOrder: skill.sortOrder));
  }

  Future<void> _edit(BuildContext context) async {
    await showCreateAgentSkillSheet(context, skill: skill);
  }

  /// Deletes a custom skill after a confirm sheet. The list rebuilds
  /// through agentSkillsVersion; no run points at a skill by id (the
  /// engine selects by matching the task text), so no migration is
  /// needed.
  Future<void> _delete(BuildContext context) async {
    final confirmed = await confirmSheet(
      context,
      title: 'Delete ${skill.name}?',
      message: 'The agent will stop loading this skill.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!confirmed) return;
    final removed = await Get.find<HiveService>().deleteAgentSkill(skill.id);
    if (!removed) return;
    if (context.mounted) {
      showToast('Deleted', '${skill.name} removed.',
          tone: ToastTone.success);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ordered = allSkills;
    final index = ordered.indexWhere((s) => s.id == skill.id);
    final canMoveUp = index > 0;
    final canMoveDown = index >= 0 && index < ordered.length - 1;
    final toggle = Switch(
      key: Key('skill_switch_${skill.id}'),
      value: skill.enabled,
      onChanged: (_) => _toggle(),
    );
    final reorder = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          key: Key('skill_move_up_${skill.id}'),
          icon: const Icon(Icons.arrow_upward_rounded),
          onPressed: canMoveUp ? () => _move(-1) : null,
        ),
        IconButton(
          key: Key('skill_move_down_${skill.id}'),
          icon: const Icon(Icons.arrow_downward_rounded),
          onPressed: canMoveDown ? () => _move(1) : null,
        ),
      ],
    );
    return AppRow(
      icon: _categoryIcon(skill.category),
      title: skill.name,
      subtitle: '${skill.description} · ${skill.triggers.length} '
          'trigger${skill.triggers.length == 1 ? '' : 's'}'
          '${skill.guestTools.isEmpty ? '' : ' · Guest: ${skill.guestTools.join(', ')}'}',
      trailing: skill.isBuiltIn
          ? Row(mainAxisSize: MainAxisSize.min, children: [reorder, toggle])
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
                reorder,
                toggle,
              ],
            ),
      onTap: skill.isBuiltIn ? null : () => _edit(context),
    );
  }
}
