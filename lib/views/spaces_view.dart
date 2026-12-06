import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../controllers/chat_controller.dart';
import '../core/haptics.dart';
import '../core/ui.dart';
import '../models/space.dart';
import '../services/hive_service.dart';
import '../services/tool_registry.dart';

/// Phase 4, slices 4–5 — the Spaces settings screen and its editor.
///
/// The list shows every stored space (the five built-ins plus any custom
/// one) and opens [SpaceEditView] for the chosen id. Saving goes through
/// [HiveService.saveSpace], which writes one `space_<id>` row — the same
/// row `_seedSpaces` only writes when absent, so a user edit is never
/// overwritten by a later launch.
///
/// "New space" asks for a starting kind, creates a custom space from
/// that kind's built-in template ([HiveService.createSpace]) and opens
/// its editor at once. The row is stored on creation, so the picker
/// offers it immediately (`ChatController.spaces` reads Hive live).
///
/// Built-in spaces are editable but not deletable: their id is also the
/// fallback every session relies on. Deletion is offered only for a
/// custom space, and [HiveService.deleteSpace] refuses a built-in id
/// even if a caller gets there another way.

IconData _spaceIcon(SpaceKind kind) => switch (kind) {
      SpaceKind.general => Icons.chat_bubble_outline_rounded,
      SpaceKind.coding => Icons.terminal_rounded,
      SpaceKind.phoneAutomation => Icons.smartphone_rounded,
      SpaceKind.writing => Icons.edit_note_rounded,
      SpaceKind.private => Icons.lock_outline_rounded,
    };

class SpacesView extends StatefulWidget {
  const SpacesView({super.key});

  @override
  State<SpacesView> createState() => _SpacesViewState();
}

class _SpacesViewState extends State<SpacesView> {
  List<Space> _spaces = const [];

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    if (!Get.isRegistered<HiveService>()) return;
    setState(() => _spaces = Get.find<HiveService>().getSpaces());
  }

  Future<void> _edit(Space space) async {
    Haptics.selectionClick();
    final saved = await Get.to<bool>(() => SpaceEditView(space: space));
    if (!mounted) return;
    if (saved == true) {
      _reload();
      // The active space is read live, but the picker chip watches the
      // id — refresh it so a renamed space shows its new name at once.
      if (Get.isRegistered<ChatController>()) {
        final chat = Get.find<ChatController>();
        if (chat.activeSpaceId.value == space.id) {
          chat.activeSpaceId.refresh();
        }
      }
    }
  }

  /// Ask for a starting kind, create the custom space and open it for
  /// editing. Cancelling the kind sheet creates nothing.
  Future<void> _newSpace() async {
    if (!Get.isRegistered<HiveService>()) return;
    Haptics.selectionClick();
    final kind = await _pickKind();
    if (kind == null || !mounted) return;
    final Space space;
    try {
      space = await Get.find<HiveService>().createSpace(kind: kind);
    } catch (e) {
      if (mounted) {
        showToast('Not created', 'The space could not be created: $e',
            tone: ToastTone.error);
      }
      return;
    }
    if (!mounted) return;
    _reload();
    await _edit(space);
  }

  /// The kind sheet: one row per built-in template, General first (the
  /// default). Returns null when dismissed.
  Future<SpaceKind?> _pickKind() {
    final t = AppTokens.of(context);
    return showModalBottomSheet<SpaceKind>(
      context: context,
      isScrollControlled: true,
      backgroundColor: t.isDark ? const Color(0xFF1C1C1E) : Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('New space', style: t.title),
              const SizedBox(height: 6),
              Text(
                'Pick a starting template. General is the default — the '
                'editor lets you change the name, rules, tools, memory and '
                'cloud policy.',
                style: t.small,
              ),
              const SizedBox(height: 14),
              AppGroup(dividerIndent: 60, children: [
                for (final template in Space.builtIns)
                  AppRow(
                    icon: _spaceIcon(template.kind),
                    title: template.name,
                    subtitle: template.kind == SpaceKind.general
                        ? 'Default — ${template.description}'
                        : template.description,
                    onTap: () => Navigator.of(ctx).pop(template.kind),
                  ),
              ]),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return Scaffold(
      backgroundColor: t.bg,
      appBar: appScreenBar(context, title: 'Spaces'),
      body: ListView(
        padding: kPagePadding,
        children: [
          const SectionHeader('Spaces',
              padding: EdgeInsets.fromLTRB(4, 8, 4, 8)),
          AppGroup(dividerIndent: 60, children: [
            for (final space in _spaces)
              AppRow(
                icon: _spaceIcon(space.kind),
                title: space.name,
                subtitle: space.description,
                chevron: true,
                onTap: () => _edit(space),
              ),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: PillButton(
                label: 'New space',
                icon: Icons.add_rounded,
                primary: true,
                onPressed: _newSpace,
              ),
            ),
          ]),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              'A space decides the chat rules, the tools the agent may use '
              'and how memory is kept. Built-in spaces can be edited but '
              'not deleted.',
              style: t.small,
            ),
          ),
        ],
      ),
    );
  }
}

