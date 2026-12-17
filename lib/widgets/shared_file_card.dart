import 'package:flutter/material.dart';
import '../core/l10n.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:share_plus/share_plus.dart';

import '../utils/file_marker.dart';

/// A file the agent shared into the phone's Downloads/PrivateLM
/// folder, rendered under the agent message that produced it.
///
/// Shows the name, size, the Downloads path (so the user can open it
/// from the file manager), a short text preview for .md/.txt files,
/// and a Share button. Sharing uses the MediaStore content URI the
/// share produced (the receiving app can read it); when there is no
/// URI it falls back to sharing the file path, and when even that
/// fails it points the user at the path instead of failing silently.
class SharedFileCard extends StatelessWidget {
  final SharedFileInfo file;

  const SharedFileCard({super.key, required this.file});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final color = isDark
        ? Colors.white.withValues(alpha: 0.8)
        : Colors.black.withValues(alpha: 0.7);
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1B211D) : const Color(0xFFFFFFFF),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.07)
                : Colors.black.withValues(alpha: 0.06),
            width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.08)
                        : Colors.black.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(_iconFor(file.name), color: color, size: 18),
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      file.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                        fontSize: 13,
                        color: Theme.of(context).colorScheme.onSurface,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      formatFileSize(file.size),
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        color: Theme.of(context).hintColor,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SelectableText(
            file.path,
            style: GoogleFonts.inter(
              fontSize: 11.5,
              color: Theme.of(context).hintColor,
              height: 1.4,
            ),
          ),
          if (file.preview.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              file.preview,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.inter(
                fontSize: 13,
                color: Theme.of(context).colorScheme.onSurface,
                height: 1.45,
              ),
            ),
          ],
          SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => _share(context),
              icon: Icon(Icons.share_outlined, size: 16),
              label: Text('ui_share'.loc),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _share(BuildContext context) async {
    if (file.uri.isNotEmpty) {
      try {
        await Share.shareUri(Uri.parse(file.uri));
        return;
      } catch (_) {
        // Fall through to the path share below.
      }
    }
    try {
      await Share.shareXFiles([XFile(file.path)], text: file.name);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Open it in your file manager: ${file.path}'),
          ),
        );
      }
    }
  }

  IconData _iconFor(String name) {
    final ext = name.split('.').last.toLowerCase();
    switch (ext) {
      case 'png':
      case 'jpg':
      case 'jpeg':
      case 'webp':
      case 'gif':
      case 'heic':
        return Icons.image_outlined;
      case 'pdf':
        return Icons.picture_as_pdf_outlined;
      case 'mp3':
      case 'm4a':
      case 'wav':
      case 'aac':
      case 'ogg':
      case 'flac':
        return Icons.graphic_eq_rounded;
      case 'docx':
      case 'doc':
        return Icons.article_outlined;
      case 'txt':
      case 'md':
      case 'json':
      case 'csv':
      case 'log':
      case 'yaml':
      case 'yml':
      case 'xml':
        return Icons.description_outlined;
      default:
        return Icons.insert_drive_file_outlined;
    }
  }
}
