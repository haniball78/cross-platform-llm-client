import 'package:flutter/material.dart';
import '../core/l10n.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';

import '../core/ui.dart';
import '../services/update_service.dart';
import 'chat_bubble.dart';

/// "Update available" sheet: release notes, then download progress and the
/// hand-off to the system installer.
class UpdateSheet extends StatelessWidget {
  const UpdateSheet({super.key});

  static String _mb(int bytes) =>
      '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final updates = Get.find<UpdateService>();
    return Obx(() {
      final release = updates.availableUpdate.value;
      if (release == null) return const SizedBox.shrink();
      final state = updates.state.value;
      final downloading = state == UpdateState.downloading;
      final installing = state == UpdateState.installing;

      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          IconBadge(Icons.system_update_rounded, size: 44),
          SizedBox(width: 12),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('ui_update_available'.loc,
                  style: GoogleFonts.inter(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.5,
                      color: t.text)),
              const SizedBox(height: 2),
              Text(
                  'MindLoca ${release.version}'
                  '${release.apkSize > 0 ? ' · ${_mb(release.apkSize)}' : ''}'
                  '${updates.currentVersion.value.isNotEmpty ? ' · you have ${updates.currentVersion.value}' : ''}',
                  style: t.caption),
            ]),
          ),
        ]),
        if (release.notes.trim().isNotEmpty) ...[
          const SizedBox(height: 16),
          Container(
            constraints: const BoxConstraints(maxHeight: 280),
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 4),
            decoration: BoxDecoration(
              color: t.fill,
              borderRadius: BorderRadius.circular(14),
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: MarkdownBody(
                data: release.notes,
                styleSheet: ChatBubble.answerStyle(context).copyWith(
                  p: t.caption.copyWith(color: t.text, height: 1.45),
                  strong: t.caption.copyWith(
                      color: t.text, height: 1.45, fontWeight: FontWeight.w600),
                  em: t.caption.copyWith(
                      color: t.text, height: 1.45, fontStyle: FontStyle.italic),
                  listBullet: t.caption.copyWith(color: t.text),
                  h2: t.bodyStrong,
                  h3: t.bodyStrong.copyWith(fontSize: 14),
                  blockquoteDecoration: BoxDecoration(
                    color: t.orange.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ),
          ),
        ],
        SizedBox(height: 16),
        if (updates.needsInstallPermission.value) ...[
          AppNotice(
            'Allow MindLoca to install apps, then come back. '
            'The installer opens automatically.',
            icon: Icons.lock_open_rounded,
          ),
          const SizedBox(height: 12),
        ],
        if (state == UpdateState.error &&
            updates.lastError.value.isNotEmpty) ...[
          AppNotice(updates.lastError.value,
              icon: Icons.error_outline_rounded, color: t.red),
          const SizedBox(height: 12),
        ],
        if (release.apkUrl == null)
          AppNotice(
              'No APK for this device in the release. Download it from GitHub: ${release.pageUrl}')
        else if (downloading) ...[
          AppProgressBar(
              value:
                  updates.progress.value > 0 ? updates.progress.value : null),
          SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: Text(
                  updates.totalBytes.value > 0
                      ? '${_mb(updates.downloadedBytes.value)} of ${_mb(updates.totalBytes.value)}'
                      : 'Starting download…',
                  style: t.caption),
            ),
            PillButton(label: 'ui_cancel'.loc, onPressed: updates.cancelDownload),
          ]),
        ] else ...[
          PrimaryButton(
            label: installing ? 'Opening installer…' : 'Download & install',
            icon: Icons.download_rounded,
            busy: installing,
            onPressed: () async {
              // Arabic disclosure before the install permission
              // (phase 5): what installs, from where, whose finger.
              final go = await showDialog<bool>(
                context: context,
                builder: (dialogContext) => AlertDialog(
                  title: const Text('تثبيت التحديث؟'),
                  content: const Text(
                    'رح ينزل تحديث MindLoca من GitHub وينفتح مثبّت '
                    'النظام. إذا طلب النظام إذن «تثبيت تطبيقات غير '
                    'معروفة» فهو لهالتحديث بس، والتثبيت النهائي بكبستك '
                    'أنت — الوكيل ممنوع يكبس شاشات التثبيت.'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dialogContext, false),
                      child: const Text('إلغاء'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(dialogContext, true),
                      child: const Text('فهمت، نزّل وثبّت'),
                    ),
                  ],
                ),
              );
              if (go == true) updates.downloadAndInstall();
            },
          ),
          SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: TonalButton.neutral(context, label: 'ui_skip_this_version'.loc,
                  onTap: () {
                updates.skipVersion(release.version);
                Navigator.pop(context);
              }),
            ),
            SizedBox(width: 10),
            Expanded(
              child: TonalButton.neutral(context,
                  label: 'ui_later'.loc, onTap: () => Navigator.pop(context)),
            ),
          ]),
        ],
      ]);
    });
  }
}
