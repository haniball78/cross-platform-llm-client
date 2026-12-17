import 'dart:async';
import '../core/l10n.dart';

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
    settings.opencodeKey.value,
    settings.anthropicKey.value,
    settings.googleKey.value,
  ].where((k) => k.trim().isNotEmpty).length;
  return '$set of 3 keys set';
}

/// The CLI tools page, reached from Models → CLI tools (moved out
/// of Settings 2026-12-06): one obscured key field per tool, plus
/// the opencode installer for the Linux guest. The opencode key is
/// opencode's own (opencode.ai/zen) — its own Hive slot; the other
/// fields reuse the cloud-provider keys already stored in settings
/// (Groq, Anthropic, Google) — no second copy of any key. Keys are
/// typed here by the user, stored in Hive settings, and passed to
/// the guest as environment variables only when a task runs — never
/// written to a file, never sent to the agent in chat.
///
/// The page reads no observables outside the install card (its
/// fields use plain TextEditingControllers), so it must not be
/// built inside an Obx — GetX throws when an Obx builder registers
/// zero observables. The install card manages its own Obx.
class CliToolsPage extends StatefulWidget {
  /// Embedded as the fourth Models top tab («أدوات CLI»): no own
  /// Scaffold/app bar, the Models screen provides them.
  final bool embedded;
  const CliToolsPage({super.key, this.embedded = false});

  @override
  State<CliToolsPage> createState() => _CliToolsPageState();
}

