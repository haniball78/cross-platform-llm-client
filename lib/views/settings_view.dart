import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import '../controllers/settings_controller.dart';
import '../controllers/chat_controller.dart';
import '../models/bot.dart';
import '../core/constants.dart';
import '../core/ui.dart';
import '../widgets/home_empty_state.dart' show providerLabel;
import '../services/inference_service.dart';
import '../services/hive_service.dart';
import '../services/agent_service.dart';
import '../services/agent_memory_service.dart';
import '../services/memory_facts.dart';
import '../services/background_job.dart';
import '../services/background_task_service.dart';
import '../services/local_image_service.dart';
import '../services/update_service.dart';
import '../services/device_info_service.dart';
import '../services/improvement_logic.dart';
import '../models/task_run.dart';
import '../services/device_info_native.dart' as platform_info;
import '../ffi/sd_ffi_bindings.dart';
import '../services/overlay_service.dart';
import '../services/voice_service.dart';
import 'package:llama_flutter_android/llama_flutter_android.dart';
import 'agent_skills_view.dart';
import 'spaces_view.dart';
import 'tools_view.dart';
import 'create_bot_sheet.dart';
import 'bot_skills_sheet.dart';
import '../core/haptics.dart';
import '../core/l10n.dart';

const _tabular = [FontFeature.tabularFigures()];

/// The Settings icon for a bot, by its stored icon key — the same
/// mapping as the chat picker.
IconData _botIcon(String icon) => switch (icon) {
      'chat' => Icons.forum_rounded,
      'phone' => Icons.phone_iphone_rounded,
      _ => Icons.smart_toy_rounded,
    };

/// A custom bot's icon is the first letter of its name — there is
/// no icon picker. Built-ins keep their mapped icons.
class _BotLetterAvatar extends StatelessWidget {
  const _BotLetterAvatar(this.name);

  final String name;

  @override
  Widget build(BuildContext context) {
    final letter =
        name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
    final color = Theme.of(context).hintColor;
    return CircleAvatar(
      radius: 14,
      backgroundColor: color.withValues(alpha: 0.18),
      child: Text(letter,
          style: TextStyle(
              fontSize: 14, fontWeight: FontWeight.w700, color: color)),
    );
  }
}

enum SettingsMode { settings, agent }

/// Settings search query (Settings section only). Top-level so the
/// stateless view keeps it across rebuilds; cleared by the field's
/// clear button.
final _settingsSearchQuery = ''.obs;
final _settingsSearchController = TextEditingController();

/// Settings (5 groups) and Agent sections share one implementation:
/// reorganization moved sections between tabs, nothing was deleted.
class SettingsView extends GetView<SettingsController> {
  final SettingsMode mode;
  const SettingsView({super.key, this.mode = SettingsMode.settings});

