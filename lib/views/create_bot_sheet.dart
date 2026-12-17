import 'package:flutter/material.dart';
import '../core/l10n.dart';
import 'package:get/get.dart';

import '../core/ui.dart';
import '../services/hive_service.dart';

/// Creates a custom bot: name, instructions, local-only.
///
/// Opens as an app sheet from the bot picker and from Settings.
/// Returns the new bot's id, or null when the sheet is dismissed
/// without creating one. The caller switches to the new bot; the
/// sheet itself only creates. Editing a custom bot is a later
/// slice — this sheet creates, it never edits.
Future<String?> showCreateBotSheet(BuildContext context) {
  return showAppSheet<String>(
    context,
    title: 'ui_create_bot'.loc,
    subtitle: 'ui_name_instructions_and_tools_for_a_new_bot'.loc,
    builder: (ctx) => const _CreateBotForm(),
  );
}

class _CreateBotForm extends StatefulWidget {
  const _CreateBotForm();

  @override
  State<_CreateBotForm> createState() => _CreateBotFormState();
}

class _CreateBotFormState extends State<_CreateBotForm> {
  final _name = TextEditingController();
  final _instructions = TextEditingController();
  var _localOnly = false;
  String? _nameError;

  @override
  void dispose() {
    _name.dispose();
    _instructions.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _nameError = 'Enter a name for your bot.');
      return;
    }
    final bot = await Get.find<HiveService>().createBot(
      name: name,
      instructions: _instructions.text,
      localOnly: _localOnly,
    );
    if (!mounted) return;
    Navigator.of(context).pop(bot.id);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        AppField(
          label: 'ui_name'.loc,
          child: TextField(
            key: const Key('bot_name_field'),
            controller: _name,
            textCapitalization: TextCapitalization.words,
            style: t.body,
            decoration: appInputDecoration(context, hint: 'Bot name'),
            onChanged: (_) {
              if (_nameError != null) setState(() => _nameError = null);
            },
          ),
        ),
        if (_nameError != null)
          Padding(
            padding: EdgeInsets.only(left: 2, top: 6),
            child: Text(_nameError!, style: t.small.copyWith(color: t.red)),
          ),
        SizedBox(height: 12),
        AppField(
          label: 'ui_instructions'.loc,
          helper: 'What this bot is and how it should answer. '
              'Prepended to the prompt — keep it short, small local '
              'models pay for every token.',
          child: TextField(
            key: Key('bot_instructions_field'),
            controller: _instructions,
            minLines: 3,
            maxLines: 8,
            style: t.body,
            decoration: appInputDecoration(
                context, hint: 'How should this bot work?'),
          ),
        ),
        SizedBox(height: 12),
        AppRow(
          icon: Icons.cloud_off_rounded,
          title: 'ui_local_only'.loc,
          subtitle: _localOnly
              ? 'Never uses the cloud — like the Private space.'
              : 'The cloud may be used under the normal privacy policy.',
          trailing: Switch(
            value: _localOnly,
            onChanged: (v) => setState(() => _localOnly = v),
          ),
        ),
        SizedBox(height: 16),
        PrimaryButton(
          key: Key('create_bot_submit'),
          label: 'ui_create_bot'.loc,
          onPressed: _create,
        ),
      ],
    );
  }
}
