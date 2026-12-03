import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/utils/base64_lenient.dart';

/// base64DecodeLenient must accept the wrapped base64 that Dart's
/// strict base64Decode rejects — live proof 2026-12-03: Android's
/// Base64.DEFAULT inserts '\n' every 76 chars, and guestRead on a
/// .docx failed with "the phone returned unreadable data".
void main() {
  const plain = 'Hello, world! This is a base64 leniency check.';
  late String flat;

  setUp(() {
    flat = base64Encode(utf8.encode(plain));
  });

  String wrap(String s, int width) {
    final out = StringBuffer();
    for (var i = 0; i < s.length; i += width) {
      final end = (i + width < s.length) ? i + width : s.length;
      out.write(s.substring(i, end));
      out.write('\n');
    }
    return out.toString();
  }

  test('clean base64 decodes unchanged', () {
    expect(utf8.decode(base64DecodeLenient(flat)), plain);
  });

  test('Android-DEFAULT wrapping (newline every 76 chars + trailing '
      'newline) decodes', () {
    expect(utf8.decode(base64DecodeLenient(wrap(flat, 76))), plain);
  });

  test('mixed whitespace (CRLF, spaces, tabs) decodes', () {
    final messy = wrap(flat, 20).replaceAll('\n', '\r\n  \t');
    expect(utf8.decode(base64DecodeLenient(messy)), plain);
  });

  test('invalid base64 still throws', () {
    expect(() => base64DecodeLenient('!!!not-base64!!!'),
        throwsFormatException);
  });
}