class _CliToolsPageState extends State<CliToolsPage> {
  @override
  void initState() {
    super.initState();
    if (Get.isRegistered<AgentService>()) {
      final agent = Get.find<AgentService>();
      unawaited(agent.probeOpencodeInstalled());
      unawaited(agent.ensureOpencodeSmallModel());
      unawaited(agent.probeClaudeInstalled());
      unawaited(agent.probeAgyInstalled());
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
    final agent = Get.isRegistered<AgentService>()
        ? Get.find<AgentService>()
        : null;
    final body = ListView(
        padding: kPagePadding,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          SizedBox(height: 8),
          _CliKeyField(
            label: 'ui_opencode_opencode_api_key_original'.loc,
            hint: 'Paste opencode key',
            textController: settings.opencodeKeyController,
            note: 'opencode\u2019s own key (opencode.ai/zen) — for '
                'opencode/big-pickle and other opencode models. This '
                'is the key opencode runs with by default.',
            onSave: (value) async {
              await settings.setApiKey('opencode', value);
              if (context.mounted) {
                _confirmSaved(context, 'opencode API key saved');
              }
            },
          ),
          _CliKeyField(
            label: 'ui_opencode_groq_api_key_optional'.loc,
            hint: 'Paste Groq key (gsk_…)',
            textController: settings.groqKeyController,
            note: 'Optional — only used when a Groq model is picked '
                'in Settings → Models. Never the opencode key above: '
                'that one is for opencode\u2019s own models.',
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
          _ExtraProvidersSection(
            onSaved: (message) => _confirmSaved(context, message),
          ),
          const SectionHeader('Installation'),
          if (agent != null)
            _InstallCliCard(
              installedTitle:
                  'opencode ${CliTools.opencodeVersion} installed',
              notInstalledTitle: 'opencode not installed',
              installedNote: 'The agent tool opencodeRun can run tasks in '
                  'the Linux guest.',
              notInstalledNote:
                  'Downloaded into the Linux guest (~78 MB) — '
                  'opencodeRun needs it to run tasks.',
              installLabel: 'Install opencode',
              reinstallLabel: 'Reinstall opencode',
              isInstalling: agent.opencodeInstalling,
              installMessage: agent.opencodeInstallMessage,
              isInstalled: agent.opencodeInstalled,
              onInstall: () async {
                await agent.installOpencode();
              },
            ),
          SectionHeader('Claude Code'),
          _CliKeyField(
            label: 'ui_claude_code_anthropic_api_key'.loc,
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
          if (agent != null)
            _InstallCliCard(
              installedTitle: 'Claude Code installed',
              notInstalledTitle: 'Claude Code not installed',
              installedNote: 'The agent tool claudeRun can run tasks in '
                  'the Linux guest.',
              notInstalledNote:
                  'Downloaded into the Linux guest (~411 MB) — '
                  'claudeRun needs it to run tasks.',
              installLabel: 'Install Claude Code',
              reinstallLabel: 'Reinstall Claude Code',
              isInstalling: agent.claudeInstalling,
              installMessage: agent.claudeInstallMessage,
              isInstalled: agent.claudeInstalled,
              onInstall: () async {
                await agent.installClaude();
              },
            ),
          SectionHeader('agy'),
          _CliKeyField(
            label: 'ui_agy_gemini_api_key'.loc,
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
          if (agent != null)
            _InstallCliCard(
              installedTitle: 'agy installed',
              notInstalledTitle: 'agy not installed',
              installedNote: 'Run it from the Terminal tab — there is no '
                  'chat tool for agy.',
              notInstalledNote:
                  'Downloaded into the Linux guest (~95 MB) — run it '
                  'from the Terminal tab. There is no chat tool for agy.',
              installLabel: 'Install agy',
              reinstallLabel: 'Reinstall agy',
              isInstalling: agent.agyInstalling,
              installMessage: agent.agyInstallMessage,
              isInstalled: agent.agyInstalled,
              onInstall: () async {
                await agent.installAgy();
              },
            ),
        ],
      );
    if (widget.embedded) return body;
    return Scaffold(
      backgroundColor: t.bg,
      appBar: appScreenBar(context, title: 'ui_cli_tools'.loc, showBack: true),
      body: body,
    );
  }
}

/// One installer card for a CLI tool in the Linux guest: status +
/// Install / Reinstall button. Same visual shape for all three
/// tools; only the texts and the AgentService fields differ. The
/// button starts the tool's detached installer (script + done-
/// marker poll, like the Chromium installer); the status line
/// shows its progress and its honest failure reason. Only a
/// passing probe afterwards counts as installed — the card never
/// claims success from the installer exit code alone.
class _InstallCliCard extends StatelessWidget {
  const _InstallCliCard({
    required this.installedTitle,
    required this.notInstalledTitle,
    required this.installedNote,
    required this.notInstalledNote,
    required this.installLabel,
    required this.reinstallLabel,
    required this.isInstalling,
    required this.installMessage,
    required this.isInstalled,
    required this.onInstall,
  });

  final String installedTitle;
  final String notInstalledTitle;
  final String installedNote;
  final String notInstalledNote;
  final String installLabel;
  final String reinstallLabel;
  final RxBool isInstalling;
  final RxString installMessage;
  final RxBool isInstalled;
  final Future<void> Function() onInstall;

  @override
  Widget build(BuildContext context) {
    if (!Get.isRegistered<AgentService>()) {
      return const SizedBox.shrink();
    }
    return Obx(() {
      final t = AppTokens.of(context);
      final installing = isInstalling.value;
      final installed = isInstalled.value;
      final message = installMessage.value;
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
                        installed ? installedTitle : notInstalledTitle,
                        style: t.bodyStrong,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        installed ? installedNote : notInstalledNote,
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
                      ? reinstallLabel
                      : installLabel,
              primary: true,
              onPressed: installing
                  ? null
                  : () async {
                      await onInstall();
                    },
            ),
          ],
        ),
      );
    });
  }
}

