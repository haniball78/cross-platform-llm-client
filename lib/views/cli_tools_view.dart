import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../controllers/settings_controller.dart';
import '../core/ui.dart';
import '../services/agent_service.dart';
import '../services/cli_tools.dart';

/// Summary for the Models → CLI tools row: how many of the three
/// keys are set.
String cliToolsSummary() {
  final settings = Get.find<SettingsController>();
  final set = [
    settings.groqKey.value,
    settings.anthropicKey.value,
    settings.googleKey.value,
  ].where((k) => k.trim().isNotEmpty).length;
  return '$set of 3 keys set';
}

/// The CLI tools page, reached from Models → CLI tools (moved out
/// of Settings 2026-12-06): one obscured key field per tool, plus
/// the opencode installer for the Linux guest. The fields reuse the
/// cloud-provider keys already stored in settings (Groq, Anthropic,
/// Google) — no second copy of any key. Keys are typed here by the
/// user, stored in Hive settings, and passed to the guest as
/// environment variables only when a task runs — never written to a
/// file, never sent to the agent in chat.
///
/// The page reads no observables outside the install card (its
/// fields use plain TextEditingControllers), so it must not be
/// built inside an Obx — GetX throws when an Obx builder registers
/// zero observables. The install card manages its own Obx.
class CliToolsPage extends StatefulWidget {
  const CliToolsPage({super.key});

  @override
  State<CliToolsPage> createState() => _CliToolsPageState();
}

class _CliToolsPageState extends State<CliToolsPage> {
  @override
  void initState() {
    super.initState();
    if (Get.isRegistered<AgentService>()) {
      unawaited(Get.find<AgentService>().probeOpencodeInstalled());
    }
  }

  void _confirmSaved(BuildContext context, String message) {
    FocusScope.of(context).unfocus();
    showToast('Saved', message, tone: ToastTone.success);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final settings = Get.find<SettingsController>();
    return Scaffold(
      backgroundColor: t.bg,
      appBar: appScreenBar(context, title: 'CLI tools', showBack: true),
      body: ListView(
        padding: kPagePadding,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          const SizedBox(height: 8),
          _CliKeyField(
            label: 'opencode — Groq API key',
            hint: 'Paste Groq key (gsk_…)',
            textController: settings.groqKeyController,
            note: 'opencode runs in the Linux guest with this key — the '
                'same key as the Groq cloud provider.',
            onSave: (value) async {
              await settings.setApiKey('groq', value);
              if (context.mounted) {
                _confirmSaved(context, 'Groq API key saved');
              }
            },
          ),
          _BackupKeysSection(
            provider: 'groq',
            toolLabel: 'opencode',
            note: 'If a key runs out of usage, the next one is tried '
                'automatically.',
            onSaved: (message) => _confirmSaved(context, message),
          ),
          const SectionHeader('Installation'),
          const _InstallOpencodeCard(),
          const SectionHeader('Claude Code'),
          _CliKeyField(
            label: 'Claude Code — Anthropic API key',
            hint: 'Paste Anthropic key (sk-ant-…)',
            textController: settings.anthropicKeyController,
            note: 'Claude Code runs in the Linux guest with this key — '
                'the same key as the Anthropic cloud provider.',
            onSave: (value) async {
              await settings.setApiKey('anthropic', value);
              if (context.mounted) {
                _confirmSaved(context, 'Anthropic API key saved');
              }
            },
          ),
          _BackupKeysSection(
            provider: 'anthropic',
            toolLabel: 'Claude Code',
            note: 'If a key runs out of usage, the next one is tried '
                'automatically.',
            onSaved: (message) => _confirmSaved(context, message),
          ),
          const SectionHeader('agy'),
          _CliKeyField(
            label: 'agy — Gemini API key',
            hint: 'Paste Gemini key (AIza…)',
            textController: settings.googleKeyController,
            note: 'agy runs in the guest terminal with this key — the '
                'same key as the Google cloud provider. There is no chat '
                'tool for agy yet: run it in the Terminal tab, or sign '
                'in to Google there instead of a key.',
            onSave: (value) async {
              await settings.setApiKey('google', value);
              if (context.mounted) {
                _confirmSaved(context, 'Gemini API key saved');
              }
            },
          ),
          _BackupKeysSection(
            provider: 'google',
            toolLabel: 'agy',
            note: 'Stored here for the guest terminal — agy has no chat '
                'tool yet, so nothing switches automatically.',
            onSaved: (message) => _confirmSaved(context, message),
          ),
        ],
      ),
    );
  }
}

/// The opencode installer card: status + Install / Reinstall button.
/// The button starts AgentService.installOpencode (detached installer
/// + done-marker poll, like the Chromium installer); the status line
/// shows its progress and its honest failure reason. Only a passing
/// probe afterwards counts as installed — the card never claims
/// success from the installer exit code alone.
class _InstallOpencodeCard extends StatelessWidget {
  const _InstallOpencodeCard();

