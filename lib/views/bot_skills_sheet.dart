import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../core/ui.dart';
import '../models/bot.dart';
import '../models/tool_bundle.dart';
import '../services/hive_service.dart';

/// Per-bot tool bundle assignment (slice 3): which tool bundles a bot loads.
///
/// Opens from a bot's row in Settings → Bots. Checkboxes for every
/// tool bundle, grouped by category. Assignment and enabled are separate:
/// a tool bundle assigned here but switched off in Tools stays off until
/// it is re-enabled there — the row says so, greyed, and stays
/// checkable. Saving writes the bot's toolBundleIds (stored under the
/// 'skillIds' key) via HiveService.saveBot; built-ins are assignable too, their
/// defaults are just defaults, not locks. When nothing changed,
/// nothing is written, so a bot on "all tool bundles" (null) keeps null
/// instead of turning into an explicit list that would miss a tool bundle
/// added later. The engine reads toolBundleIds in a later slice; this
/// sheet only stores the assignment.
Future<void> showBotToolsSheet(BuildContext context, Bot bot) async {
  await showAppSheet<void>(
    context,
    title: 'Tools for ${bot.name}',
    subtitle: 'Which tool bundles this bot loads. A tool bundle switched off in '
        'Tools stays off even when assigned here.',
    builder: (ctx) => _BotToolsForm(bot: bot),
  );
}

class _BotToolsForm extends StatefulWidget {
  const _BotToolsForm({required this.bot});

  final Bot bot;

  @override
  State<_BotToolsForm> createState() => _BotToolsFormState();
}

class _BotToolsFormState extends State<_BotToolsForm> {
  late final List<ToolBundle> _toolBundles;
  late final Set<String> _initial;
  late Set<String> _checked;

  @override
  void initState() {
    super.initState();
    _toolBundles = Get.find<HiveService>().getToolBundles();
    // Null means all tool bundles: every box starts checked.
    _initial = widget.bot.toolBundleIds == null
        ? {for (final s in _toolBundles) s.id}
        : {...widget.bot.toolBundleIds!};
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
      for (final s in _toolBundles)
        if (_checked.contains(s.id)) s.id
    ];
    await Get.find<HiveService>()
        .saveBot(widget.bot.copyWith(toolBundleIds: ids));
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final byCategory = <ToolCategory, List<ToolBundle>>{
      for (final c in ToolCategory.values) c: [],
    };
    for (final toolBundle in _toolBundles) {
      byCategory[toolBundle.category]!.add(toolBundle);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
          child: Text(
            'Assigned tool bundles load when this bot runs. A tool bundle that is '
            'switched off in Tools stays off until you re-enable it '
            'there.',
            style: t.small,
          ),
        ),
        for (final category in ToolCategory.values)
          if (byCategory[category]!.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 8, 6, 4),
              child: Text(
                '${category.labelAr} · ${category.label}',
                style: t.small.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            AppGroup(dividerIndent: 68, children: [
              for (final toolBundle in byCategory[category]!)
                Opacity(
                  // A disabled tool bundle is greyed but still checkable:
                  // assignment and enabled are separate.
                  opacity: toolBundle.enabled ? 1.0 : 0.55,
                  child: AppRow(
                    title: toolBundle.name,
                    subtitle: toolBundle.enabled
                        ? toolBundle.description
                        : '${toolBundle.description} · Off',
                    trailing: Checkbox(
                      key: Key('bot_tool_${toolBundle.id}'),
                      value: _checked.contains(toolBundle.id),
                      onChanged: (v) => setState(() {
                        if (v == true) {
                          _checked.add(toolBundle.id);
                        } else {
                          _checked.remove(toolBundle.id);
                        }
                      }),
                    ),
                    onTap: () => setState(() {
                      if (_checked.contains(toolBundle.id)) {
                        _checked.remove(toolBundle.id);
                      } else {
                        _checked.add(toolBundle.id);
                      }
                    }),
                  ),
                ),
            ]),
          ],
        const SizedBox(height: 16),
        PrimaryButton(
          key: const Key('save_bot_tools'),
          label: 'Save',
          onPressed: _save,
        ),
      ],
    );
  }
}
