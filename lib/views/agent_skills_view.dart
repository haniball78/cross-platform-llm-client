import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../controllers/chat_controller.dart';
import '../core/ui.dart';
import '../models/agent_skill.dart';
import '../models/bot.dart';
import '../services/hive_service.dart';
import '../services/phone_routine.dart';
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
          const _RoutinesSection(),
          AppGroup(dividerIndent: 68, children: [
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
              // Routines live in their own section above; the
              // skills list shows instruction packs only.
              final skills = [
                for (final s in hive.getAgentSkills())
                  if (!s.isRoutine) s,
              ];
              final byCategory = <AgentSkillCategory, List<AgentSkill>>{
                for (final c in AgentSkillCategory.values) c: [],
              };
              for (final skill in skills) {
                byCategory[skill.category]!.add(skill);
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Empty categories show no header at all — a section
                  // label over nothing reads as a broken list.
                  for (final category in AgentSkillCategory.values)
                    if (byCategory[category]!.isNotEmpty) ...[
                      SectionHeader(
                          '${category.labelAr} · ${category.label}',
                          padding: const EdgeInsets.fromLTRB(4, 8, 4, 8)),
                      AppGroup(dividerIndent: 68, children: [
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

  /// Moves this skill one step within its category group — the
  /// order the page actually displays. Swapping with the global
  /// neighbour (usually another category) wrote storage without
  /// changing anything on screen. The group's existing sortOrder
  /// values are redistributed in the new order, so the display
  /// changes exactly as tapped and the global value set is kept.
  Future<void> _move(int direction) async {
    if (!Get.isRegistered<HiveService>()) return;
    final hive = Get.find<HiveService>();
    final group = [
      for (final s in hive.getAgentSkills())
        if (s.category == skill.category) s,
    ];
    final index = group.indexWhere((s) => s.id == skill.id);
    final other = index + direction;
    if (index < 0 || other < 0 || other >= group.length) return;
    final reordered = [...group];
    reordered.insert(other, reordered.removeAt(index));
    final values = [for (final s in group) s.sortOrder]..sort();
    for (var i = 0; i < reordered.length; i++) {
      if (reordered[i].sortOrder != values[i]) {
        await hive
            .saveAgentSkill(reordered[i].copyWith(sortOrder: values[i]));
      }
    }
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

  Widget _actionButton(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required VoidCallback? onPressed,
  }) {
    return IconButton(
      key: key,
      icon: Icon(icon, size: 20),
      color: AppTokens.of(context).muted,
      constraints: const BoxConstraints.tightFor(width: 40, height: 40),
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      onPressed: onPressed,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    // Reorder enablement follows the displayed group, not the
    // global list: a skill alone in its category cannot move.
    final group = [
      for (final s in allSkills)
        if (s.category == skill.category) s,
    ];
    final index = group.indexWhere((s) => s.id == skill.id);
    final canMoveUp = index > 0;
    final canMoveDown = index >= 0 && index < group.length - 1;
    final subtitle = '${skill.description} · ${skill.triggers.length} '
        'trigger${skill.triggers.length == 1 ? '' : 's'}'
        '${skill.guestTools.isEmpty ? '' : ' · Guest: ${skill.guestTools.join(', ')}'}';
    // Two-line row: title + switch, subtitle at full width, actions
    // underneath. Five trailing controls in one row starved the
    // text column until custom rows collapsed to one character per
    // line on device.
    return InkWell(
      onTap: skill.isBuiltIn ? null : () => _edit(context),
      splashFactory: NoSplash.splashFactory,
      highlightColor: t.surfacePressed,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: [
              IconBadge(_categoryIcon(skill.category)),
              const SizedBox(width: 12),
              Expanded(child: Text(skill.name, style: t.body)),
              Switch(
                key: Key('skill_switch_${skill.id}'),
                value: skill.enabled,
                onChanged: (_) => _toggle(),
              ),
            ]),
            Padding(
              // 36 tile + 12 gap: subtitle aligns under the title.
              padding: const EdgeInsets.only(left: 48, top: 2),
              child: Text(subtitle, style: t.caption),
            ),
            Padding(
              // Action glyphs align under the subtitle start.
              padding: const EdgeInsets.only(left: 28),
              child: Row(children: [
                if (!skill.isBuiltIn) ...[
                  _actionButton(
                    context,
                    key: Key('edit_skill_${skill.id}'),
                    icon: Icons.edit_outlined,
                    onPressed: () => _edit(context),
                  ),
                  _actionButton(
                    context,
                    key: Key('delete_skill_${skill.id}'),
                    icon: Icons.delete_outline_rounded,
                    onPressed: () => _delete(context),
                  ),
                ],
                const Spacer(),
                _actionButton(
                  context,
                  key: Key('skill_move_up_${skill.id}'),
                  icon: Icons.arrow_upward_rounded,
                  onPressed: canMoveUp ? () => _move(-1) : null,
                ),
                _actionButton(
                  context,
                  key: Key('skill_move_down_${skill.id}'),
                  icon: Icons.arrow_downward_rounded,
                  onPressed: canMoveDown ? () => _move(1) : null,
                ),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}

/// Phase 5 — saved routines on the skills system: one-word name +
/// task, run by name from chat/voice or the play button here,
/// listed and deleted here. Running goes through Phone Bot chat,
/// so the same agent loop and brakes apply (prepareMessage
/// approval included). Arabic first, English alongside.
class _RoutinesSection extends StatelessWidget {
  const _RoutinesSection();

  @override
  Widget build(BuildContext context) {
    if (!Get.isRegistered<HiveService>()) {
      return const SizedBox.shrink();
    }
    return Obx(() {
      final hive = Get.find<HiveService>();
      hive.agentSkillsVersion.value;
      final routines = hive.getRoutines();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SectionHeader('الروتينات · Routines',
              padding: EdgeInsets.fromLTRB(4, 8, 4, 8)),
          AppGroup(dividerIndent: 68, children: [
            AppRow(
              key: const Key('create_routine_row'),
              icon: Icons.playlist_add_rounded,
              title: 'روتين جديد · New routine',
              subtitle: 'اسم من كلمة واحدة + مهمة — قل الاسم لتشغيله · '
                  'One-word name + task; say the name to run it',
              chevron: true,
              onTap: () => _showRoutineSheet(context),
            ),
            for (final routine in routines)
              AppRow(
                key: Key('routine_row_${routine.id}'),
                icon: Icons.bolt_rounded,
                title: routine.name,
                subtitle: routine.instructions.trim(),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                    key: Key('run_routine_${routine.id}'),
                    icon: const Icon(Icons.play_arrow_rounded, size: 22),
                    tooltip: 'تشغيل · Run',
                    onPressed: () => _runRoutine(routine),
                  ),
                  IconButton(
                    key: Key('delete_routine_${routine.id}'),
                    icon: const Icon(Icons.delete_outline_rounded,
                        size: 20),
                    tooltip: 'حذف · Delete',
                    onPressed: () => _deleteRoutine(context, routine),
                  ),
                ]),
                onTap: () => _showRoutineSheet(context, routine: routine),
              ),
          ]),
          const SizedBox(height: 12),
        ],
      );
    });
  }

  /// Runs [routine] exactly as saying its name in Phone Bot chat:
  /// switch bot, return to chat, send the name — expansion and
  /// every brake happen in the chat/agent path, not here.
  Future<void> _runRoutine(AgentSkill routine) async {
    if (!Get.isRegistered<ChatController>()) return;
    final chat = Get.find<ChatController>();
    await chat.setActiveBot(Bot.phoneBotId);
    Get.until((route) => route.isFirst);
    chat.textController.text = routine.name;
    chat.inputText.value = routine.name;
    await chat.sendMessage();
  }

  Future<void> _deleteRoutine(
      BuildContext context, AgentSkill routine) async {
    final confirmed = await confirmSheet(
      context,
      title: 'حذف الروتين «${routine.name}»؟ · Delete "${routine.name}"?',
      message: 'سيُحذف الروتين المحفوظ فقط، لا شيء على الهاتف. · '
          'Only the saved routine is deleted, nothing on the phone.',
      confirmLabel: 'حذف · Delete',
      destructive: true,
    );
    if (!confirmed) return;
    final removed =
        await Get.find<HiveService>().deleteRoutineByName(routine.name);
    if (removed) {
      showToast('حُذف · Deleted', '«${routine.name}»',
          tone: ToastTone.success);
    }
  }

  Future<void> _showRoutineSheet(BuildContext context,
      {AgentSkill? routine}) async {
    final nameController =
        TextEditingController(text: routine?.name ?? '');
    final taskController =
        TextEditingController(text: routine?.instructions ?? '');
    String? error;
    await showAppSheet<void>(
      context,
      title: routine == null
          ? 'روتين جديد · New routine'
          : 'تعديل «${routine.name}» · Edit routine',
      subtitle: 'اسم من كلمة واحدة، ثم المهمة أو الخطوات. '
          'قل الاسم في المحادثة أو بالصوت لتشغيله.',
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const Key('routine_name_field'),
              controller: nameController,
              decoration: const InputDecoration(
                labelText: 'الاسم (كلمة واحدة) · Name (one word)',
                hintText: 'صباح / morning',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('routine_task_field'),
              controller: taskController,
              minLines: 2,
              maxLines: 5,
              decoration: const InputDecoration(
                labelText: 'المهمة · Task / steps',
                hintText: 'افتح الساعة واقرأ المنبهات…',
              ),
            ),
            if (error != null) ...[
              const SizedBox(height: 8),
              Text(error!,
                  style: TextStyle(color: AppTokens.of(ctx).red)),
            ],
            const SizedBox(height: 16),
            PrimaryButton(
              label: 'حفظ · Save',
              onPressed: () async {
                final name = nameController.text.trim();
                final task = taskController.text.trim();
                if (!PhoneRoutines.isValidName(name) || task.isEmpty) {
                  setState(() => error =
                      'الاسم كلمة واحدة (حرفان على الأقل) والمهمة '
                      'غير فارغة. · One-word name, non-empty task.');
                  return;
                }
                final saved = await Get.find<HiveService>()
                    .saveRoutine(name: name, task: task);
                if (saved == null) {
                  setState(() => error = 'لم يُحفظ · Not saved');
                  return;
                }
                if (ctx.mounted) Navigator.pop(ctx);
                showToast('حُفظ · Saved', '«${saved.name}»',
                    tone: ToastTone.success);
              },
            ),
          ],
        ),
      ),
    );
    nameController.dispose();
    taskController.dispose();
  }
}