  /// Deletes a custom bot after a confirm sheet. Chats bound to it
  /// fall back to General Bot: stored sessions do on their own
  /// (HiveService.deleteBot documents the fallback), and the live
  /// chat is rebound here through setActiveBot when the deleted bot
  /// was the active one — deleteBot only resets the stored last-bot
  /// pointer, not the live activeBotId, so without the rebind the
  /// chip kept the deleted name and the picker showed no bot checked
  /// (device test #14, G.5). Deleting any other bot leaves the live
  /// chat alone. The list rebuilds through botsVersion.
  Future<void> _deleteBot(
      BuildContext context, String id, String name) async {
    final confirmed = await confirmSheet(
      context,
      title: 'Delete $name?',
      message: 'Chats using this bot will switch to General Bot.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!confirmed) return;
    final removed = await Get.find<HiveService>().deleteBot(id);
    if (!removed) return;
    if (Get.isRegistered<ChatController>()) {
      final chat = Get.find<ChatController>();
      if (chat.activeBotId.value == id) {
        await chat.setActiveBot(Bot.generalBotId);
      }
    }
    if (context.mounted) {
      showToast('Deleted', '$name removed.', tone: ToastTone.success);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return Scaffold(
      backgroundColor: t.bg,
      appBar: appScreenBar(context,
          title: mode == SettingsMode.agent
              ? 'nav_agent'.loc
              : 'nav_settings'.loc),
      body: Obx(() {
        final device = Get.find<DeviceInfoService>();
        final showUpdates =
            UpdateService.isSupported && Get.isRegistered<UpdateService>();
        final searching = mode == SettingsMode.settings &&
            _settingsSearchQuery.value.trim().isNotEmpty;
        return ListView(
          padding: kPagePadding,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          children: [
            if (mode == SettingsMode.settings) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TextField(
                  controller: _settingsSearchController,
                  onChanged: (v) => _settingsSearchQuery.value = v,
                  style: t.body,
                  decoration: appInputDecoration(
                    context,
                    hint: arEn('ابحث في الإعدادات…', 'Search settings…'),
                    prefix:
                        Icon(Icons.search_rounded, size: 20, color: t.muted),
                    suffix: searching
                        ? IconButton(
                            tooltip: arEn('امسح', 'Clear'),
                            icon: Icon(Icons.close_rounded,
                                size: 18, color: t.muted),
                            onPressed: () {
                              _settingsSearchController.clear();
                              _settingsSearchQuery.value = '';
                            },
                          )
                        : null,
                  ),
                ),
              ),
              if (searching) ..._buildSettingsSearchResults(context),
            ],
            if (!searching && mode == SettingsMode.settings) ...[
            SectionHeader('general'.loc,
                padding: EdgeInsets.fromLTRB(4, 8, 4, 8)),
            AppGroup(dividerIndent: 68, children: [
              _navRow(
                context,
                icon: Icons.palette_outlined,
                title: 'ui_appearance'.loc,
                value: _themeLabel(),
                builder: (ctx) => _buildAppearanceGroup(ctx),
              ),
              _navRow(
                context,
                icon: Icons.language_rounded,
                title: 'ui_language'.loc,
                value: L10n.supported[L10n.code.value] ?? L10n.code.value,
                builder: (ctx) => AppGroup(dividerIndent: 68, children: [
                  for (final e in L10n.supported.entries)
                    AppRow(
                      title: e.value,
                      trailing: L10n.code.value == e.key
                          ? Icon(Icons.check_rounded,
                              color: AppTokens.of(ctx).accent)
                          : null,
                      onTap: () => controller.setAppLocale(e.key),
                    ),
                ]),
              ),
              AppRow(
                icon: Icons.vibration_rounded,
                title: 'ui_haptics'.loc,
                trailing: Switch(
                  value: controller.hapticsEnabled.value,
                  onChanged: controller.setHapticsEnabled,
                ),
                onTap: () => controller
                    .setHapticsEnabled(!controller.hapticsEnabled.value),
              ),
            ]),
            SectionHeader('chat_section'.loc),
            AppGroup(dividerIndent: 68, children: [
              _navRow(
                context,
                icon: Icons.memory_rounded,
                title: 'ui_inference_mode'.loc,
                value: controller.inferenceMode.value == 'local'
                    ? 'local'.loc
                    : 'Cloud',
                builder: (ctx) => _buildInferenceGroup(ctx),
              ),
              _navRow(
                context,
                icon: Icons.chat_bubble_outline_rounded,
                title: 'ui_system_prompt'.loc,
                value: controller.globalSystemPrompt.value.trim().isEmpty
                    ? 'default_word'.loc
                    : 'custom'.loc,
                builder: (ctx) => _buildSystemPromptGroup(ctx),
                reactive: false,
              ),
              _navRow(
                context,
                icon: Icons.tune_rounded,
                title: 'ui_model_parameters'.loc,
                value: controller.temperature.value.toStringAsFixed(2),
                builder: (ctx) => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildModelParametersGroup(ctx),
                      SectionHeader('stop_sequences'.loc),
                      _buildStopSequencesGroup(ctx),
                    ]),
              ),
            ]),
            ],
            if (mode == SettingsMode.agent) ...[
              SectionHeader('phone_agent'.loc,
                  padding: EdgeInsets.fromLTRB(4, 8, 4, 8)),
              AppGroup(dividerIndent: 68, children: [
                AppRow(
                  icon: Icons.phone_iphone_rounded,
                  title: 'ui_phone_agent'.loc,
                  subtitle: 'ui_phone_agent_hint'.loc,
                ),
                if (Get.isRegistered<OverlayService>())
                  AppRow(
                    icon: Icons.accessibility_new_rounded,
                    title: 'ui_accessibility'.loc,
                    subtitle: Get.find<OverlayService>()
                            .accessibilityBound
                            .value
                        ? 'on'.loc
                        : Get.find<OverlayService>()
                                .accessibilityEnabled
                                .value
                            ? 'not_running'.loc
                            : 'off'.loc,
                    chevron: true,
                    onTap: () =>
                        Get.find<OverlayService>().openAccessibilitySettings(),
                  ),
              ]),
            ],
            if (mode == SettingsMode.agent) ...[
            SectionHeader('assistants'.loc),
            if (Get.isRegistered<HiveService>())
              AppGroup(dividerIndent: 68, children: [
                AppRow(
                  icon: Icons.workspaces_outline,
                  title: 'ui_enable_spaces'.loc,
                  subtitle: 'ui_rules_tools_and_memory_for_each_kind_of_chat'.loc,
                  trailing: Switch(
                    value: controller.spacesEnabled.value,
                    onChanged: controller.setSpacesEnabled,
                  ),
                ),
                if (controller.spacesEnabled.value)
                  AppRow(
                    icon: Icons.tune_rounded,
                    title: 'ui_manage_spaces'.loc,
                    subtitle: 'ui_edit_the_rules_tools_and_memory_of_each_space'.loc,
                    trailing: Text(
                        '${Get.find<HiveService>().getSpaces().length} spaces',
                        style: t.caption.copyWith(fontSize: 14)),
                    chevron: true,
                    onTap: () => Get.to(() => SpacesView()),
                  ),
              ]),
            SectionHeader('assistants'.loc),
            // Bots are on by default: the list is always shown.
            // Custom bots can be created here and deleted from
            // their row; built-ins have no delete action. Tapping a
            // row opens that bot's tool bundle assignment: the summary
            // line under each name names the tool bundles it loads.
            if (Get.isRegistered<HiveService>())
              Obx(() {
                final hive = Get.find<HiveService>();
                // Read so the list rebuilds on every bot save/delete.
                hive.botsVersion.value;
                // And on every tool bundle save/delete: a renamed tool bundle
                // changes the summary line under a bot's name.
                hive.toolBundlesVersion.value;
                final toolBundles = hive.getToolBundles();
                return AppGroup(dividerIndent: 68, children: [
                  for (final bot in hive.getBots())
                    AppRow(
                      icon: bot.isBuiltIn ? _botIcon(bot.icon) : null,
                      leading: bot.isBuiltIn
                          ? null
                          : _BotLetterAvatar(bot.name),
                      title: bot.name,
                      subtitle:
                          '${bot.description}\nTools: ${bot.toolBundleLabels(toolBundles).join(', ')}',
                      trailing: bot.isBuiltIn
                          ? null
                          : IconButton(
                              key: Key('delete_bot_${bot.id}'),
                              icon: const Icon(
                                  Icons.delete_outline_rounded),
                              onPressed: () =>
                                  _deleteBot(context, bot.id, bot.name),
                            ),
                      onTap: () => showBotToolsSheet(context, bot),
                    ),
                  AppRow(
                    icon: Icons.add_rounded,
                    title: 'ui_create_bot_2'.loc,
                    subtitle: 'ui_name_instructions_and_tools_for_a_new_bot'.loc,
                    chevron: true,
                    onTap: () => showCreateBotSheet(context),
                  ),
                ]);
              }),
            SectionHeader('${'skills'.loc} / ${'tools'.loc}'),
            // The count rebuilds on every tool bundle save/delete, like the
            // Bots list above it. The page itself manages the tool bundles;
            // Settings only navigates to it.
            if (Get.isRegistered<HiveService>())
              Obx(() {
                final hive = Get.find<HiveService>();
                hive.toolBundlesVersion.value;
                hive.agentSkillsVersion.value;
                return AppGroup(dividerIndent: 68, children: [
                  AppRow(
                    icon: Icons.extension_rounded,
                    title: 'ui_tools_2'.loc,
                    subtitle: 'ui_organised_tool_bundles_for_the_agent'.loc,
                    trailing: Text('${hive.getToolBundles().length} tools',
                        style: t.caption.copyWith(fontSize: 14)),
                    chevron: true,
                    onTap: () => Get.to(() => ToolsPage()),
                  ),
                  AppRow(
                    icon: Icons.auto_awesome_rounded,
                    title: 'ui_skills_2'.loc,
                    subtitle: 'ui_instruction_packs_the_agent_loads_per_task'.loc,
                    trailing: Text('${hive.getAgentSkills().length} skills',
                        style: t.caption.copyWith(fontSize: 14)),
                    chevron: true,
                    onTap: () => Get.to(() => AgentSkillsPage()),
                  ),
                  AppRow(
                    icon: Icons.bolt_rounded,
                    title: 'ui_routines'.loc,
                    subtitle: 'ui_saved_one_word_tasks_the_agent_runs_by_name'.loc,
                    chevron: true,
                    onTap: () => Get.to(() => const AgentSkillsPage()),
                  ),
                ]);
              }),
            SectionHeader('agent_memory'.loc),
            if (Get.isRegistered<AgentMemoryService>())
              AppGroup(dividerIndent: 68, children: [
                _buildMemoryToggleRow(context),
                _navRow(
                  context,
                  icon: Icons.lightbulb_outline_rounded,
                  title: 'ui_saved_facts'.loc,
                  value:
                      '${Get.find<AgentMemoryService>().facts.length} facts',
                  builder: (ctx) => _buildMemoryFactsPage(ctx),
                ),
              ]),
            SectionHeader('smart_planning'.loc),
            if (Get.isRegistered<AgentService>())
              AppGroup(dividerIndent: 68, children: [
                AppRow(
                  icon: Icons.checklist_rounded,
                  title: 'ui_smart_planning'.loc,
                  subtitle: Get.find<AgentService>()
                          .smartPlanningEnabled
                          .value
                      ? 'Smart planning — the agent plans multi-step requests first and shows each step'
                      : 'Off — the agent acts without a plan first',
                  trailing: Switch(
                    value: Get.find<AgentService>()
                        .smartPlanningEnabled
                        .value,
                    onChanged: (v) => Get.find<AgentService>()
                        .setSmartPlanningEnabled(v),
                  ),
                  onTap: () {
                    final agent = Get.find<AgentService>();
                    agent.setSmartPlanningEnabled(
                        !agent.smartPlanningEnabled.value);
                  },
                ),
              ]),
            ],
            if (mode == SettingsMode.agent) ...[
              SectionHeader(arEn('سجل مهام الوكيل', 'Agent task history')),
              _buildAgentHistory(context),
            ],
            if (!searching && mode == SettingsMode.settings) ...[
            SectionHeader('privacy_permissions'.loc),
            if (Get.isRegistered<AgentService>())
              AppGroup(dividerIndent: 68, children: [
                AppRow(
                  icon: Icons.privacy_tip_outlined,
                  title: 'ui_privacy'.loc,
                  subtitle: Get.find<AgentService>().privacyStrict.value
                      ? 'Strict — API keys and tokens are masked before anything is sent to the cloud'
                      : 'Normal — cloud requests are sent unchanged',
                  trailing: Switch(
                    value: Get.find<AgentService>().privacyStrict.value,
                    onChanged: (v) =>
                        Get.find<AgentService>().setPrivacyStrict(v),
                  ),
                  onTap: () {
                    final agent = Get.find<AgentService>();
                    agent.setPrivacyStrict(!agent.privacyStrict.value);
                  },
                ),
              ]),
            ],
            if (mode == SettingsMode.agent) ...[
            SectionHeader('background_tasks'.loc),
            if (Get.isRegistered<BackgroundTaskService>())
              AppGroup(dividerIndent: 68, children: [
                _buildBackgroundToggleRow(context),
                _navRow(
                  context,
                  icon: Icons.work_history_rounded,
                  title: 'ui_jobs'.loc,
                  value: _backgroundJobsSummary(),
                  builder: (ctx) => _buildBackgroundJobsPage(ctx),
                ),
              ]),
            ],
            if (!searching && mode == SettingsMode.settings) ...[
            SectionHeader('performance'.loc),
            AppGroup(dividerIndent: 68, children: [
              _navRow(
                context,
                icon: Icons.speed_rounded,
                title: 'ui_gguf_litert'.loc,
                value: switch (controller.liteRtPerformanceMode.value) {
                  'gpu_fast' => 'GPU fast',
                  'cpu_safe' => 'CPU safe',
                  _ => 'Auto fast',
                },
                builder: (ctx) => _buildLiteRtGroup(ctx),
              ),
            ]),
            SectionHeader('permissions_background'.loc),
            AppGroup(dividerIndent: 68, children: [
              _buildPermissionsGroup(context),
            ]),
            SectionHeader('about'.loc),
            AppGroup(dividerIndent: 68, children: [
              if (showUpdates) _buildUpdatesRow(context),
              _navRow(
                context,
                icon: Icons.smartphone_rounded,
                title: 'ui_device'.loc,
                value: '${device.totalRamGB.value.toStringAsFixed(1)} GB RAM',
                builder: (ctx) => AppGroup(children: [_buildDeviceCard(ctx)]),
                reactive: false,
              ),
              _navRow(
                context,
                icon: Icons.description_outlined,
                title: 'ui_licenses'.loc,
                value: 'open_source'.loc,
                builder: (ctx) => _buildLicensesGroup(ctx),
                reactive: false,
              ),
              AppRow(
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.asset('assets/icons/appicon.png',
                      width: 32, height: 32),
                ),
                title: 'MindLoca',
                subtitle: controller.appVersion.value.isEmpty
                    ? 'by orailnoor & techjarves'
                    : 'Version ${controller.appVersion.value} · by orailnoor & techjarves',
              ),
            ]),
            ],
          ],
        );
      }),
    );
  }

  /// Searchable settings entries: title + Arabic/English keywords +
  /// the page each opens (the same builders as the section rows —
  /// search adds a route, never a second copy of a control).
  List<Widget> _buildSettingsSearchResults(BuildContext context) {
    final entries = <(SettingsSearchEntry, IconData, WidgetBuilder)>[
      (
        SettingsSearchEntry(
            id: 'appearance',
            title: 'ui_appearance'.loc,
            keywords: 'theme dark light مظهر سمة داكن فاتح خط'),
        Icons.palette_outlined,
        (ctx) => _buildAppearanceGroup(ctx),
      ),
      (
        SettingsSearchEntry(
            id: 'language',
            title: 'ui_language'.loc,
            keywords: 'language arabic english لغة عربي انجليزي'),
        Icons.language_rounded,
        (ctx) => AppGroup(dividerIndent: 68, children: [
          for (final e in L10n.supported.entries)
            AppRow(
              title: e.value,
              trailing: L10n.code.value == e.key
                  ? Icon(Icons.check_rounded,
                      color: AppTokens.of(ctx).accent)
                  : null,
              onTap: () => controller.setAppLocale(e.key),
            ),
        ]),
      ),
      (
        SettingsSearchEntry(
            id: 'inference',
            title: 'ui_inference_mode'.loc,
            keywords: 'local cloud inference محلي سحابة استدلال'),
        Icons.memory_rounded,
        (ctx) => _buildInferenceGroup(ctx),
      ),
      (
        SettingsSearchEntry(
            id: 'system_prompt',
            title: 'ui_system_prompt'.loc,
            keywords: 'system prompt موجه نظام تعليمات'),
        Icons.chat_bubble_outline_rounded,
        (ctx) => _buildSystemPromptGroup(ctx),
      ),
      (
        SettingsSearchEntry(
            id: 'parameters',
            title: 'ui_model_parameters'.loc,
            keywords:
                'temperature tokens context حرارة توكن سياق معلمات'),
        Icons.tune_rounded,
        (ctx) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildModelParametersGroup(ctx),
              SectionHeader('stop_sequences'.loc),
              _buildStopSequencesGroup(ctx),
            ]),
      ),
      (
        SettingsSearchEntry(
            id: 'performance',
            title: 'ui_gguf_litert'.loc,
            keywords: 'gpu cpu performance gguf litert أداء معالج'),
        Icons.speed_rounded,
        (ctx) => _buildLiteRtGroup(ctx),
      ),
      (
        SettingsSearchEntry(
            id: 'permissions',
            title: 'permissions_background'.loc,
            keywords: 'permissions background أذونات خلفية بطارية'),
        Icons.admin_panel_settings_outlined,
        (ctx) => _buildPermissionsGroup(ctx),
      ),
      (
        SettingsSearchEntry(
            id: 'device',
            title: 'ui_device'.loc,
            keywords: 'device ram memory جهاز ذاكرة رام'),
        Icons.smartphone_rounded,
        (ctx) => AppGroup(children: [_buildDeviceCard(ctx)]),
      ),
      (
        SettingsSearchEntry(
            id: 'licenses',
            title: 'ui_licenses'.loc,
            keywords: 'licenses open source تراخيص مفتوح'),
        Icons.description_outlined,
        (ctx) => _buildLicensesGroup(ctx),
      ),
    ];
    final matches = searchSettings(
        entries.map((e) => e.$1).toList(), _settingsSearchQuery.value);
    if (matches.isEmpty) {
      return [
        EmptyState(
          icon: Icons.search_off_rounded,
          title: arEn('لا نتائج', 'No matches'),
          message: arEn('جرّب كلمة ثانية', 'Try another word'),
        ),
      ];
    }
    final byId = {for (final e in entries) e.$1.id: e};
    return [
      AppGroup(dividerIndent: 68, children: [
        for (final match in matches)
          AppRow(
            icon: byId[match.id]!.$2,
            title: match.title,
            chevron: true,
            onTap: () => Get.to(() => _SettingsPage(
                title: match.title, builder: byId[match.id]!.$3)),
          ),
      ]),
    ];
  }

  /// Agent task history: recent tracked runs with their result,
  /// newest first. Tap a run for its step-by-step results.
  Widget _buildAgentHistory(BuildContext context) {
    if (!Get.isRegistered<HiveService>()) {
      return const SizedBox.shrink();
    }
    // Rebuild when a run starts/finishes.
    if (Get.isRegistered<AgentService>()) {
      Get.find<AgentService>().activeTaskRun.value;
    }
    final runs = Get.find<HiveService>()
        .getRecentTaskRuns(limit: 20)
        .map(TaskRun.fromMap)
        .toList();
    if (runs.isEmpty) {
      return EmptyState(
        icon: Icons.history_rounded,
        title: arEn('لا مهام بعد', 'No tasks yet'),
        message: arEn('مهام الوكيل ونتائجها تظهر هنا',
            'Agent tasks and their results will show here'),
      );
    }
    final t = AppTokens.of(context);
    return AppGroup(dividerIndent: 68, children: [
      for (final run in runs)
        AppRow(
          icon: switch (run.status) {
            TaskRunStatus.done => Icons.check_circle_outline_rounded,
            TaskRunStatus.failed => Icons.error_outline_rounded,
            TaskRunStatus.stopped => Icons.stop_circle_outlined,
            TaskRunStatus.running => Icons.play_circle_outline_rounded,
          },
          title: run.goal.isEmpty ? '—' : run.goal,
          subtitle:
              '${run.status.name} · ${run.steps.length} ${arEn('خطوة', 'steps')} · '
              '${run.createdAt.toIso8601String().replaceFirst('T', ' ').substring(0, 16)}',
          trailing: StatusDot(switch (run.status) {
            TaskRunStatus.done => t.green,
            TaskRunStatus.failed => t.red,
            TaskRunStatus.stopped => t.orange,
            TaskRunStatus.running => t.accent,
          }),
          chevron: true,
          onTap: () => _showTaskRunDetail(context, run),
        ),
    ]);
  }

  void _showTaskRunDetail(BuildContext context, TaskRun run) {
    showAppSheet<void>(
      context,
      title: run.goal.isEmpty ? arEn('مهمة', 'Task') : run.goal,
      subtitle:
          '${run.status.name} · ${run.createdAt.toIso8601String().replaceFirst('T', ' ').substring(0, 16)}',
      builder: (ctx) {
        if (run.steps.isEmpty) {
          return EmptyState(
            icon: Icons.list_alt_rounded,
            title: arEn('لا خطوات مسجلة', 'No steps recorded'),
          );
        }
        return AppGroup(dividerIndent: 68, children: [
          for (final step in run.steps)
            AppRow(
              icon: switch (step.status) {
                StepTraceStatus.done => Icons.check_rounded,
                StepTraceStatus.failed => Icons.close_rounded,
                StepTraceStatus.doing => Icons.play_arrow_rounded,
                StepTraceStatus.pending => Icons.schedule_rounded,
              },
              title: step.intent.isEmpty
                  ? '${arEn('خطوة', 'Step')} ${step.stepIndex + 1}'
                  : step.intent,
              subtitle: [
                if (step.tool.isNotEmpty) step.tool,
                if (step.resultSummary.isNotEmpty) step.resultSummary,
                if (step.durationMs > 0)
                  '${(step.durationMs / 1000).toStringAsFixed(1)}s',
              ].join(' · '),
            ),
        ]);
      },
    );
  }

  /// Row on the main page: icon, title, current value and a chevron that
  /// opens the section on its own page.
  Widget _navRow(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String value,
    required WidgetBuilder builder,
    bool reactive = true,
  }) {
    final t = AppTokens.of(context);
    return AppRow(
      icon: icon,
      title: title,
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 140),
        child: Text(value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.caption.copyWith(fontSize: 14)),
      ),
      chevron: true,
      onTap: () => Get.to(() =>
          _SettingsPage(title: title, builder: builder, reactive: reactive)),
    );
  }

  String _themeLabel() => switch (controller.themeMode.value) {
        ThemeMode.light => 'Light',
        ThemeMode.dark => 'Dark',
        ThemeMode.system => 'System',
      };

  /// Third-party licenses (THIRD-PARTY-NOTICES.md, bundled as an asset).
  /// The page itself scrolls (see _SettingsPage), so this is plain text.
  Widget _buildLicensesGroup(BuildContext context) {
    final t = AppTokens.of(context);
    return FutureBuilder<String>(
      future: rootBundle.loadString('THIRD-PARTY-NOTICES.md'),
      builder: (ctx, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        if (snap.hasError) {
          return Padding(
            padding: EdgeInsets.all(16),
            child: Text('ui_licenses_could_not_be_loaded'.loc, style: t.body),
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
          child: SelectableText(snap.data ?? '', style: t.body),
        );
      },
    );
  }

  Widget _buildAppearanceGroup(BuildContext context) {
    final t = AppTokens.of(context);
    return AppGroup(children: [
      Padding(
        padding: EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('ui_theme'.loc, style: t.body),
          const SizedBox(height: 10),
          AppSegmented<ThemeMode>(
            items: const [
              (ThemeMode.light, 'Light'),
              (ThemeMode.dark, 'Dark'),
              (ThemeMode.system, 'System'),
            ],
            selected: controller.themeMode.value,
            onChanged: (mode) {
              if (mode != controller.themeMode.value) {
                controller.setThemeMode(mode);
              }
            },
          ),
        ]),
      ),
      _buildFontSizeRow(context),
    ]);
  }

  Widget _buildInferenceGroup(BuildContext context) {
    return AppGroup(dividerIndent: 68, children: [
      AppRow(
        icon: Icons.phone_iphone_rounded,
        title: 'ui_local_on_device'.loc,
        subtitle: _localSubtitle(),
        selected: controller.inferenceMode.value == 'local',
        onTap: () => controller.setInferenceMode('local'),
      ),
      AppRow(
        icon: Icons.cloud_outlined,
        title: 'ui_cloud_api'.loc,
        subtitle: providerLabel(controller),
        selected: controller.inferenceMode.value == 'cloud',
        onTap: () => controller.setInferenceMode('cloud'),
      ),
    ]);
  }

  Widget _buildSystemPromptGroup(BuildContext context) {
    final t = AppTokens.of(context);
    return Column(children: [
      TextField(
        controller: controller.globalSystemPromptController,
        minLines: 5,
        maxLines: 12,
        style: t.body,
        decoration:
            appInputDecoration(context, hint: AppConstants.systemPrompt),
        onSubmitted: (v) => controller.setGlobalSystemPrompt(v),
      ),
      _fieldFooter(
        context,
        note: 'Applies to local and cloud models.',
        onSave: () async {
          await controller.setGlobalSystemPrompt(
              controller.globalSystemPromptController.text);
          if (context.mounted) {
            _confirmSaved(context, 'System prompt saved');
          }
        },
      ),
    ]);
  }

  Widget _buildStopSequencesGroup(BuildContext context) {
    final t = AppTokens.of(context);
    return Column(children: [
      TextField(
        controller: controller.stopSequencesController,
        minLines: 2,
        maxLines: 5,
        style: t.mono.copyWith(fontSize: 13.5),
        decoration: appInputDecoration(context, hint: '###\n\\nUser:'),
      ),
      _fieldFooter(
        context,
        note: 'Local models stop when they write one of these. '
            'One per line; use \\n for a newline.',
        onSave: () async {
          await controller
              .setStopSequences(controller.stopSequencesController.text);
          if (context.mounted) {
            _confirmSaved(context, 'Stop sequences saved');
          }
        },
      ),
    ]);
  }

  Widget _buildUpdatesRow(BuildContext context) {
    final updates = Get.find<UpdateService>();
    final t = AppTokens.of(context);
    final update = updates.availableUpdate.value;
    final downloading = updates.state.value == UpdateState.downloading;
    return AppRow(
      icon: Icons.system_update_rounded,
      title: 'ui_app_updates'.loc,
      trailing: update != null
          ? AppTag(
              downloading
                  ? '${(updates.progress.value * 100).round()}%'
                  : '${update.version} available',
              color: t.accent)
          : Text('ui_up_to_date'.loc, style: t.caption.copyWith(fontSize: 14)),
      chevron: true,
      onTap: () => Get.to(() => _SettingsPage(
          title: 'ui_app_updates'.loc, builder: (ctx) => _buildUpdatesGroup(ctx))),
    );
  }

  Widget _buildUpdatesGroup(BuildContext context) {
    final updates = Get.find<UpdateService>();
    final update = updates.availableUpdate.value;
    final checking = updates.state.value == UpdateState.checking;
    final checked = updates.lastCheck.value;
    final current = updates.currentVersion.value;
    final String status;
    if (update != null) {
      status = 'You have $current · see what\'s new';
    } else if (checked != null) {
      status = 'Up to date · checked ${_ago(checked)}';
    } else {
      status = 'Not checked yet';
    }
    return AppGroup(dividerIndent: 68, children: [
      AppRow(
        icon: update != null ? Icons.download_rounded : Icons.refresh_rounded,
        title: update != null
            ? 'Update to ${update.version}'
            : 'Check for updates',
        subtitle: status,
        trailing: checking
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2))
            : null,
        chevron: !checking,
        onTap: checking
            ? null
            : () async {
                if (update != null) {
                  updates.showUpdateSheet(context);
                  return;
                }
                final found = await updates.checkForUpdate(manual: true);
                if (found != null && context.mounted) {
                  updates.showUpdateSheet(context);
                }
              },
      ),
      AppRow(
        icon: Icons.schedule_rounded,
        title: 'ui_check_automatically'.loc,
        subtitle: 'ui_look_for_a_new_release_once_a_day'.loc,
        trailing: Switch(
          value: updates.autoCheck.value,
          onChanged: updates.setAutoCheck,
        ),
        onTap: () => updates.setAutoCheck(!updates.autoCheck.value),
      ),
    ]);
  }

  static String _ago(DateTime time) {
    final d = DateTime.now().difference(time);
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes}m ago';
    if (d.inDays < 1) return '${d.inHours}h ago';
    return '${d.inDays}d ago';
  }

  // ── Building blocks ─────────────────────────────────────────────────────

  /// Note on the left, explicit Save on the right, under a text field.
  Widget _fieldFooter(BuildContext context,
      {required String note, required VoidCallback onSave}) {
    final t = AppTokens.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(4, 8, 0, 0),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(note, style: t.small),
          ),
        ),
        SizedBox(width: 12),
        PillButton(label: 'ui_save'.loc, primary: true, onPressed: onSave),
      ]),
    );
  }

  void _confirmSaved(BuildContext context, String message) {
    FocusScope.of(context).unfocus();
    showToast('Saved', message, tone: ToastTone.success);
  }

  /// Consistent slider row: label left, value right, slider below, then an
  /// optional caption and trailing widget (e.g. a warning notice).
  Widget _sliderRow(
    BuildContext context, {
    required String label,
    required String valueLabel,
    required double value,
    required double min,
    required double max,
    int? divisions,
    required ValueChanged<double> onChanged,
    Color? color,
    String? caption,
    List<Widget> below = const [],
  }) {
    final t = AppTokens.of(context);
    final c = color ?? t.accent;
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            Expanded(child: Text(label, style: t.body)),
            const SizedBox(width: 12),
            Text(valueLabel,
                style: t.body.copyWith(
                    color: color ?? t.muted,
                    fontWeight: color != null ? FontWeight.w600 : null,
                    fontFeatures: _tabular)),
          ]),
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            activeTrackColor: c,
            inactiveTrackColor: t.fill,
            thumbColor: Colors.white,
            overlayColor: c.withValues(alpha: 0.12),
            trackShape: const RoundedRectSliderTrackShape(),
            thumbShape: const RoundSliderThumbShape(
                enabledThumbRadius: 10, elevation: 2),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
            tickMarkShape: SliderTickMarkShape.noTickMark,
            showValueIndicator: ShowValueIndicator.never,
          ),
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ),
        if (caption != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(caption, style: t.small),
          ),
        for (final w in below)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: w,
          ),
      ]),
    );
  }

  // ── Sections ────────────────────────────────────────────────────────────

  String _localSubtitle() {
    final inf = Get.find<InferenceService>();
    final localImage = Get.find<LocalImageService>();
    if (inf.isModelLoaded.value) {
      return 'Active: ${inf.loadedModelName.value}';
    } else if (localImage.isModelLoaded.value) {
      return 'Active: ${localImage.loadedModelName.value}';
    }
    return 'No model loaded';
  }

  Widget _buildFontSizeRow(BuildContext context) {
    final t = AppTokens.of(context);
    const min = 0.8;
    const max = 1.4;
    final v = controller.fontScale.value;

    String scaleLabel(double v) {
      if (v <= 0.85) return 'XS';
      if (v <= 0.95) return 'Small';
      if (v <= 1.05) return 'Recommended';
      if (v <= 1.15) return 'Large';
      if (v <= 1.25) return 'XL';
      return 'XXL';
    }

    final isDefault = v >= 0.9 && v <= 0.95;
    Widget marker(String s, {bool on = false}) => Text(s,
        style: t.small.copyWith(
            fontSize: 11,
            color: on ? t.text : t.faint,
            fontWeight: on ? FontWeight.w600 : FontWeight.w400));

    return _sliderRow(
      context,
      label: 'ui_text_size'.loc,
      valueLabel: scaleLabel(v),
      value: v,
      min: min,
      max: max,
      divisions: 12,
      onChanged: (v) => controller.setFontScale(v),
      below: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          marker('XS'),
          marker('Small (default)', on: isDefault),
          marker('Large'),
        ]),
      ],
    );
  }

  Widget _buildDeviceCard(BuildContext context) {
    return Obx(() {
      final t = AppTokens.of(context);
      final device = Get.find<DeviceInfoService>();
      final ram = device.totalRamGB.value.toStringAsFixed(1);
      final (String tierName, String tierHint) =
          switch (device.deviceTier.value) {
        'low' => ('Low RAM', 'Use small models only'),
        'mid' => ('Mid-range', 'Good for 1–3B models'),
        'high' => ('High-end', 'Can run 3–7B models'),
        'ultra' => ('Ultra', 'Full performance mode'),
        _ => ('', ''),
      };
      final isLow = device.deviceTier.value == 'low';

      final soc = device.socFamily.value;
      final quantWarning = soc.quantWarning;

      Widget kv(String k, String v, {Color? color}) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(children: [
              Text(k, style: t.caption.copyWith(fontSize: 14)),
              const SizedBox(width: 12),
              Expanded(
                child: Text(v,
                    textAlign: TextAlign.right,
                    overflow: TextOverflow.ellipsis,
                    style: t.body.copyWith(
                        fontSize: 14,
                        color: color ?? t.text,
                        fontFeatures: _tabular)),
              ),
            ]),
          );

      return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const IconBadge(Icons.smartphone_rounded),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('$ram GB RAM',
                        style: t.bodyStrong.copyWith(fontFeatures: _tabular)),
                    if (tierHint.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(tierHint, style: t.caption),
                    ],
                  ]),
            ),
            if (tierName.isNotEmpty) ...[
              const SizedBox(width: 10),
              AppTag(tierName, color: isLow ? t.orange : null),
            ],
          ]),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Container(height: 0.5, color: t.hairline),
          ),
          kv('Available memory',
              '${device.availableRamGB.value.toStringAsFixed(1)} GB'),
          kv('Recommended context', '${device.recommendedContextSize}'),
          kv('Recommended max tokens', '${device.recommendedMaxTokens}'),
          if (soc != platform_info.SocFamily.unknown) ...[
            kv('Chipset', soc.displayName),
            kv('Recommended quant', soc.recommendedQuant,
                color: quantWarning != null ? t.orange : null),
          ],
          if (quantWarning != null) ...[
            const SizedBox(height: 10),
            AppNotice(quantWarning,
                icon: Icons.warning_amber_rounded, color: t.orange),
          ],
        ]),
      );
    });
  }

  Widget _buildLiteRtGroup(BuildContext context) {
    final modes = [
      (
        value: 'auto_fast',
        title: 'ui_auto_fast'.loc,
        subtitle:
            'ui_uses_the_gpu_when_supported_cpu_if_the_gpu_can_t'.loc,
        icon: Icons.auto_awesome_outlined
      ),
      (
        value: 'gpu_fast',
        title: 'ui_gpu_fast'.loc,
        subtitle: 'ui_always_tries_the_gpu_fastest_may_crash_on_some_d'.loc,
        icon: Icons.bolt_rounded
      ),
      (
        value: 'cpu_safe',
        title: 'ui_cpu_safe'.loc,
        subtitle: 'ui_cpu_only_most_stable_slower'.loc,
        icon: Icons.shield_outlined
      ),
    ];
    final t = AppTokens.of(context);
    return AppGroup(dividerIndent: 68, children: [
      for (final m in modes)
        AppRow(
          icon: m.icon,
          title: m.title,
          subtitle: m.subtitle,
          selected: controller.liteRtPerformanceMode.value == m.value,
          onTap: () => controller.setLiteRtPerformanceMode(m.value),
        ),
      Padding(
        padding: EdgeInsets.fromLTRB(16, 10, 16, 12),
        child: Text(
            'ui_applies_to_both_gguf_and_litert_models_takes_eff'.loc +
            'time a model is loaded.',
            style: t.small),
      ),
    ]);
  }

  Widget _buildModelParametersGroup(BuildContext context) {
    return AppGroup(children: [
      _modelParameterSlider(
        context,
        label: 'ui_temperature'.loc,
        value: controller.temperature.value,
        min: 0.0,
        max: 2.0,
        divisions: 20,
        safeMax: 1.0,
        onChanged: (v) => controller.setTemperature(v),
        warning: 'High temperature = unpredictable output!',
      ),
      _modelParameterSlider(
        context,
        label: 'ui_max_tokens'.loc,
        value: controller.maxTokens.value.toDouble(),
        min: 64,
        max: 4096,
        divisions: 63,
        safeMax: Get.find<DeviceInfoService>().maxSafeTokens.toDouble(),
        onChanged: (v) => controller.setMaxTokens(v.toInt()),
        displayValue: controller.maxTokens.value.toString(),
        warning: 'Your phone may crash with this value!',
      ),
      (() {
        final inference = Get.find<InferenceService>();
        final savedRuntime = Get.find<HiveService>()
                .getSetting<String>(AppConstants.keyLocalModelRuntime) ??
            '';
        final isLiteRtActive = (inference.isModelLoaded.value &&
                inference.loadedModelRuntime.value == 'litert') ||
            (!inference.isModelLoaded.value &&
                savedRuntime.toLowerCase() == 'litert');
        final maxContext = isLiteRtActive ? 4096.0 : 8192.0;
        final divisions = isLiteRtActive ? 7 : 15;
        final currentValue =
            controller.contextSize.value.toDouble().clamp(512.0, maxContext);

        if (currentValue != controller.contextSize.value.toDouble()) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            controller.setContextSize(currentValue.toInt());
          });
        }

        return _modelParameterSlider(
          context,
          label: 'ui_context_size'.loc,
          value: currentValue,
          min: 512,
          max: maxContext,
          divisions: divisions,
          safeMax: Get.find<DeviceInfoService>().maxSafeContextSize.toDouble(),
          onChanged: (v) => controller.setContextSize(v.toInt()),
          displayValue: currentValue.toInt().toString(),
          warning: isLiteRtActive
              ? 'Context capped at 4096 to prevent driver memory crash for LiteRT models.'
              : 'Context this large will eat all your RAM!',
        );
      })(),
    ]);
  }

  Widget _modelParameterSlider(
    BuildContext context, {
    required String label,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required double safeMax,
    required ValueChanged<double> onChanged,
    required String warning,
    String? displayValue,
  }) {
    final t = AppTokens.of(context);
    final isOver = value > safeMax;
    final danger = safeMax < max
        ? ((value - safeMax) / (max - safeMax)).clamp(0.0, 1.0)
        : 0.0;
    final warnColor = isOver ? Color.lerp(t.orange, t.red, danger)! : null;

    return _sliderRow(
      context,
      label: label,
      valueLabel: displayValue ?? value.toStringAsFixed(2),
      value: value,
      min: min,
      max: max,
      divisions: divisions,
      color: warnColor,
      caption: safeMax < max
          ? 'Recommended max: ${safeMax.toInt() > 0 ? safeMax.toInt().toString() : safeMax.toStringAsFixed(1)}'
          : null,
      onChanged: (v) {
        if (v > safeMax && value <= safeMax) {
          Haptics.heavyImpact();
          showToast('Above recommended', warning, tone: ToastTone.warning);
        } else if (v > safeMax) {
          Haptics.mediumImpact();
        }
        onChanged(v);
      },
      below: [
        if (isOver)
          AppNotice(warning,
              icon: Icons.warning_amber_rounded, color: warnColor),
      ],
    );
  }

  /// One image-improvement toggle: title, one-line plain
  /// explanation (including the cost for heavy ones), switch.
  Widget _improvementToggleRow(
    BuildContext context, {
    required String title,
    required String explanation,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final t = AppTokens.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Row(children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: t.body),
              const SizedBox(height: 2),
              Text(explanation, style: t.small),
            ],
          ),
        ),
        Switch(value: value, onChanged: onChanged),
      ]),
    );
  }

  Widget _buildImageGenerationGroup(BuildContext context) {
    final t = AppTokens.of(context);
    final stepsValue = controller.imageSteps.value.toDouble();
    const safeMax = 30.0;
    final isOver = stepsValue > safeMax;
    final selectedBackend = controller.imageGenBackend.value;
    final width = controller.imageGenWidth.value;
    final height = controller.imageGenHeight.value;
    final dimensionKey = '${width}x$height';
    final guard = controller.imageGenGpuGuardMb.value;

    return AppGroup(children: [
      Padding(
        padding: EdgeInsets.fromLTRB(16, 18, 16, 2),
        child: Row(children: [
          Icon(Icons.memory_rounded, size: 18, color: t.accent),
          SizedBox(width: 8),
          Text('ui_model_processor'.loc,
              style: t.body.copyWith(fontWeight: FontWeight.w700)),
        ]),
      ),
      // Backend
      Padding(
        padding: EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('ui_backend'.loc, style: t.body),
          const SizedBox(height: 2),
          Text(controller.imageGpuLabel(), style: t.caption),
          const SizedBox(height: 12),
          AppSegmented<bool>(
            items: const [(false, 'CPU'), (true, 'GPU')],
            selected: selectedBackend != Backend.cpu,
            onChanged: (useGpu) {
              if (useGpu == (selectedBackend != Backend.cpu)) return;
              // Never silently swallow the tap: when GPU is
              // unavailable the controller explains why below.
              controller.setImageBackendMode(useGpu);
            },
          ),
          if (controller.imageBackendNote.value.isNotEmpty) ...[
            SizedBox(height: 10),
            Text(controller.imageBackendNote.value,
                style: t.small.copyWith(color: t.orange)),
          ],
          if (selectedBackend != Backend.cpu) ...[
            SizedBox(height: 10),
            Text(
                'ui_gpu_is_experimental_models_at_or_above_gpu_safet'.loc +
                'size load on CPU and say why; a GPU load or '
                'generation failure falls back to CPU automatically. '
                'GPU generation can make the phone stutter while it '
                'runs; CPU is slower but keeps the phone smoother.',
                style: t.small.copyWith(color: t.orange)),
          ],
          // Actual backend of the loaded model, with the reason
          // when it differs from the choice above.
          if (Get.isRegistered<LocalImageService>() &&
              Get.find<LocalImageService>().isModelLoaded.value) ...[
            SizedBox(height: 10),
            Text(
              'ui_loaded_model_runs_on'.loc +
              '${Get.find<LocalImageService>().currentBackend.value.displayName}.'
              '${Get.find<LocalImageService>().backendFallbackNote.value.isEmpty ? '' : ' ${Get.find<LocalImageService>().backendFallbackNote.value}'}',
              style: t.small,
            ),
          ],
        ]),
      ),
      // GPU safety
      _sliderRow(
        context,
        label: 'ui_gpu_safety'.loc,
        valueLabel: guard <= 0 ? 'Off' : '$guard MB',
        value: guard.toDouble().clamp(0, 4096),
        min: 0,
        max: 4096,
        divisions: 16,
        caption:
            'Models at or above this size use CPU. Smaller models can use GPU Experimental.',
        onChanged: (v) => controller.setImageGenGpuGuardMb(v.toInt()),
        below: [
          if (guard <= 0 || guard >= 2048)
            AppNotice(
                guard <= 0
                    ? 'GPU Safety is off. Large models may crash or freeze on GPU.'
                    : 'High GPU Safety allows larger models on GPU and may crash, freeze, or overheat some phones.',
                icon: Icons.warning_amber_rounded,
                color: t.orange),
        ],
      ),

      Padding(
        padding: EdgeInsets.fromLTRB(16, 18, 16, 2),
        child: Row(children: [
          Icon(Icons.tune_rounded, size: 18, color: t.accent),
          SizedBox(width: 8),
          Text('ui_generation_settings'.loc,
              style: t.body.copyWith(fontWeight: FontWeight.w700)),
        ]),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(16, 14, 16, 2),
        child: Text(
          'ui_a_model_starts_from_its_recommended_preset_your_'.loc +
          'below are saved for that model and always win when it '
          'loads again.',
          style: t.small,
        ),
      ),

      // Steps
      _sliderRow(
        context,
        label: 'ui_steps'.loc,
        valueLabel: controller.imageSteps.value.toString(),
        value: stepsValue
            .clamp(1, AppConstants.maxImageSteps)
            .toDouble(),
        min: 1,
        max: AppConstants.maxImageSteps.toDouble(),
        divisions: AppConstants.maxImageSteps - 1,
        color: isOver ? t.orange : null,
        caption:
            'Photoreal SD 1.5 usually needs 20-30; LCM/Lightning presets use far fewer.',
        onChanged: (v) => controller.setImageSteps(v.toInt()),
        below: [
          if (isOver)
            AppNotice('Above 30 steps is much slower for little gain.',
                icon: Icons.warning_amber_rounded, color: t.orange),
        ],
      ),

      // Dimensions. SD 1.5 people deform below its native 512px
      // short side, so portrait 512x768 is the preset default.
      Padding(
        padding: EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('ui_image_size'.loc, style: t.body)),
            Text(dimensionKey,
                style: t.body.copyWith(color: t.muted, fontFeatures: _tabular)),
          ]),
          const SizedBox(height: 12),
          AppChips<String>(
            items: const [
              ('512x768', 'Portrait 512×768'),
              ('512x512', 'Square 512×512'),
              ('768x512', 'Landscape 768×512'),
              ('384x384', 'Small 384×384'),
            ],
            selected: dimensionKey,
            onSelected: (v) {
              final parts = v.split('x');
              controller.setImageGenDimensions(
                  int.parse(parts[0]), int.parse(parts[1]));
            },
          ),
          const SizedBox(height: 10),
          Text(
              'Portrait is recommended for people. SDXL is always capped to a 384px longest side for memory safety.',
              style: t.small),
          if (width < 512 || height < 512) ...[
            SizedBox(height: 10),
            AppNotice(
                'Below a 512px short side, SD 1.5 faces and bodies deform more easily.',
                icon: Icons.warning_amber_rounded,
                color: t.orange),
          ],
        ]),
      ),

      // CFG
      _sliderRow(
        context,
        label: 'ui_cfg'.loc,
        valueLabel: controller.imageGenCfg.value.toStringAsFixed(1),
        value: controller.imageGenCfg.value.clamp(1.0, 12.0).toDouble(),
        min: 1,
        max: 12,
        divisions: 22,
        caption:
            'Preset-controlled: about 7 for photoreal SD 1.5, 1.5 for LCM/Lightning.',
        onChanged: controller.setImageGenCfg,
      ),

      // Sampler
      Padding(
        padding: EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('ui_sampler'.loc, style: t.body),
          const SizedBox(height: 12),
          AppChips<SampleMethod>(
            items: const [
              (SampleMethod.dpmpp2m, 'DPM++ 2M'),
              (SampleMethod.eulerA, 'Euler A'),
              (SampleMethod.lcm, 'LCM'),
            ],
            selected: controller.imageSampleMethod.value,
            onSelected: controller.setImageSampleMethod,
          ),
        ]),
      ),

      // Negative prompt
      Padding(
        padding: EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('ui_negative_prompt'.loc, style: t.body),
          const SizedBox(height: 8),
          TextField(
            controller: controller.imageNegativePromptController,
            minLines: 2,
            maxLines: 4,
            style: t.body,
            decoration: appInputDecoration(
              context,
              hint: AppConstants.defaultImageNegativePrompt,
            ),
            onSubmitted: controller.setImageNegativePrompt,
          ),
          _fieldFooter(
            context,
            note: 'Sent to the image model to suppress deformity.',
            onSave: () async {
              await controller.setImageNegativePrompt(
                  controller.imageNegativePromptController.text);
              if (context.mounted) {
                _confirmSaved(context, 'Negative prompt saved');
              }
            },
          ),
        ]),
      ),

      // Image improvements: each quality fix is switchable. Light
      // ones cost no generation time; heavy ones are off by
      // default and OFF restores the original light behaviour.
      // Manual edits saved for a model always win over toggles.
      Padding(
        padding: EdgeInsets.fromLTRB(16, 14, 16, 2),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.auto_fix_high_rounded, size: 18, color: t.accent),
            SizedBox(width: 8),
            Text('ui_image_improvements'.loc,
                style: t.body.copyWith(fontWeight: FontWeight.w700)),
          ]),
          SizedBox(height: 2),
          Text(
            'ui_each_improvement_can_be_turned_on_or_off_off_ret'.loc +
            'the original light behaviour. Your own saved edits for '
            'a model always win.',
            style: t.small,
          ),
          SizedBox(height: 10),
          Text('ui_light_no_extra_cost'.loc,
              style: t.small.copyWith(color: t.muted)),
        ]),
      ),
      _improvementToggleRow(
        context,
        title: 'ui_negative_prompt_against_distortion'.loc,
        explanation:
            'Sends the anti-deformity negative prompt by default. '
            'No extra generation time.',
        value: controller.imageImproveNegativePrompt.value,
        onChanged: controller.setImageImproveNegativePrompt,
      ),
      _improvementToggleRow(
        context,
        title: 'ui_preset_quality'.loc,
        explanation:
            'Uses each model\'s recommended CFG and sampler. '
            'No extra generation time.',
        value: controller.imageImprovePresetQuality.value,
        onChanged: controller.setImageImprovePresetQuality,
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(16, 10, 16, 2),
        child: Text('ui_heavy_slower'.loc,
            style: t.small.copyWith(color: t.muted)),
      ),
      _improvementToggleRow(
        context,
        title: 'ui_face_fix'.loc,
        explanation:
            'Detects faces and refines each one after generation. '
            'Costs one extra generation per face.',
        value: controller.imageFaceFixEnabled.value,
        onChanged: controller.setImageFaceFixEnabled,
      ),
      if (controller.imageFaceFixEnabled.value) ...[
        _sliderRow(
          context,
          label: 'ui_face_fix_strength'.loc,
          valueLabel: controller.imageFaceFixStrength.value
              .toStringAsFixed(2),
          value: controller.imageFaceFixStrength.value
              .clamp(AppConstants.minImageFaceFixStrength,
                  AppConstants.maxImageFaceFixStrength)
              .toDouble(),
          min: AppConstants.minImageFaceFixStrength,
          max: AppConstants.maxImageFaceFixStrength,
          divisions: 14,
          caption:
              'How strongly the face crop is re-rendered. About 0.40 '
              'repairs features without changing the face; higher '
              'changes more and can drift identity.',
          onChanged: controller.setImageFaceFixStrength,
        ),
        _sliderRow(
          context,
          label: 'ui_face_fix_crop_margin'.loc,
          valueLabel:
              '${controller.imageFaceFixMargin.value.toStringAsFixed(2)}×',
          value: controller.imageFaceFixMargin.value
              .clamp(AppConstants.minImageFaceFixMargin,
                  AppConstants.maxImageFaceFixMargin)
              .toDouble(),
          min: AppConstants.minImageFaceFixMargin,
          max: AppConstants.maxImageFaceFixMargin,
          divisions: 13,
          caption:
              'How much context around the face is included in the '
              'refine crop. About 1.75× covers hairline and jaw.',
          onChanged: controller.setImageFaceFixMargin,
        ),
      ],
      _improvementToggleRow(
        context,
        title: 'ui_large_dimensions'.loc,
        explanation:
            'Portrait 512×768-class size. Off uses the original '
            'small 384px-class size, much faster.',
        value: controller.imageImproveLargeDimensions.value,
        onChanged: controller.setImageImproveLargeDimensions,
      ),
      _improvementToggleRow(
        context,
        title: 'ui_more_steps'.loc,
        explanation:
            'Uses the model\'s recommended step count (e.g. 28). '
            'Off uses the original light count (15).',
        value: controller.imageImproveMoreSteps.value,
        onChanged: controller.setImageImproveMoreSteps,
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(16, 18, 16, 2),
        child: Row(children: [
          Icon(Icons.restart_alt_rounded, size: 18, color: t.accent),
          SizedBox(width: 8),
          Text('ui_reset'.loc,
              style: t.body.copyWith(fontWeight: FontWeight.w700)),
        ]),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 14),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              OutlinedButton(
                onPressed: controller.applyOriginalLightImageMode,
                child:
                    Text('ui_original_light_mode'.loc),
              ),
              OutlinedButton(
                onPressed: () async {
                  final confirmed = await showDialog<bool>(
                    context: context,
                    builder: (dialogContext) => AlertDialog(
                      title: Text('ui_original_image_settings'.loc),
                      content: Text('ui_restores_all_image_settings_to_how_they_were_bef'.loc +
                          'CPU، حجم 384×384، خطوات خفيفة، بدون تحسينات، '
                          'وبينمسح تعديلاتك المحفوظة لكل موديل. '
                          'الموديلات والمحادثات والمفاتيح ما بينمسحوا.\n\n'
                          'Restores every image setting to before any '
                          'modification: CPU, 384x384, light steps, no '
                          'improvements, saved per-model edits cleared. '
                          'Models, chats, and keys are not deleted.'),
                      actions: [
                        TextButton(
                          onPressed: () =>
                              Navigator.of(dialogContext).pop(false),
                          child: Text('ui_cancel_2'.loc),
                        ),
                        TextButton(
                          onPressed: () =>
                              Navigator.of(dialogContext).pop(true),
                          child: Text('ui_restore'.loc),
                        ),
                      ],
                    ),
                  );
                  if (confirmed == true) {
                    await controller.resetImageSettingsToOriginal();
                  }
                },
                child: Text('ui_original_image_settings'.loc),
              ),
            ],
          ),
        ),
      ),

    ]);
  }


  /// Permissions & background: overlay bubble, accessibility, battery
  /// exemption and the background service. The section is a plain list of
  /// rows; every action opens a system screen — Android never lets an app
  /// grant these to itself.
  Widget _buildMemoryToggleRow(BuildContext context) {
    final memory = Get.find<AgentMemoryService>();
    return AppRow(
      icon: Icons.psychology_outlined,
      title: 'ui_agent_memory'.loc,
      subtitle: memory.enabled.value
          ? 'The agent remembers facts across chats'
          : 'Off — the agent starts each chat fresh',
      trailing: Switch(
        value: memory.enabled.value,
        onChanged: (v) => memory.setEnabled(v),
      ),
      onTap: () => memory.setEnabled(!memory.enabled.value),
    );
  }

  Widget _buildMemoryFactsPage(BuildContext context) {
    final memory = Get.find<AgentMemoryService>();
    if (memory.factObjects.isEmpty) {
      return Padding(
        padding: EdgeInsets.all(16),
        child: Text(
          'ui_no_facts_saved_yet_the_agent_saves_facts_with_th'.loc,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppGroup(dividerIndent: 68, children: [
          // Phase 2: each fact shows its scope and type; the order
          // matches the stored list, so delete-by-index stays aligned.
          for (var i = 0; i < memory.factObjects.length; i++)
            AppRow(
              icon: Icons.lightbulb_outline_rounded,
              title: memory.factObjects[i].text,
              subtitle:
                  '${memory.factObjects[i].scope.label} · ${memory.factObjects[i].type.label}',
              trailing: IconButton(
                icon: Icon(Icons.delete_outline_rounded),
                onPressed: () => memory.removeAt(i),
              ),
            ),
        ]),
        SizedBox(height: 12),
        TextButton(
          onPressed: () => memory.clearAll(),
          child: Text('ui_clear_all'.loc),
        ),
      ],
    );
  }

  Widget _buildBackgroundToggleRow(BuildContext context) {
    final tasks = Get.find<BackgroundTaskService>();
    return AppRow(
      icon: Icons.play_circle_outline_rounded,
      title: 'ui_background_tasks'.loc,
      subtitle: tasks.enabled.value
          ? 'Long guest commands keep running in the background (holds a wake lock and shows a notification while a job runs)'
          : 'Off — guest commands only run while the chat is open',
      trailing: Switch(
        value: tasks.enabled.value,
        onChanged: (v) => tasks.setEnabled(v),
      ),
      onTap: () => tasks.setEnabled(!tasks.enabled.value),
    );
  }

  String _backgroundJobsSummary() {
    final tasks = Get.find<BackgroundTaskService>();
    final running = tasks.jobs.where((j) => j.isRunning).length;
    final queued = tasks.jobs.where((j) => j.isQueued).length;
    if (running > 0) return '$running running';
    if (queued > 0) return '$queued queued';
    return '${tasks.jobs.length} jobs';
  }

  Widget _buildBackgroundJobsPage(BuildContext context) {
    final tasks = Get.find<BackgroundTaskService>();
    final jobs = tasks.jobs;
    if (jobs.isEmpty) {
      return Padding(
        padding: EdgeInsets.all(16),
        child: Text(
          'ui_no_jobs_yet_the_agent_starts_jobs_with_the_backg'.loc,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppGroup(dividerIndent: 68, children: [
          for (final job in jobs)
            AppRow(
              icon: Icons.terminal_rounded,
              title: job.command,
              subtitle: _backgroundJobSubtitle(job),
              trailing: (job.isQueued || job.isRunning)
                  ? TextButton(
                      onPressed: () => tasks.cancelJob(job.id),
                      child: Text('ui_cancel'.loc),
                    )
                  : null,
            ),
        ]),
        SizedBox(height: 12),
        TextButton(
          onPressed: () => tasks.clearFinished(),
          child: Text('ui_clear_finished'.loc),
        ),
      ],
    );
  }

  String _backgroundJobSubtitle(BackgroundJob job) {
    final buffer = StringBuffer(job.statusLabel);
    if (job.exitCode != null) buffer.write(' · exit ${job.exitCode}');
    final tail = job.outputTail;
    if (tail.isNotEmpty) {
      final shown = tail.length > 200 ? '${tail.substring(0, 200)}…' : tail;
      buffer.write('\n$shown');
    }
    return buffer.toString();
  }

  /// Arabic disclosure before a sensitive permission (phase 5):
  /// what, why, limits, and that revoking is always the user's.
  Future<bool> _disclose(
    BuildContext context, {
    required String title,
    required String body,
    String confirm = 'فهمت، كمّل',
  }) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(confirm),
          ),
        ],
      ),
    );
    return go == true;
  }

  /// In-app privacy page (phase 5): every sensitive permission,
  /// why it exists, its limits, and how to revoke it.
  Widget _buildPrivacyPage(BuildContext context) {
    final t = AppTokens.of(context);
    Widget item(String title, String body) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: t.body.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text(body, style: t.caption.copyWith(height: 1.5)),
            ],
          ),
        );
    return AppGroup(children: [
      item('الجلسة المعلنة',
          'الوكيل ما بيشتغل ولا بيسمع بالخفاء. كل جلسة بتبدأ بكبسة منك '
          '(الفقاعة، بلاطة الإعدادات السريعة، الودجت، الاختصار، أو أمر '
          'بالمحادثة) وبتظهر بإشعار دائم فيه إيقاف وإيقاف مؤقت وحالة. '
          'الإيقاف من الإشعار بيوقف كل شي فوراً، بما فيه الاستماع.'),
      item('إمكانية الوصول',
          'حتى يقرأ الوكيل عناصر الشاشة ويكبسها بطلبك فقط. الإرسال '
          'والدفع والشراء والحذف بتوقف لموافقتك دائماً. حقول كلمات '
          'المرور وشاشات الأذونات والتثبيت والقفل ممنوعة كلياً. شاشتك '
          'ما بتغادر هاتفك. الإلغاء: إعدادات النظام ← إمكانية الوصول.'),
      item('الظهور فوق التطبيقات (الفقاعة)',
          'جوهرة صغيرة فوق التطبيقات التانية حتى تشوف الوكيل وتوقفه '
          'وين ما كنت. ما بتقرأ شي من الشاشة.'),
      item('الميكروفون والاستماع',
          'بس داخل جلسة معلنة والفقاعة شغالة: ١٦٠ ثانية أوامر مباشرة، '
          'وبعدها «hey loca» بس. التعرف على الجهاز نفسه، الصوت ما '
          'بيتسجل ولا بيترفع، والجوهرة بتبين الاستماع.'),
      item('تثبيت التحديثات',
          'حتى يثبت MindLoca تحديثه من GitHub لما تطلب أنت. الوكيل '
          'ممنوع يكبس شاشات التثبيت — التثبيت بكبستك أنت.'),
      item('البطارية',
          'اختياري: حتى سامسونج ما يبطئ النموذج بالخلفية. بنفتح قائمة '
          'النظام وأنت بتقرر — التطبيق ما بيطلب الإعفاء لحاله أبداً.'),
      item('الملفات والتخزين',
          'ما في صلاحية ملفات شاملة. الملفات من منتقي النظام باختيارك، '
          'والحفظ بمجلد التطبيق أو التنزيلات عبر النظام.'),
      item('عند إعادة التشغيل',
          'MindLoca ما بيفتح لحاله ولا بيبدأ أي جلسة بعد إعادة تشغيل '
          'الهاتف.'),
      const SizedBox(height: 12),
    ]);
  }

  Widget _buildPermissionsGroup(BuildContext context) {
    final t = AppTokens.of(context);
    if (!Get.isRegistered<OverlayService>()) {
      return AppRow(
        icon: Icons.shield_outlined,
        title: 'ui_permissions_background'.loc,
        subtitle: 'ui_unavailable_in_this_build'.loc,
      );
    }
    final overlay = Get.find<OverlayService>();
    return Column(children: [
      AppRow(
        icon: Icons.privacy_tip_outlined,
        title: 'الخصوصية والأذونات الحساسة',
        subtitle: 'شو كل إذن، ليش، وحدوده، وكيف تلغيه',
        chevron: true,
        onTap: () => Get.to(() => _SettingsPage(
            title: 'الخصوصية والأذونات الحساسة',
            builder: (ctx) => _buildPrivacyPage(ctx),
            reactive: false)),
      ),
      AppRow(
        icon: Icons.layers_outlined,
        title: 'ui_draw_over_other_apps'.loc,
        subtitle: overlay.canDrawOverlays.value
            ? 'Granted — the floating bubble can be shown'
            : 'Needed for the floating bubble',
        trailing: Text(
            overlay.canDrawOverlays.value ? 'Granted' : 'Not granted',
            style: t.caption.copyWith(fontSize: 14)),
        chevron: true,
        onTap: () async {
          if (!overlay.canDrawOverlays.value && context.mounted) {
            final go = await _disclose(
              context,
              title: 'الظهور فوق التطبيقات؟',
              body: 'حتى تظهر فقاعة الوكيل الصغيرة فوق التطبيقات '
                  'التانية: بتشوف حالته وبتوقفه وين ما كنت. الفقاعة '
                  'ما بتقرأ الشاشة، وإخفاؤها أو إلغاء الإذن بيدك بأي وقت.',
              confirm: 'فهمت، افتح الإعدادات',
            );
            if (!go) return;
          }
          await overlay.requestOverlayPermission();
          if (!overlay.canDrawOverlays.value && context.mounted) {
            showToast('Overlay not granted',
                'Allow "Display over other apps" for MindLoca, then try again.',
                tone: ToastTone.warning);
          }
        },
      ),
      AppRow(
        icon: Icons.bubble_chart_outlined,
        title: 'ui_floating_bubble'.loc,
        subtitle: overlay.bubbleNoPermission.value &&
                !overlay.canDrawOverlays.value
            ? 'Agent wanted the bubble — grant "Draw over other apps" above'
            : overlay.isBubbleRunning.value
                ? (overlay.voiceListening.value
                    ? 'شغال — عم اسمعك، احكي أمرك أو «hey loca»'
                    : 'شغال — الفقاعة والوكيل جاهزين')
                : 'مطفي — مفتاح واحد بيشغّل الفقاعة والصوت والوكيل معاً',
        trailing: Switch(
          value: overlay.isBubbleRunning.value,
          onChanged: (on) async {
            try {
              if (on) {
                // ONE switch: bubble + voice + declared session
                // together, sensible defaults, no toggle hunting.
                overlay.setVoiceWakeEnabled(true);
                await overlay.startBubble();
              } else {
                await overlay.stopBubble();
              }
            } catch (e) {
              if (context.mounted) {
                showToast('Bubble needs permission',
                    'Grant "Draw over other apps" first, then turn the bubble on.',
                    tone: ToastTone.warning);
              }
            }
          },
        ),
        onTap: () async {
          try {
            if (overlay.isBubbleRunning.value) {
              await overlay.stopBubble();
            } else {
              overlay.setVoiceWakeEnabled(true);
              await overlay.startBubble();
            }
          } catch (_) {
            await overlay.requestOverlayPermission();
          }
        },
      ),
      AppRow(
        icon: Icons.mic_none_rounded,
        title: 'bubble_voice'.loc,
        subtitle: overlay.voiceListening.value
            ? 'Listening now — say a command, or «hey loca»'
            : overlay.isBubbleRunning.value
                ? 'الصوت بيشتغل مع الفقاعة: 160 ثانية أوامر مباشرة، وبعدها «hey loca»'
                : 'بيشتغل لحاله لما تشغّل المفتاح فوق — ما في مفتاح تاني',
        trailing: Text(
            overlay.voiceListening.value ? 'عم اسمعك' : '—',
            style: t.caption.copyWith(fontSize: 14)),
      ),
      AppRow(
        icon: Icons.download_outlined,
        title: 'حزمة العربية على الجهاز',
        subtitle: 'نزّل العربية من إعدادات الإدخال الصوتي حتى يفهمك '
            'بدون إنترنت وبأخطاء أقل',
        chevron: true,
        onTap: () => const VoiceService().openVoiceSettings(),
      ),
      AppRow(
        icon: Icons.accessibility_new_rounded,
        title: 'ui_accessibility_2'.loc,
        subtitle: overlay.accessibilityBound.value
            ? 'On and running — the phone agent can read and tap '
                'the screen'
            : overlay.accessibilityEnabled.value
                ? 'Enabled in Settings but not running — Samsung may '
                    'have stopped it; tap to check, or toggle it off '
                    'and on'
                : 'Off — tap to enable MindLoca in system '
                    'Accessibility settings',
        trailing: Text(
            overlay.accessibilityBound.value
                ? 'On'
                : overlay.accessibilityEnabled.value
                    ? 'Not running'
                    : 'Off',
            style: t.caption.copyWith(fontSize: 14)),
        chevron: true,
        onTap: () async {
          // Transparency disclosure before the system toggle:
          // why accessibility is needed, what it can/can't do,
          // and that sessions are declared with tap-to-stop.
          final go = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('ليش إمكانية الوصول؟'),
              content: const Text(
                'وكيل MindLoca بيحتاج إمكانية الوصول حتى يقرأ عناصر '
                'الشاشة ويكبسها بطلبك فقط.\n\n'
                '• ما بيشتغل بالخفاء: كل جلسة تحكم معلنة بإشعار '
                'دائم، والكبس عليه بيوقفها فوراً.\n'
                '• الإرسال والدفع والحذف بتوقف لموافقتك دائماً.\n'
                '• حقول كلمات المرور وشاشات الأذونات والتثبيت '
                'ممنوعة عليه كلياً.\n'
                '• شاشتك ما بتغادر هاتفك، والتعطيل بيدك بأي وقت '
                'من إعدادات النظام.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('إلغاء'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: const Text('فهمت، افتح الإعدادات'),
                ),
              ],
            ),
          );
          if (go == true) overlay.openAccessibilitySettings();
        },
      ),
      AppRow(
        icon: Icons.battery_charging_full_rounded,
        title: 'ui_battery_unrestricted'.loc,
        subtitle:
            'ui_stops_samsung_moving_mindloca_to_slow_cores_in_t'.loc,
        chevron: true,
        onTap: () async {
          final go = await _disclose(
            context,
            title: 'بطارية غير مقيدة؟',
            body: 'اختياري: بيمنع سامسونج يبطئ النموذج وهو بالخلفية، '
                'مقابل استهلاك بطارية أعلى شوي. رح نفتح قائمة إعدادات '
                'البطارية بالنظام وأنت بتختار MindLoca وبتقرر.',
            confirm: 'فهمت، افتح القائمة',
          );
          if (!go) return;
          try {
            await LlamaCluster.requestBatteryUnrestricted();
            if (context.mounted) {
              showToast('Battery', 'Battery exemption requested.',
                  tone: ToastTone.success);
            }
          } catch (_) {
            if (context.mounted) {
              showToast('Battery',
                  'Could not open the battery settings. Allow it by hand in system Settings.',
                  tone: ToastTone.warning);
            }
          }
        },
      ),
      AppRow(
        icon: Icons.play_circle_outline_rounded,
        title: 'ui_background_service'.loc,
        subtitle:
            'ui_keeps_the_model_server_and_cluster_worker_runnin'.loc,
        trailing: AppTag('On', color: t.green),
      ),
    ]);
  }
}

/// A settings section on its own page. Rebuilds with the controller state.
class _SettingsPage extends StatelessWidget {
  final String title;
  final WidgetBuilder builder;

  /// Rebuild on controller changes. Off for pages that read no observables
  /// (or manage their own Obx), which GetX would otherwise reject.
  final bool reactive;
  const _SettingsPage(
      {required this.title, required this.builder, this.reactive = true});

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return Scaffold(
      backgroundColor: t.bg,
      appBar: appScreenBar(context, title: title, showBack: true),
      body: reactive ? Obx(() => _list(context)) : _list(context),
    );
  }

  Widget _list(BuildContext context) => ListView(
        padding: kPagePadding,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [const SizedBox(height: 8), builder(context)],
      );
}



/// Image generation settings, moved from Settings > Performance to
/// the Models section (they are model settings). Same controls.
class ImageSettingsView extends SettingsView {
  const ImageSettingsView({super.key});

  @override
  Widget build(BuildContext context) {
    return Obx(() => ListView(
          padding: kPagePadding,
          children: [
            SectionHeader('image_settings'.loc,
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 8)),
            _buildImageGenerationGroup(context),
          ],
        ));
  }
}
