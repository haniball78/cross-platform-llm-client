import 'package:flutter/material.dart';
import '../core/l10n.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:google_fonts/google_fonts.dart';
import '../models/chat_message.dart';
import '../utils/agent_card_parser.dart';
import '../utils/file_marker.dart';
import '../utils/thought_parser.dart';
import 'attachment_preview.dart';
import 'image_viewer.dart';
import 'shared_file_card.dart';
import 'thought_disclosure.dart';
import '../core/haptics.dart';
import '../core/ui.dart';

class ChatBubble extends StatelessWidget {
  final ChatMessage message;

  const ChatBubble({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == 'user';
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // Premium Generated Image Card (Assistant only)
    if (!isUser && message.decodedImageBytes != null) {
      return _buildGeneratedImageCard(context, isDark);
    }

    final visibleContent = message.fileName == null
        ? message.content
        : message.content.split('\n\nAttached file:').first;

    if (isUser) return _buildUser(context, isDark, visibleContent);

    final thoughtParts = splitThoughtTags(_cleanAssistantText(visibleContent));
    final answerContent = thoughtParts.answer.trim();
    // A guestShare result carries [FILE:…] markers: strip them from
    // the displayed text and render each one as a file card instead,
    // so "bring me the file" shows the file in the chat. Plain text
    // without markers renders exactly as before.
    final sharedFiles = parseFileMarkers(answerContent);
    final cleanAnswer = stripFileMarkers(answerContent);
    return _buildAssistant(
        context, isDark, thoughtParts, cleanAnswer, sharedFiles);
  }

  // ── User: deep-green accent bubble on the right ──
  Widget _buildUser(BuildContext context, bool isDark, String text) {
    final t = AppTokens.of(context);
    final maxW = MediaQuery.of(context).size.width * 0.8;
    return Padding(
      padding: const EdgeInsets.fromLTRB(48, 12, 16, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        if (message.decodedImageBytes != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: GestureDetector(
              onTap: () => ImageViewer.show(context, message.imageBase64!),
              child: ConstrainedBox(
                constraints:
                    BoxConstraints(maxWidth: maxW * 0.7, maxHeight: 260),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: Image.memory(
                    message.decodedImageBytes!,
                    // Decode at display size, not full resolution:
                    // full-size decodes made chat scrolling jank.
                    cacheWidth: 720,
                    gaplessPlayback: true,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(
                      width: 160,
                      height: 120,
                      color: t.accent,
                      child: const Center(
                          child: Icon(Icons.broken_image_rounded, size: 24)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (message.fileName != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxW),
              child: AttachmentPreview(
                fileName: message.fileName!,
                fileType: message.fileType,
                fileSize: message.fileSize,
                imageBase64: message.imageBase64,
                imagePath: message.imagePath,
                compact: true,
              ),
            ),
          ),
        if (text.trim().isNotEmpty)
          Container(
            constraints: BoxConstraints(maxWidth: maxW),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            decoration: BoxDecoration(
              color: t.accent,
              // One corner smaller — a quiet tail-less asymmetry.
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(22),
                topRight: Radius.circular(22),
                bottomLeft: Radius.circular(22),
                bottomRight: Radius.circular(6),
              ),
            ),
            child: SelectableText(
              text,
              style: GoogleFonts.inter(
                fontSize: 15.5,
                height: 1.45,
                letterSpacing: -0.1,
                color: t.onAccent,
              ),
            ),
          ),
      ]),
    );
  }

  // ── Assistant: plain text on the background, no bubble ──
  Widget _buildAssistant(BuildContext context, bool isDark,
      ThoughtParts thoughtParts, String answerContent,
      [List<SharedFileInfo> sharedFiles = const []]) {
    final muted = Theme.of(context).hintColor;
    final meta = <String>[
      if (message.tokensPerSec != null && message.tokensPerSec! > 0)
        '${message.tokensPerSec!.toStringAsFixed(1)} tok/s',
      if (message.imageGenDurationMs != null && message.imageGenDurationMs! > 0)
        _formatGenTime(message.imageGenDurationMs!),
    ];
    // Phase 5: a plan/step progress line renders as a task card, not
    // raw text. Anything else renders exactly as before.
    final agentCard = parseAgentCard(answerContent);
    final hasContent = thoughtParts.hasThought ||
        agentCard != null ||
        answerContent.isNotEmpty ||
        sharedFiles.isNotEmpty ||
        message.fileName != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 56, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (hasContent)
          Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (thoughtParts.hasThought)
                    ThoughtDisclosure(
                      thought: thoughtParts.thought,
                      durationSeconds: message.thoughtDurationSeconds,
                      styleSheet: _thoughtMarkdownStyle(context),
                    ),
                  if (agentCard != null)
                    _AgentCard(data: agentCard, isDark: isDark)
                  else if (answerContent.isNotEmpty)
                    MarkdownBody(
                      data: answerContent,
                      selectable: true,
                      styleSheet: answerStyle(context),
                    ),
                  for (final file in sharedFiles) SharedFileCard(file: file),
                  if (message.fileName != null) ...[
                    const SizedBox(height: 10),
                    AttachmentPreview(
                      fileName: message.fileName!,
                      fileType: message.fileType,
                      fileSize: message.fileSize,
                      imageBase64: message.imageBase64,
                      imagePath: message.imagePath,
                      compact: true,
                    ),
                  ],
                ]),
        const SizedBox(height: 4),
        // Nudge left so the copy glyph lines up with the text edge.
        Transform.translate(
            offset: const Offset(-6, 0),
            child: Row(children: [
              if (answerContent.isNotEmpty)
                _CopyButton(text: answerContent, color: muted),
              if (message.sourceLabel != null) ...[
                const SizedBox(width: 6),
                Flexible(child: _SourceBadge(message: message)),
              ],
              if (meta.isNotEmpty) ...[
                const SizedBox(width: 6),
                Text(meta.join(' · '),
                    style: GoogleFonts.inter(
                        fontSize: 12,
                        color: muted.withValues(alpha: 0.8),
                        fontFeatures: const [FontFeature.tabularFigures()])),
              ],
            ])),
      ]),
    );
  }

  /// Answer text style — shared with the streaming reply so text doesn't
  /// shift when generation finishes.
  static MarkdownStyleSheet answerStyle(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final color = Theme.of(context).colorScheme.onSurface;
    final muted = Theme.of(context).hintColor;
    final base = GoogleFonts.inter(
        fontSize: 15.5, color: color, height: 1.6, letterSpacing: -0.1);
    final codeBlockBg =
        isDark ? const Color(0xFF141916) : const Color(0xFFF1EDE2);

    return MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
      p: base,
      strong: base.copyWith(fontWeight: FontWeight.w600),
      em: base.copyWith(fontStyle: FontStyle.italic),
      listBullet: base,
      code: GoogleFonts.firaCode(
        fontSize: 13,
        color: color,
        backgroundColor: codeBlockBg,
      ),
      codeblockDecoration: BoxDecoration(
        color: codeBlockBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.07)
                : Colors.black.withValues(alpha: 0.06),
            width: 0.5),
      ),
      h1: base.copyWith(fontSize: 22, fontWeight: FontWeight.w700, height: 1.3),
      h2: base.copyWith(fontSize: 19, fontWeight: FontWeight.w700, height: 1.3),
      h3: base.copyWith(
          fontSize: 17, fontWeight: FontWeight.w600, height: 1.35),
      pPadding: const EdgeInsets.only(bottom: 2),
      codeblockPadding: const EdgeInsets.all(14),
      blockquote: base.copyWith(color: muted),
      blockquoteDecoration: BoxDecoration(
        border: Border(
          left: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.15)
                : Colors.black.withValues(alpha: 0.15),
            width: 3,
          ),
        ),
      ),
      blockquotePadding: const EdgeInsets.only(left: 14, top: 2, bottom: 2),
    );
  }

  MarkdownStyleSheet _thoughtMarkdownStyle(BuildContext context) {
    final muted = Theme.of(context).hintColor;
    final base = GoogleFonts.inter(fontSize: 13, color: muted, height: 1.4);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
      p: base,
      strong: base.copyWith(fontWeight: FontWeight.w600),
      em: base.copyWith(fontStyle: FontStyle.italic),
      listBullet: base,
      code: GoogleFonts.firaCode(
        fontSize: 11,
        color: muted,
        backgroundColor:
            isDark ? const Color(0xFF242C26) : const Color(0xFFECE7DB),
      ),
      codeblockDecoration: BoxDecoration(
        color: isDark ? const Color(0xFF242C26) : const Color(0xFFECE7DB),
        borderRadius: BorderRadius.circular(10),
      ),
    );
  }

  String _formatGenTime(int ms) {
    if (ms < 1000) return '${ms}ms';
    if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)}s';
    final m = ms ~/ 60000;
    final s = (ms % 60000) ~/ 1000;
    return s > 0 ? '${m}m ${s}s' : '${m}m';
  }

  String _cleanAssistantText(String text) {
    return text
        .replaceAll('<|endoftext|>', '')
        .replaceAll('<|im_end|>', '')
        .replaceAll('<|end|>', '')
        .trim();
  }

  Widget _buildGeneratedImageCard(BuildContext context, bool isDark) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 56, 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: GestureDetector(
          onTap: () => ImageViewer.show(context, message.imageBase64!),
          child: Container(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width * 0.82,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.08)
                    : Colors.black.withValues(alpha: 0.06),
                width: 0.5,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(23),
              child: Stack(
                children: [
                  Image.memory(
                    message.decodedImageBytes!,
                    cacheWidth: 1080,
                    width: double.infinity,
                    gaplessPlayback: true,
                    errorBuilder: (_, __, ___) => Container(
                      height: 150,
                      color: isDark
                          ? const Color(0xFF1B211D)
                          : const Color(0xFFFFFFFF),
                      child: const Center(
                          child: Icon(Icons.broken_image_rounded, size: 28)),
                    ),
                  ),
                  // Time elapsed overlay
                  if (message.imageGenDurationMs != null &&
                      message.imageGenDurationMs! > 0)
                    Positioned(
                      bottom: 10,
                      right: 10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 5),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.7),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                              color: Colors.white.withValues(alpha: 0.2),
                              width: 0.5),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.2),
                              blurRadius: 4,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.timer_outlined,
                                size: 10, color: Colors.white),
                            const SizedBox(width: 4),
                            Text(
                              _formatGenTime(message.imageGenDurationMs!),
                              style: GoogleFonts.inter(
                                  fontSize: 10,
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Phase 5 — a plan or step-progress line as a card, not raw text.
///
/// Plan card: header + numbered steps. Step card: one compact status
/// row (done ✓ / failed ✗ / retrying ↻) with the step text.
class _AgentCard extends StatelessWidget {
  final AgentCardData data;
  final bool isDark;

  const _AgentCard({required this.data, required this.isDark});

  @override
  Widget build(BuildContext context) {
    if (data.kind == AgentCardKind.plan) return _planCard(context);
    return _stepRow(context);
  }

  Widget _planCard(BuildContext context) {
    final steps = data.steps;
    final t = AppTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: t.accentSoft,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(Icons.list_alt_rounded, size: 16, color: t.accent),
            ),
            SizedBox(width: 10),
            Text(
              'ui_plan'.loc,
              style: GoogleFonts.inter(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '${steps.length} ${steps.length == 1 ? 'step' : 'steps'}',
              style: GoogleFonts.inter(
                fontSize: 12.5,
                color: Theme.of(context).hintColor,
              ),
            ),
          ]),
          const SizedBox(height: 10),
          for (var i = 0; i < steps.length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 18,
                    child: Text(
                      '${i + 1}.',
                      style: GoogleFonts.inter(
                        fontSize: 13.5,
                        color: Theme.of(context).hintColor,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      steps[i],
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                        fontSize: 13.5,
                        height: 1.4,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _stepRow(BuildContext context) {
    final (icon, color, label) = switch (data.kind) {
      AgentCardKind.stepDone => (
          Icons.check_rounded,
          const Color(0xFF2F8F5B),
          'Step ${data.stepIndex} done',
        ),
      AgentCardKind.stepFailed => (
          Icons.close_rounded,
          const Color(0xFFC93A2E),
          'Step ${data.stepIndex} failed',
        ),
      AgentCardKind.stepRetry => (
          Icons.refresh_rounded,
          const Color(0xFF3FA37A),
          'Step ${data.stepIndex} failed — retrying',
        ),
      AgentCardKind.plan => (
          Icons.list_alt_rounded,
          AppTokens.of(context).accent,
          'Plan',
        ),
    };
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: RichText(
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            text: TextSpan(
              style: GoogleFonts.inter(
                fontSize: 13.5,
                height: 1.4,
                color: Theme.of(context).colorScheme.onSurface,
              ),
              children: [
                TextSpan(
                  text: '$label: ',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                TextSpan(text: data.stepText ?? ''),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _CopyButton extends StatefulWidget {
  final String text;
  final Color color;
  const _CopyButton({required this.text, required this.color});

  @override
  State<_CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<_CopyButton> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    Haptics.lightImpact();
    if (!mounted) return;
    setState(() => _copied = true);
    await Future.delayed(const Duration(milliseconds: 1400));
    if (mounted) setState(() => _copied = false);
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Copy',
      child: InkResponse(
        onTap: _copy,
        radius: 18,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 150),
            child: Icon(
              _copied ? Icons.check_rounded : Icons.content_copy_rounded,
              key: ValueKey(_copied),
              size: 16,
              color: widget.color,
            ),
          ),
        ),
      ),
    );
  }
}

/// Source badge under an assistant reply: who answered — local
/// model, cloud provider + model (explicit after a fallback), or
/// opencode. Soft Calm pill: accent-soft for cloud, fill for local.
class _SourceBadge extends StatelessWidget {
  final ChatMessage message;
  const _SourceBadge({required this.message});

  @override
  Widget build(BuildContext context) {
    final t = AppTokens.of(context);
    final isCloud = message.sourceKind == 'cloud';
    final icon = switch (message.sourceKind) {
      'cloud' => Icons.cloud_outlined,
      'opencode' => Icons.terminal_rounded,
      _ => Icons.smartphone_rounded,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: isCloud ? t.accentSoft : t.fill,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 11, color: isCloud ? t.accent : t.muted),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            message.sourceLabel ?? '',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.inter(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: isCloud ? t.accent : t.muted,
            ),
          ),
        ),
      ]),
    );
  }
}
