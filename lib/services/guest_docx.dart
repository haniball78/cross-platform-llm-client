import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// A minimal valid .docx writer (pure Dart, no native code).
///
/// A .docx is a ZIP with three entries: the content-types manifest,
/// the package relationship, and the Word document itself. Word (and
/// LibreOffice, Google Docs, WPS) open this without repair prompts —
/// the structure is the same minimal shape every "hello world" docx
/// generator uses. Opening it in real Word is device work, not
/// unit-testable; the unit tests prove the ZIP entries exist and
/// document.xml is well-formed XML with the paragraphs in it.
class GuestDocx {
  /// Same per-call cap as guestWrite (100 KB).
  static const maxBytes = 100 * 1024;

  static const _contentTypes = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>''';

  static const _rels = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>''';

  static String _escape(String text) => text
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  static String _documentXml({
    required String title,
    required List<String> paragraphs,
  }) {
    final buffer = StringBuffer(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
      '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
      '<w:body>',
    );
    if (title.trim().isNotEmpty) {
      buffer.write(
        '<w:p><w:r><w:rPr><w:b/><w:sz w:val="28"/></w:rPr>'
        '<w:t>${_escape(title.trim())}</w:t></w:r></w:p>',
      );
    }
    for (final paragraph in paragraphs) {
      // A paragraph with line breaks becomes one Word paragraph per
      // line; an empty paragraph stays an empty <w:p/>.
      final lines = paragraph.split('\n');
      for (final line in lines) {
        if (line.trim().isEmpty) {
          buffer.write('<w:p/>');
        } else {
          buffer.write(
            '<w:p><w:r><w:t xml:space="preserve">'
            '${_escape(line)}</w:t></w:r></w:p>',
          );
        }
      }
    }
    buffer.write('</w:body></w:document>');
    return buffer.toString();
  }

  /// Builds the .docx bytes for [title] + [paragraphs]. Never throws
  /// for empty input — a document with no text is still a valid docx.
  static Uint8List buildDocxBytes({
    required String title,
    required List<String> paragraphs,
  }) {
    final archive = Archive();
    void add(String name, String content) {
      final bytes = utf8.encode(content);
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    }

    add('[Content_Types].xml', _contentTypes);
    add('_rels/.rels', _rels);
    add('word/document.xml',
        _documentXml(title: title, paragraphs: paragraphs));
    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded);
  }
}
