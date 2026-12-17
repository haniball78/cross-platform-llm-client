/// The compound-approval card: shown in Chat while a destructive
/// action waits for the user's yes (a prepared message, a dangerous
/// click, a raw tap on a dangerous label, a destructive shell
/// command). It names the exact action — for a prepared message the
/// exact recipient and text — and offers موافق / إلغاء. Nothing runs
/// from here except through the callbacks ChatController wires to
/// the existing pending-destructive gate.
library;

import 'package:flutter/material.dart';
import '../core/l10n.dart';

import '../services/voice_service.dart';

class ApprovalCard extends StatelessWidget {
  /// The pending call, as stored by AgentService.
  final Map<String, dynamic> pending;
  final VoidCallback onApprove;
  final VoidCallback onCancel;

  const ApprovalCard({
    super.key,
    required this.pending,
    required this.onApprove,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final question = VoiceHelpers.approvalQuestionForPending(pending);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        margin: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFFF9500).withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: const Color(0xFFFF9500).withValues(alpha: 0.35),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: [
              Icon(Icons.warning_amber_rounded,
                  size: 16, color: Color(0xFFFF9500)),
              SizedBox(width: 6),
              Text('ui_waiting_for_your_approval_nothing_has_been_sent_'.loc,
                  style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFFF9500))),
            ]),
            SizedBox(height: 6),
            Text(question, style: theme.textTheme.bodyMedium),
            SizedBox(height: 10),
            Row(children: [
              Expanded(
                child: FilledButton(
                  onPressed: onApprove,
                  child: Text('ui_approve'.loc),
                ),
              ),
              SizedBox(width: 10),
              Expanded(
                child: OutlinedButton(
                  onPressed: onCancel,
                  child: Text('ui_cancel_3'.loc),
                ),
              ),
            ]),
          ],
        ),
      ),
    );
  }
}