/// Backup keys for one CLI provider, for the SAME connection:
/// the primary key stays the main option above, and these are
/// additional keys for the same provider, tried in order when a
/// key's usage runs out. (They are not other connections: each
/// tool's backups belong to its own provider.)
/// Collapsed by default — the row shows how many backup keys are
/// saved and the last 4 characters of each (so the user can tell
/// them apart), and a tap opens the list to add, edit or remove
/// one. Each backup key is obscured like the primary.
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
        ? 'No backup keys'
        : '${saved.length} ${saved.length == 1 ? 'key' : 'keys'} · '
            '${saved.take(2).map((k) => '…${_last4(k)}').join(' · ')}'
            '${saved.length > 2 ? ' · +${saved.length - 2} more' : ''}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppRow(
          icon: Icons.link_rounded,
          title: 'ui_backup_keys'.loc,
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
              label: '${widget.toolLabel} — backup key ${i + 1}',
              hint: 'Paste backup key',
              textController: _controllers[i],
              note: 'Tried in order after the primary key.',
              onSave: (_) => _saveAll(),
              onDelete: () => _remove(i),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Align(
              alignment: Alignment.centerLeft,
              child: PillButton(
                label: 'ui_add_backup_key'.loc,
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

/// Other providers for opencode ONLY: opencode is a multi-provider
/// client, so besides its own key it can also use keys from
/// other providers (Google, Mistral, ...). Each row here is one
/// provider's key, passed to opencode as an env var on every run,
/// so opencode sees that provider too. Adding a provider fills
/// its key in from the one already saved for that provider (e.g.
/// the Google key saved for agy) — change it here if needed.
/// Collapsed by default, like the backup keys. Claude Code and
/// agy do not get this section: their keys belong to one provider
/// each, and only opencode combines providers.
class _ExtraProvidersSection extends StatefulWidget {
  const _ExtraProvidersSection({required this.onSaved});

  final void Function(String message) onSaved;

  @override
  State<_ExtraProvidersSection> createState() =>
      _ExtraProvidersSectionState();
}

class _ExtraProvidersSectionState extends State<_ExtraProvidersSection> {
  var _open = false;
  late final List<({String provider, TextEditingController controller})>
      _rows;

  @override
  void initState() {
    super.initState();
    final settings = Get.find<SettingsController>();
    _rows = settings
        .opencodeExtraProviders()
        .map((e) => (
              provider: e.provider,
              controller: TextEditingController(text: e.key),
            ))
        .toList();
  }

  @override
  void dispose() {
    for (final r in _rows) {
      r.controller.dispose();
    }
    super.dispose();
  }

  Future<void> _saveAll() async {
    final settings = Get.find<SettingsController>();
    await settings.setOpencodeExtraProviders(_rows
        .map((r) => (provider: r.provider, key: r.controller.text))
        .toList());
    if (mounted) widget.onSaved('Other providers saved');
  }

  void _add(String provider) {
    final settings = Get.find<SettingsController>();
    setState(() => _rows.add((
          provider: provider,
          controller: TextEditingController(
              text: settings.savedKeyForProvider(provider)),
        )));
  }

  Future<void> _remove(int index) async {
    final removed = _rows.removeAt(index);
    removed.controller.dispose();
    await _saveAll();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final added = _rows.map((r) => r.provider).toSet();
    final remaining = CliTools.opencodeExtraProviderIds
        .where((p) => !added.contains(p))
        .toList();
    final value = _rows.isEmpty
        ? 'No other providers'
        : '${_rows.length} ${_rows.length == 1 ? 'provider' : 'providers'} · '
            '${_rows.take(2).map((r) => CliTools.opencodeProviderName(r.provider)).join(' · ')}'
            '${_rows.length > 2 ? ' · +${_rows.length - 2} more' : ''}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppRow(
          icon: Icons.hub_outlined,
          title: 'ui_other_providers'.loc,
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
            padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              'ui_opencode_sees_these_keys_too_add_a_provider_it_c'.loc +
              'use besides its own models. The key fills in from the one already '
              'saved for that provider; change it here if needed.',
              style: t.small,
            ),
          ),
          for (var i = 0; i < _rows.length; i++)
            _CliKeyField(
              label:
                  'opencode — ${CliTools.opencodeProviderName(_rows[i].provider)} key',
              hint:
                  'Paste ${CliTools.opencodeProviderName(_rows[i].provider)} key',
              textController: _rows[i].controller,
              note:
                  'Passed to opencode as ${CliTools.opencodeProviderEnvVar(_rows[i].provider) ?? ''}.',
              onSave: (_) => _saveAll(),
              onDelete: () => _remove(i),
            ),
          if (remaining.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final p in remaining)
                    PillButton(
                      label: 'Add ${CliTools.opencodeProviderName(p)}',
                      icon: Icons.add_rounded,
                      onPressed: () => _add(p),
                    ),
                ],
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
                    padding: EdgeInsets.only(top: 6),
                    child: Text(widget.note, style: t.small),
                  ),
                ),
                SizedBox(width: 12),
                if (widget.onDelete != null)
                  IconButton(
                    tooltip: 'ui_remove_this_backup_key'.loc,
                    onPressed: widget.onDelete,
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      size: 20,
                      color: t.red,
                    ),
                  ),
                PillButton(
                  label: 'ui_save'.loc,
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
