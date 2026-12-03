import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/utils/file_marker.dart';

void main() {
  group('formatFileMarker / parseFileMarkers', () {
    test('round-trips name, size, path, uri and preview', () {
      const marker = '[FILE:notes.md|480|/storage/emulated/0/Download/PrivateLM/notes.md|content://media/external/downloads/123|Hello world]';
      final files = parseFileMarkers('Shared notes.md\n$marker');
      expect(files.length, 1);
      expect(files.single.name, 'notes.md');
      expect(files.single.size, 480);
      expect(files.single.path,
          '/storage/emulated/0/Download/PrivateLM/notes.md');
      expect(files.single.uri, 'content://media/external/downloads/123');
      expect(files.single.preview, 'Hello world');
      expect(files.single.isText, isTrue);
    });

    test('format produces a marker parse reads back', () {
      final marker = formatFileMarker(
        name: 'report.docx',
        size: 1234,
        path: '/storage/emulated/0/Download/PrivateLM/report.docx',
        uri: 'content://media/external/downloads/9',
        preview: '',
      );
      final files = parseFileMarkers('done\n$marker\nbye');
      expect(files.length, 1);
      expect(files.single.name, 'report.docx');
      expect(files.single.size, 1234);
      expect(files.single.uri, 'content://media/external/downloads/9');
      expect(files.single.preview, '');
      expect(files.single.isText, isFalse);
    });

    test('a marker without uri or preview still parses', () {
      final files = parseFileMarkers('[FILE:a.txt|10|/sdcard/Download/a.txt||]');
      expect(files.length, 1);
      expect(files.single.uri, '');
      expect(files.single.preview, '');
    });

    test('duplicate markers for the same path render once', () {
      const marker =
          '[FILE:notes.md|480|/storage/emulated/0/Download/PrivateLM/notes.md||]';
      final files = parseFileMarkers('$marker\n$marker');
      expect(files.length, 1);
    });

    test('malformed markers are skipped, never thrown on', () {
      expect(parseFileMarkers('no marker here'), isEmpty);
      expect(parseFileMarkers('[FILE:]'), isEmpty);
      expect(parseFileMarkers('[FILE:only-name]'), isEmpty);
      expect(parseFileMarkers('[FILE:name|not-a-number|/x]'), isNotEmpty);
    });

    test('multiple markers come back in order', () {
      const text =
          '[FILE:a.md|1|/d/a.md||] middle [FILE:b.md|2|/d/b.md||preview]';
      final files = parseFileMarkers(text);
      expect(files.map((f) => f.name), ['a.md', 'b.md']);
      expect(files[1].preview, 'preview');
    });
  });

  group('collectChatFiles', () {
    test('collects markers from every message, newest first', () {
      final files = collectChatFiles([
        'here\n[FILE:a.md|1|/d/a.md||]',
        'and\n[FILE:b.md|2|/d/b.md||]',
      ]);
      expect(files.map((f) => f.name), ['b.md', 'a.md']);
    });

    test('a re-shared path keeps only its latest occurrence', () {
      final files = collectChatFiles([
        '[FILE:a.md|1|/d/a.md||old]',
        '[FILE:a.md|2|/d/a.md||new]',
      ]);
      expect(files.length, 1);
      expect(files.single.size, 2);
      expect(files.single.preview, 'new');
    });

    test('a later message wins even when an earlier one lists more files',
        () {
      final files = collectChatFiles([
        '[FILE:a.md|1|/d/a.md||] [FILE:b.md|2|/d/b.md||]',
        '[FILE:b.md|3|/d/b.md||re-shared]',
      ]);
      expect(files.map((f) => f.name), ['b.md', 'a.md']);
      expect(files.first.size, 3);
    });

    test('malformed markers are skipped', () {
      final files = collectChatFiles(
          ['[FILE:]', 'no markers here', '[FILE:a.md|1|/d/a.md||]']);
      expect(files.map((f) => f.name), ['a.md']);
    });

    test('empty input gives an empty list', () {
      expect(collectChatFiles([]), isEmpty);
      expect(collectChatFiles(['hello', '']), isEmpty);
    });
  });

  group('sanitizeFilePreview', () {
    test('collapses newlines and caps at 500 chars', () {
      final preview = sanitizeFilePreview('line one\nline two\nline three');
      expect(preview, 'line one line two line three');
      final long = sanitizeFilePreview('x' * 600);
      expect(long.length, 500);
      expect(long.endsWith('…'), isTrue);
    });

    test('brackets and pipes can never break the marker', () {
      final preview = sanitizeFilePreview('a [FILE:b|1|/x] c');
      expect(preview, isNot(contains('[')));
      expect(preview, isNot(contains(']')));
      expect(preview, isNot(contains('|')));
      // The sanitized preview inside a marker still parses as one file.
      final marker = formatFileMarker(
          name: 'n.md', size: 1, path: '/d/n.md', preview: preview);
      expect(parseFileMarkers(marker).single.preview, preview);
    });
  });

  group('stripFileMarkers', () {
    test('removes markers and collapses leftover blank lines', () {
      const text = 'Shared notes.md (480 B) → /d/notes.md\n'
          '[FILE:notes.md|480|/d/notes.md||preview]\n'
          'Done.';
      expect(stripFileMarkers(text),
          'Shared notes.md (480 B) → /d/notes.md\nDone.');
    });

    test('plain text without markers is unchanged', () {
      expect(stripFileMarkers('hello\nworld'), 'hello\nworld');
    });
  });

  group('formatFileSize', () {
    test('buckets match the attachment preview', () {
      expect(formatFileSize(480), '480 B');
      expect(formatFileSize(2048), '2 KB');
      expect(formatFileSize(3 * 1024 * 1024), '3 MB');
    });
  });
}
