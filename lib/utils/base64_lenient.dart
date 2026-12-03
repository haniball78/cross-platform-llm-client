import 'dart:convert';
import 'dart:typed_data';

/// Decodes base64 that may contain whitespace.
///
/// Dart's [base64Decode] throws [FormatException] on any whitespace,
/// but base64 in the wild is often wrapped: Android's
/// `Base64.encodeToString(bytes, Base64.DEFAULT)` inserts a newline
/// every 76 chars (live proof 2026-12-03: guestRead on a .docx failed
/// with "the phone returned unreadable data" for exactly this reason),
/// MIME bodies wrap the same way, and data URLs from other tools can
/// carry stray whitespace too. Stripping whitespace first makes the
/// decode accept all of those while changing nothing for clean input.
Uint8List base64DecodeLenient(String encoded) =>
    base64Decode(encoded.replaceAll(RegExp(r'\s'), ''));
