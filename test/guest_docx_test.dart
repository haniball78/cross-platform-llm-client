import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/guest_docx.dart';

/// Minimal XML well-formedness check: tags balance, self-closing
/// tags do not push, processing instructions are skipped. Attributes
/// are double-quoted only (the generator never emits anything else).
bool isWellFormedXml(String xml) {
  final withoutPi = xml.replaceAll(RegExp(r'<\?[^?]*\?>'), '');
  final tagPattern = RegExp(
      r'<(/?)([A-Za-z_][\w.:-]*)((?:\s+[\w:.]+="[^"]*")*)\s*(/?)>');
  final stack = <String>[];
  var pos = 0;
  for (final m in tagPattern.allMatches(withoutPi)) {
    // Text between tags must not contain a bare '<'.
    if (withoutPi.substring(pos, m.start).contains('<')) return false;
    pos = m.end;
    final closing = m.group(1) == '/';
    final name = m.group(2)!;
    final selfClosing = m.group(4) == '/';
    if (closing) {
      if (stack.isEmpty || stack.removeLast() != name) return false;
    } else if (!selfClosing) {
      stack.add(name);
    }
  }
  if (withoutPi.substring(pos).contains('<')) return false;
  return stack.isEmpty;
}

void main() {
  group('GuestDocx.buildDocxBytes', () {
    test('produces the three docx entries', () {
      final bytes = GuestDocx.buildDocxBytes(
        title: 'Report',
        paragraphs: ['Hello world', 'Second paragraph'],
      );
      final archive = ZipDecoder().decodeBytes(bytes);
      final names = archive.files.map((f) => f.name).toList();
      expect(names, contains('[Content_Types].xml'));
      expect(names, contains('_rels/.rels'));
      expect(names, contains('word/document.xml'));
    });

    test('document.xml is well-formed and carries title + paragraphs', () {
      final bytes = GuestDocx.buildDocxBytes(
        title: 'My Title',
        paragraphs: ['First para', 'Second para'],
      );
      final archive = ZipDecoder().decodeBytes(bytes);
      final doc = archive.files
          .firstWhere((f) => f.name == 'word/document.xml');
      final xml = utf8.decode(doc.content as List<int>);
      expect(isWellFormedXml(xml), isTrue);
      expect(xml, contains('My Title'));
      expect(xml, contains('First para'));
      expect(xml, contains('Second para'));
    });

    test('special characters are XML-escaped, not broken tags', () {
      final bytes = GuestDocx.buildDocxBytes(
        title: 'A & B <test>',
        paragraphs: ['5 < 6 & 7 > 3 "quoted"'],
      );
      final archive = ZipDecoder().decodeBytes(bytes);
      final doc = archive.files
          .firstWhere((f) => f.name == 'word/document.xml');
      final xml = utf8.decode(doc.content as List<int>);
      expect(isWellFormedXml(xml), isTrue);
      expect(xml, contains('A &amp; B &lt;test&gt;'));
      expect(xml, contains('5 &lt; 6 &amp; 7 &gt; 3 &quot;quoted&quot;'));
      expect(xml, isNot(contains('<test>')));
    });

    test('empty title and paragraphs still make a valid docx', () {
      final bytes = GuestDocx.buildDocxBytes(title: '', paragraphs: []);
      final archive = ZipDecoder().decodeBytes(bytes);
      expect(archive.files.length, 3);
      final doc = archive.files
          .firstWhere((f) => f.name == 'word/document.xml');
      expect(isWellFormedXml(utf8.decode(doc.content as List<int>)),
          isTrue);
    });

    test('multi-line paragraphs become separate Word paragraphs', () {
      final bytes = GuestDocx.buildDocxBytes(
        title: '',
        paragraphs: ['line one\nline two'],
      );
      final archive = ZipDecoder().decodeBytes(bytes);
      final doc = archive.files
          .firstWhere((f) => f.name == 'word/document.xml');
      final xml = utf8.decode(doc.content as List<int>);
      expect('<w:p><w:r><w:t xml:space="preserve">line one</w:t></w:r></w:p>'
          .allMatches(xml)
          .length, 1);
      expect(xml, contains('line two'));
    });
  });
}