  @override
  Widget build(BuildContext context) {
    if (!Get.isRegistered<AgentService>()) {
      return const SizedBox.shrink();
    }
    final agent = Get.find<AgentService>();
    return Obx(() {
      final t = AppTokens.of(context);
      final installing = agent.opencodeInstalling.value;
      final installed = agent.opencodeInstalled.value;
      final message = agent.opencodeInstallMessage.value;
      return AppCard(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const IconBadge(Icons.terminal_rounded, size: 36),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        installed
                            ? 'opencode ${CliTools.opencodeVersion} installed'
                            : 'opencode not installed',
                        style: t.bodyStrong,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        installed
                            ? 'The agent tool opencodeRun can run tasks in '
                                'the Linux guest.'
                            : 'Downloaded into the Linux guest (~78 MB) — '
                                'opencodeRun needs it to run tasks.',
                        style: t.small,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (message.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(message, style: t.small),
            ],
            const SizedBox(height: 12),
            PillButton(
              label: installing
                  ? 'Installing…'
                  : installed
                      ? 'Reinstall opencode'
                      : 'Install opencode',
              primary: true,
              onPressed: installing
                  ? null
                  : () async {
                      await agent.installOpencode();
                    },
            ),
          ],
        ),
      );
    });
  }
}

/// Backup keys for one CLI provider, as extra *connections*:
/// the primary key stays the main option above, and these are the
/// other connections, tried in order when a key's usage runs out.
/// Collapsed by default — the row shows how many connections are
/// saved and the last 4 characters of each (so the user can tell
/// them apart), and a tap opens the list to add, edit or remove
/// one. Each connection's key is obscured like the primary.
class _BackupKeysSection extends StatefulWidget {
  const _BackupKeysSection({
    required this.provider,
    required this.toolLabel,
    required this.note,
    required this.onSaved,
  });

  final String provider;
  final String toolLabel;
  final String note;
  final void Function(String message) onSaved;

  @override
  State<_BackupKeysSection> createState() => _BackupKeysSectionState();
}

class _BackupKeysSectionState extends State<_BackupKeysSection> {
  var _open = false;
  late final List<TextEditingController> _controllers;

  @override
  void initState() {
    super.initState();
    final settings = Get.find<SettingsController>();
    _controllers = settings
        .backupKeysFor(widget.provider)
        .map((k) => TextEditingController(text: k))
        .toList();
  }

  @override
  void dispose() {
    for (final c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _saveAll() async {
    final settings = Get.find<SettingsController>();
    await settings.setBackupKeysFor(
        widget.provider, _controllers.map((c) => c.text).toList());
    if (mounted) widget.onSaved('Backup keys saved');
  }

  void _add() => setState(() => _controllers.add(TextEditingController()));

  Future<void> _remove(int index) async {
    final removed = _controllers.removeAt(index);
    removed.dispose();
    await _saveAll();
    if (mounted) setState(() {});
  }

  static String _last4(String key) =>
      key.length <= 4 ? key : key.substring(key.length - 4);

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final saved = _controllers
        .map((c) => c.text.trim())
        .where((k) => k.isNotEmpty)
        .toList();
    final value = saved.isEmpty
        ? 'No other connections'
        : '${saved.length} ${saved.length == 1 ? 'key' : 'keys'} · '
            '${saved.take(2).map((k) => '…${_last4(k)}').join(' · ')}'
            '${saved.length > 2 ? ' · +${saved.length - 2} more' : ''}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppRow(
          icon: Icons.link_rounded,
          title: 'Other connections',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.caption.copyWith(fontSize: 14),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                _open
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
                size: 20,
                color: t.muted,
              ),
            ],
          ),
          onTap: () => setState(() => _open = !_open),
        ),
        if (_open) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(widget.note, style: t.small),
          ),
          for (var i = 0; i < _controllers.length; i++)
            _CliKeyField(
              label: '${widget.toolLabel} — connection ${i + 2}',
              hint: 'Paste backup key',
              textController: _controllers[i],
              note: 'Tried in order after the primary key.',
              onSave: (_) => _saveAll(),
              onDelete: () => _remove(i),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Align(
              alignment: Alignment.centerLeft,
              child: PillButton(
                label: 'Add connection',
                icon: Icons.add_rounded,
                onPressed: _add,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// One obscured key field on the CLI tools page: label, text field
/// with a show/hide eye, a note, and a Save button. The value lives
/// in the shared settings controller (the same Hive key the cloud
/// providers use) — this widget never holds a key of its own, and
/// the eye only reveals it on this screen.
class _CliKeyField extends StatefulWidget {
  const _CliKeyField({
    required this.label,
    required this.hint,
    required this.textController,
    required this.note,
    required this.onSave,
    this.onDelete,
  });

  final String label;
  final String hint;
  final TextEditingController textController;
  final String note;
  final Future<void> Function(String value) onSave;

  /// Set for a backup connection: removes this key from the list.
  final VoidCallback? onDelete;

  @override
  State<_CliKeyField> createState() => _CliKeyFieldState();
}

class _CliKeyFieldState extends State<_CliKeyField> {
  var _obscure = true;

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.label, style: t.body),
          const SizedBox(height: 10),
          TextField(
            controller: widget.textController,
            obscureText: _obscure,
            autocorrect: false,
            enableSuggestions: false,
            style: t.mono.copyWith(fontSize: 14),
            decoration: appInputDecoration(
              context,
              hint: widget.hint,
              suffix: IconButton(
                tooltip: _obscure ? 'Show key' : 'Hide key',
                onPressed: () => setState(() => _obscure = !_obscure),
                icon: Icon(
                  _obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 20,
                  color: t.muted,
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 0, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(widget.note, style: t.small),
                  ),
                ),
                const SizedBox(width: 12),
                if (widget.onDelete != null)
                  IconButton(
                    tooltip: 'Remove this connection',
                    onPressed: widget.onDelete,
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      size: 20,
                      color: t.red,
                    ),
                  ),
                PillButton(
                  label: 'Save',
                  primary: true,
                  onPressed: () =>
                      widget.onSave(widget.textController.text),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
