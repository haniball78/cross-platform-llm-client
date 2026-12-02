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

  /// Extracts the readable text of a .docx file, or null when [bytes]
  /// are not a valid .docx or hold no readable text.
  ///
  /// A .docx is a ZIP: the words live in word/document.xml as
  /// `<w:t>` runs inside `<w:p>` paragraphs. The text is returned
  /// one line per paragraph (empty paragraphs stay empty lines), with
  /// XML entities unescaped. Tabs and line-breaks inside a run are
  /// dropped — the words are what the reader needs.
  ///
  /// Returns null — never a binary dump — when the archive cannot be
  /// read, document.xml is missing, or it holds no `<w:t>` runs: the
  /// caller reports that as a failed read instead of handing the
  /// model raw ZIP bytes (which it cannot use and which the loop
  /// would wrongly mark "done"). Never throws.
  static String? extractText(Uint8List bytes) {
    try {
      final archive = ZipDecoder().decodeBytes(bytes);
      ArchiveFile? doc;
      for (final file in archive.files) {
        if (file.name == 'word/document.xml') {
          doc = file;
          break;
        }
      }
      if (doc == null) return null;
      final xml = utf8.decode(doc.content as List<int>);
      final paragraphPattern =
          RegExp(r'<w:p(?:\s[^>]*)?>(.*?)</w:p>|<w:p\s*/>', dotAll: true);
      final runPattern = RegExp(r'<w:t[^>]*>([^<]*)</w:t>');
      final paragraphs = <String>[];
      for (final match in paragraphPattern.allMatches(xml)) {
        final inner = match.group(1);
        if (inner == null) {
          // Self-closing <w:p/> — an empty paragraph.
          paragraphs.add('');
          continue;
        }
        final text = runPattern
            .allMatches(inner)
            .map((m) => _unescape(m.group(1)!))
            .join();
        paragraphs.add(text);
      }
      // Drop trailing empty paragraphs (Word pads documents with
      // them); keep inner empties — they are real blank lines.
      while (paragraphs.isNotEmpty && paragraphs.last.trim().isEmpty) {
        paragraphs.removeLast();
      }
      final text = paragraphs.join('\n');
      if (text.trim().isEmpty) return null;
      return text;
    } catch (_) {
      return null;
    }
  }

  /// Single-pass XML unescape: named entities plus numeric
  /// character references (&#65; and &#x41;). One pass on purpose —
  /// `&amp;#65;` means the literal text "&#65;", not 'A'.
  static String _unescape(String text) {
    return text.replaceAllMapped(
      RegExp(r'&(amp|lt|gt|quot|apos|#\d+|#x[0-9A-Fa-f]+);'),
      (m) {
        final ref = m.group(1)!;
        switch (ref) {
          case 'amp':
            return '&';
          case 'lt':
            return '<';
          case 'gt':
            return '>';
          case 'quot':
            return '"';
          case 'apos':
            return "'";
          default:
            final code = ref.startsWith('#x')
                ? int.parse(ref.substring(2), radix: 16)
                : int.parse(ref.substring(1));
            return String.fromCharCode(code);
        }
      },
    );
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
