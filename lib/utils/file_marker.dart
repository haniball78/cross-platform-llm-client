/// The `[FILE:…]` marker a guestShare result carries, and the parser
/// the chat bubble uses to render it as a file card.
///
/// One marker per shared file, on its own line, fields in a fixed
/// order separated by `|` — name, size in bytes, phone path, share
/// URI (empty when the phone could not give one), and a short text
/// preview (last, may be empty). Every field is sanitized so it
/// cannot contain `|` or a newline, and the preview cannot contain
/// `[` or `]` — so the first `]` after `[FILE:` always ends the
/// marker, and a marker round-trips through format → parse.
///
/// The marker lives in the tool-result text: the chat strips it from
/// the displayed message and renders a [SharedFileCard] instead. The
/// model sees it in its own history too, and the guestShare tool
/// description tells it the card is shown automatically, so it must
/// not paste the marker back into its answer.
library;

import 'dart:math' as math;

/// One file the agent shared into the phone's Downloads/PrivateLM.
class SharedFileInfo {
  final String name;
  final int size;
  final String path;
  final String uri;
  final String preview;

  const SharedFileInfo({
    required this.name,
    required this.size,
    required this.path,
    this.uri = '',
    this.preview = '',
  });

  /// True for the extensions whose preview text is shown on the card.
  bool get isText => isTextName(name);

  static bool isTextName(String name) {
    final ext = name.split('.').last.toLowerCase();
    return const {
      'txt',
      'md',
      'json',
      'csv',
      'log',
      'yaml',
      'yml',
      'xml',
      'dart',
      'kt',
      'java',
      'js',
      'ts',
      'py',
    }.contains(ext);
  }
}

/// Human size, same buckets as the attachment preview.
String formatFileSize(int bytes) {
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).round()} MB';
  }
  if (bytes >= 1024) return '${(bytes / 1024).round()} KB';
  return '$bytes B';
}

/// One field of a marker: no `|`, no newline, no bracket — so the
/// marker can always be split and terminated unambiguously.
String _sanitizeField(String value) => value
    .replaceAll('|', '/')
    .replaceAll('\n', ' ')
    .replaceAll('\r', ' ')
    .trim();

/// Preview text for the marker: one line, at most [maxChars],
/// brackets neutralized so it can never close (or open) a marker.
String sanitizeFilePreview(String text, {int maxChars = 500}) {
  var clean = text
      .replaceAll('[', '(')
      .replaceAll(']', ')')
      .replaceAll('|', '/')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (clean.length > maxChars) {
    clean = '${clean.substring(0, math.max(0, maxChars - 1))}…';
  }
  return clean;
}

/// Builds the marker line for one shared file.
String formatFileMarker({
  required String name,
  required int size,
  required String path,
  String uri = '',
  String preview = '',
}) {
  final fields = [
    _sanitizeField(name),
    '$size',
    _sanitizeField(path),
    _sanitizeField(uri),
    sanitizeFilePreview(preview),
  ];
  return '[FILE:${fields.join('|')}]';
}

final _markerPattern = RegExp(r'\[FILE:([^\]]*)\]');

/// All file markers in [text], in order, de-duplicated by path
/// (the model may echo a marker — the card must not render twice).
/// Malformed markers are skipped, never thrown on.
List<SharedFileInfo> parseFileMarkers(String text) {
  final seen = <String>{};
  final out = <SharedFileInfo>[];
  for (final match in _markerPattern.allMatches(text)) {
    final parts = match.group(1)!.split('|');
    if (parts.length < 3) continue;
    final name = parts[0].trim();
    final size = int.tryParse(parts[1].trim()) ?? 0;
    final path = parts[2].trim();
    if (name.isEmpty || path.isEmpty) continue;
    if (!seen.add(path)) continue;
    out.add(SharedFileInfo(
      name: name,
      size: size,
      path: path,
      uri: parts.length > 3 ? parts[3].trim() : '',
      preview: parts.length > 4 ? parts.sublist(4).join('|').trim() : '',
    ));
  }
  return out;
}

/// Every file shared anywhere in a chat, newest first.
///
/// [contents] is the chat's message contents in order, oldest first.
/// Markers are collected from every message; a path shared twice
/// keeps only its LATEST occurrence (the re-share may carry a new
/// size, URI or preview), and the list is ordered newest first so
/// the most recently shared file is on top. Malformed markers are
/// skipped by [parseFileMarkers], never thrown on.
List<SharedFileInfo> collectChatFiles(List<String> contents) {
  final seen = <String>{};
  final out = <SharedFileInfo>[];
  for (var i = contents.length - 1; i >= 0; i--) {
    final files = parseFileMarkers(contents[i]);
    for (var j = files.length - 1; j >= 0; j--) {
      if (seen.add(files[j].path)) out.add(files[j]);
    }
  }
  return out;
}

/// [text] with every marker removed. A line that held only a marker
/// vanishes entirely; a line with text keeps its text; genuinely
/// blank lines survive (at most one in a row), so plain-text
/// rendering never shows marker residue or a gap where the card is.
String stripFileMarkers(String text) {
  final out = <String>[];
  var blank = false;
  for (final line in text.split('\n')) {
    final cleaned = line.replaceAll(_markerPattern, '');
    if (cleaned.trim().isEmpty) {
      if (line.trim().isEmpty) {
        if (!blank) out.add('');
        blank = true;
      }
      continue;
    }
    out.add(cleaned);
    blank = false;
  }
  while (out.isNotEmpty && out.first.trim().isEmpty) {
    out.removeAt(0);
  }
  while (out.isNotEmpty && out.last.trim().isEmpty) {
    out.removeLast();
  }
  return out.join('\n');
}