/// Edits one existing space: name, description, rules, cloud and memory
/// policies, and the allowed tools. The id never changes — it is what
/// sessions and stored facts point at — and built-ins keep their kind.
class SpaceEditView extends StatefulWidget {
  const SpaceEditView({super.key, required this.space});

  final Space space;

  @override
  State<SpaceEditView> createState() => _SpaceEditViewState();
}

class _SpaceEditViewState extends State<SpaceEditView> {
  late final TextEditingController _name;
  late final TextEditingController _description;
  late final TextEditingController _rules;
  late SpaceCloudPolicy _cloud;
  late SpaceMemoryScope _scope;
  late bool _longTerm;
  late bool _readGlobal;
  late final Set<String> _tools;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final space = widget.space;
    _name = TextEditingController(text: space.name);
    _description = TextEditingController(text: space.description);
    _rules = TextEditingController(text: space.systemCard);
    _cloud = space.cloud;
    _scope = space.memory.scope;
    _longTerm = space.memory.longTerm;
    _readGlobal = space.memory.readGlobal;
    _tools = space.allowedTools.toSet();
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _rules.dispose();
    super.dispose();
  }

  /// The saved tool list, in the registry's canonical order. `listTools`
  /// is always included: it is the model's only entry point to the
  /// catalog, and a space without it would leave the agent blind.
  List<String> _savedTools() => [
        for (final tool in ToolRegistry.all)
          if (tool.name == 'listTools' || _tools.contains(tool.name))
            tool.name,
      ];

  Future<void> _save() async {
    if (_saving) return;
    final name = _name.text.trim();
    if (name.isEmpty) {
      showToast('Name required',
          'Give the space a name before saving.',
          tone: ToastTone.warning);
      return;
    }
    setState(() => _saving = true);
    final updated = widget.space.copyWith(
      name: name,
      description: _description.text.trim(),
      systemCard: _rules.text.trim(),
      allowedTools: _savedTools(),
      memory: SpaceMemoryPolicy(
        scope: _scope,
        longTerm: _longTerm,
        // readGlobal is meaningless without long-term memory; saving it
        // off keeps the stored policy honest instead of a switch that
        // looks on but can never read anything.
        readGlobal: _longTerm && _readGlobal,
      ),
      cloud: _cloud,
    );
    try {
      await Get.find<HiveService>().saveSpace(updated);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showToast('Not saved', 'The space could not be saved: $e',
            tone: ToastTone.error);
      }
      return;
    }
    if (!mounted) return;
    Haptics.lightImpact();
    showToast('Saved', '${updated.name} updated.', tone: ToastTone.success);
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop(true);
    } else {
      setState(() => _saving = false);
    }
  }

  Future<void> _confirmDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${widget.space.name}?'),
        content: const Text(
            'The space is removed from this device. Chats that used it '
            'fall back to General.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final removed = await Get.find<HiveService>().deleteSpace(widget.space.id);
    if (!mounted) return;
    if (!removed) {
      showToast('Not deleted', 'Built-in spaces cannot be deleted.',
          tone: ToastTone.warning);
      return;
    }
    showToast('Deleted', '${widget.space.name} removed.',
        tone: ToastTone.success);
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final space = widget.space;
    return Scaffold(
      backgroundColor: t.bg,
      appBar: appScreenBar(context, title: 'Edit ${space.name}'),
      body: ListView(
        padding: kPagePadding,
        children: [
          const SectionHeader('Basics',
              padding: EdgeInsets.fromLTRB(4, 8, 4, 8)),
          AppField(
            label: 'Name',
            child: TextField(
              controller: _name,
              textCapitalization: TextCapitalization.words,
              style: t.body,
              decoration:
                  appInputDecoration(context, hint: 'Space name'),
            ),
          ),
          const SizedBox(height: 12),
          AppField(
            label: 'Description',
            helper: 'One line, shown in the picker.',
            child: TextField(
              controller: _description,
              style: t.body,
              decoration:
                  appInputDecoration(context, hint: 'What is this space for?'),
            ),
          ),
          const SizedBox(height: 12),
          AppField(
            label: 'Rules',
            helper: 'Prepended to the prompt in this space. Keep it short — '
                'small local models pay for every token.',
            child: TextField(
              controller: _rules,
              minLines: 3,
              maxLines: 8,
              style: t.body,
              decoration: appInputDecoration(
                  context, hint: 'How should the agent work here?'),
            ),
          ),
          const SectionHeader('Cloud'),
          AppGroup(dividerIndent: 60, children: [
            AppRow(
              icon: Icons.cloud_off_rounded,
              title: 'Local only',
              subtitle: _cloud == SpaceCloudPolicy.localOnly
                  ? 'Never use the cloud. A cloud inference mode is refused '
                      'for this space.'
                  : 'The cloud may be used under the normal privacy policy.',
              trailing: Switch(
                value: _cloud == SpaceCloudPolicy.localOnly,
                onChanged: (v) => setState(() => _cloud = v
                    ? SpaceCloudPolicy.localOnly
                    : SpaceCloudPolicy.allowed),
              ),
              onTap: () => setState(() => _cloud =
                  _cloud == SpaceCloudPolicy.localOnly
                      ? SpaceCloudPolicy.allowed
                      : SpaceCloudPolicy.localOnly),
            ),
          ]),
          if (space.kind == SpaceKind.private &&
              _cloud != SpaceCloudPolicy.localOnly)
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 8, 6, 0),
              child: Text(
                'Private promises local-only. Allowing the cloud here breaks '
                'that promise — the privacy lock on this space will be gone.',
                style: t.small.copyWith(color: t.red),
              ),
            ),
          const SectionHeader('Memory'),
          AppGroup(dividerIndent: 60, children: [
            AppRow(
              icon: Icons.folder_shared_outlined,
              title: 'Memory scope',
              subtitle: _scope == SpaceMemoryScope.global
                  ? 'Facts are shared with every space.'
                  : 'Facts saved here stay in this space only.',
              trailing: DropdownButtonHideUnderline(
                child: DropdownButton<SpaceMemoryScope>(
                  value: _scope,
                  borderRadius: BorderRadius.circular(12),
                  items: const [
                    DropdownMenuItem(
                      value: SpaceMemoryScope.global,
                      child: Text('Global'),
                    ),
                    DropdownMenuItem(
                      value: SpaceMemoryScope.space,
                      child: Text('This space'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _scope = v);
                  },
                ),
              ),
            ),
            AppRow(
              icon: Icons.psychology_outlined,
              title: 'Long-term memory',
              subtitle: _longTerm
                  ? 'The agent remembers facts across chats in this space.'
                  : 'Nothing long-term is read or written in this space.',
              trailing: Switch(
                value: _longTerm,
                onChanged: (v) => setState(() {
                  _longTerm = v;
                  if (!v) _readGlobal = false;
                }),
              ),
              onTap: () => setState(() {
                _longTerm = !_longTerm;
                if (!_longTerm) _readGlobal = false;
              }),
            ),
            AppRow(
              icon: Icons.public_rounded,
              title: 'Read global facts',
              subtitle: _longTerm
                  ? 'Name, language and standing preferences from other '
                      'spaces are used here.'
                  : 'Off while long-term memory is off.',
              trailing: Switch(
                value: _longTerm && _readGlobal,
                onChanged: _longTerm
                    ? (v) => setState(() => _readGlobal = v)
                    : null,
              ),
              onTap: _longTerm
                  ? () => setState(() => _readGlobal = !_readGlobal)
                  : null,
            ),
          ]),
          const SectionHeader('Tools'),
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
            child: Text(
              'Only the checked tools exist for the agent in this space. '
              'listTools is always on — it is how the model finds the rest.',
              style: t.small,
            ),
          ),
          AppGroup(dividerIndent: 60, children: [
            for (final tool in ToolRegistry.all)
              AppRow(
                title: tool.name,
                subtitle: _toolSubtitle(tool),
                trailing: Checkbox(
                  value: tool.name == 'listTools' || _tools.contains(tool.name),
                  onChanged: tool.name == 'listTools'
                      ? null
                      : (v) => setState(() {
                            if (v == true) {
                              _tools.add(tool.name);
                            } else {
                              _tools.remove(tool.name);
                            }
                          }),
                ),
                onTap: tool.name == 'listTools'
                    ? null
                    : () => setState(() {
                          if (_tools.contains(tool.name)) {
                            _tools.remove(tool.name);
                          } else {
                            _tools.add(tool.name);
                          }
                        }),
              ),
          ]),
          const SizedBox(height: 20),
          Row(children: [
            Expanded(
              child: PillButton(
                label: _saving ? 'Saving…' : 'Save',
                primary: true,
                onPressed: _saving ? null : _save,
              ),
            ),
          ]),
          if (!space.isBuiltIn) ...[
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: PillButton(
                  label: 'Delete space',
                  destructive: true,
                  onPressed: _saving ? null : _confirmDelete,
                ),
              ),
            ]),
          ],
          const SizedBox(height: 8),
        ],
      ),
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
