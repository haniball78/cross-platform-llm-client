import 'package:flutter/material.dart';
import '../core/l10n.dart';
import 'package:get/get.dart';

import '../core/ui.dart';
import '../models/tool_bundle.dart';
import '../services/hive_service.dart';
import 'create_tool_sheet.dart';

/// Tools slice 2 — the management page: every tool bundle grouped by
/// category, with an enabled switch, and create / edit / delete for
/// custom tool bundles.
///
/// The list observes [HiveService.toolBundlesVersion] through Obx, so a
/// save or delete from the sheet rebuilds it without a navigation
/// round-trip. Built-ins can be switched on and off but never edited
/// or deleted: the catalog is what every tool bundle id in the engine
/// resolves against. A disabled tool bundle is listed but never loaded —
/// the switch is the whole point of the page: a run loads only the
/// tool bundles it needs, and a tool bundle the user never wants costs nothing.
///
/// Per-bot assignment is a later slice: this page manages tool bundles,
/// it does not attach them to bots.
class ToolsPage extends StatelessWidget {
  const ToolsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return Scaffold(
      backgroundColor: t.bg,
      appBar: appScreenBar(context, title: 'ui_tools'.loc),
      body: ListView(
        padding: kPagePadding,
        children: [
          AppGroup(dividerIndent: 68, children: [
            AppRow(
              key: Key('create_tool_row'),
              icon: Icons.add_rounded,
              title: 'ui_create_tool_bundle'.loc,
              subtitle: 'ui_name_category_instructions_and_tools'.loc,
              chevron: true,
              onTap: () => showCreateToolSheet(context),
            ),
          ]),
          if (Get.isRegistered<HiveService>())
            Obx(() {
              final hive = Get.find<HiveService>();
              // Read so the list rebuilds on every tool bundle save/delete.
              hive.toolBundlesVersion.value;
              final toolBundles = hive.getToolBundles();
              final byCategory = <ToolCategory, List<ToolBundle>>{
                for (final c in ToolCategory.values) c: [],
              };
              for (final toolBundle in toolBundles) {
                byCategory[toolBundle.category]!.add(toolBundle);
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final category in ToolCategory.values) ...[
                    SectionHeader(
                        '${category.labelAr} · ${category.label}',
                        padding: const EdgeInsets.fromLTRB(4, 8, 4, 8)),
                    AppGroup(dividerIndent: 68, children: [
                      for (final toolBundle in byCategory[category]!)
                        _ToolBundleRow(toolBundle: toolBundle),
                    ]),
                  ],
                ],
              );
            }),
          SizedBox(height: 12),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              'ui_a_tool_bundle_is_a_named_bundle_of_tools_the_age'.loc +
              'the tool bundles a run needs, so it sees fewer tools and stays '
              'focused. Built-in tool bundles ship with the app; custom tool bundles '
              'are yours to edit and delete.',
              style: t.small,
            ),
          ),
        ],
      ),
    );
  }
}

IconData _categoryIcon(ToolCategory category) => switch (category) {
      ToolCategory.phone => Icons.smartphone_rounded,
      ToolCategory.browser => Icons.public_rounded,
      ToolCategory.files => Icons.folder_outlined,
      ToolCategory.memory => Icons.psychology_outlined,
      ToolCategory.cli => Icons.terminal_rounded,
    };

String _toolCountLabel(int count) =>
    count == 1 ? '1 tool' : '$count tools';

/// One tool bundle row: name, description, tool count, and the enabled
/// switch. Custom tool bundles also get edit and delete actions, and
/// tapping the row opens the editor; built-ins get the switch only.
class _ToolBundleRow extends StatelessWidget {
  const _ToolBundleRow({required this.toolBundle});

  final ToolBundle toolBundle;

  Future<void> _toggle() async {
    if (!Get.isRegistered<HiveService>()) return;
    await Get.find<HiveService>()
        .saveToolBundle(toolBundle.copyWith(enabled: !toolBundle.enabled));
  }

  Future<void> _edit(BuildContext context) async {
    await showCreateToolSheet(context, toolBundle: toolBundle);
  }

  /// Deletes a custom tool bundle after a confirm sheet. The list rebuilds
  /// through toolBundlesVersion; nothing else points at a tool bundle yet, so
  /// no session migration is needed.
  Future<void> _delete(BuildContext context) async {
    final confirmed = await confirmSheet(
      context,
      title: 'Delete ${toolBundle.name}?',
      message: 'Chats using this tool bundle will lose it.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!confirmed) return;
    final removed =
        await Get.find<HiveService>().deleteToolBundle(toolBundle.id);
    if (!removed) return;
    if (context.mounted) {
      showToast('Deleted', '${toolBundle.name} removed.',
          tone: ToastTone.success);
    }
  }

  @override
  Widget build(BuildContext context) {
    final toggle = Switch(
      key: Key('tool_switch_${toolBundle.id}'),
      value: toolBundle.enabled,
      onChanged: (_) => _toggle(),
    );
    return AppRow(
      icon: _categoryIcon(toolBundle.category),
      title: toolBundle.name,
      subtitle:
          '${toolBundle.description} · ${_toolCountLabel(toolBundle.toolNames.length)}',
      trailing: toolBundle.isBuiltIn
          ? toggle
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  key: Key('edit_tool_${toolBundle.id}'),
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => _edit(context),
                ),
                IconButton(
                  key: Key('delete_tool_${toolBundle.id}'),
                  icon: const Icon(Icons.delete_outline_rounded),
                  onPressed: () => _delete(context),
                ),
                toggle,
              ],
            ),
      onTap: toolBundle.isBuiltIn ? null : () => _edit(context),
    );
  }
}
