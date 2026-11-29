/// Pure-Dart helpers for the extra guest tools (guestDownload,
/// guestSearch). No MethodChannels here — the command strings are built
/// for the guest bash session and the results are parsed from the
/// "exit=<code>\n<output>" text GuestSession.execute returns, so all of
/// it can be unit-tested.
library;

import 'guest_paths.dart';

/// Single-quote a string for the guest bash, escaping embedded quotes.
String shellQuote(String value) =>
    "'${value.replaceAll("'", "'\"'\"'")}'";

/// Argument handling for the guestDownload tool.
class GuestDownloadArgs {
  /// Max download size: 100 MB.
  static const int maxBytes = 100 * 1024 * 1024;

  /// Curl's own wall-clock cap for one download: 60 s.
  static const int curlTimeoutSeconds = 60;

  /// Validates [url] and [path]; returns an error string, or null when
  /// both are fine. [path] must be writable inside the guest.
  static String? validate(String url, String path) {
    final cleanUrl = url.trim();
    if (cleanUrl.isEmpty) return 'url is required';
    final uri = Uri.tryParse(cleanUrl);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      return 'url must start with http:// or https://';
    }
    final normalized = GuestPaths.normalize(path);
    if (normalized.isEmpty) return 'path escapes the guest ($path)';
    if (!GuestPaths.isWriteAllowed(normalized)) {
      return 'writes are only allowed under /home/agent, /phone, '
          '/sdcard or /shared ($path)';
    }
    return null;
  }

  /// Builds the guest bash command. Downloads with curl (follows
  /// redirects, fails on HTTP errors), enforces the 100 MB cap on the
  /// real file size, then prints the sha256 and a SIZE: line.
  /// [normalizedPath] must already be normalized.
  static String buildCommand(String url, String normalizedPath) {
    final p = shellQuote(normalizedPath);
    final u = shellQuote(url.trim());
    return "curl -L --fail --max-time $curlTimeoutSeconds "
        "--max-filesize $maxBytes -o $p $u; c=\$?; "
        "if [ \$c -ne 0 ]; then rm -f $p; exit \$c; fi; "
        "sz=\$(stat -c %s $p); "
        "if [ \"\$sz\" -gt $maxBytes ]; then rm -f $p; echo OVER_LIMIT; "
        "exit 3; fi; "
        "sha256sum $p; echo SIZE:\$sz";
  }

  /// Parses the guestShell result for [normalizedPath] into the line
  /// shown to the model.
  static String parseResult(String result, String normalizedPath) {
    final lines = result.split('\n');
    final first = lines.isEmpty ? '' : lines.first.trim();
    final exitCode =
        int.tryParse(first.replaceFirst('exit=', '')) ?? -1;
    final body = lines.length > 1 ? lines.sublist(1).join('\n') : '';
    if (body.contains('OVER_LIMIT')) {
      return 'guestDownload failed: file is over the 100 MB limit';
    }
    if (exitCode != 0) {
      return 'guestDownload failed: download error (exit $exitCode) — '
          'check the URL and network';
    }
    var size = -1;
    var sha = '';
    for (final line in body.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.startsWith('SIZE:')) {
        size = int.tryParse(trimmed.substring(5)) ?? -1;
      } else if (trimmed.length >= 64 &&
          RegExp(r'^[0-9a-f]{64}').hasMatch(trimmed)) {
        sha = trimmed.substring(0, 16);
      }
    }
    if (size < 0 || sha.isEmpty) {
      return 'guestDownload failed: could not verify the download';
    }
    return 'Downloaded $normalizedPath ($size bytes, sha256 $sha…)';
  }
}

/// Argument handling for the guestSearch tool.
class GuestSearchArgs {
  /// Max matching lines returned.
  static const int maxLines = 20;

  /// Max characters per matching line.
  static const int maxLineLength = 200;

  /// Validates [query] and [path]; returns an error string, or null
  /// when both are fine. Reads may use any guest path.
  static String? validate(String query, String path) {
    if (query.trim().isEmpty) return 'query is required';
    if (query.trim().length > maxLineLength) {
      return 'query is too long (max $maxLineLength characters)';
    }
    if (GuestPaths.normalize(path).isEmpty) {
      return 'path escapes the guest ($path)';
    }
    return null;
  }

  /// Builds the guest bash command: case-insensitive recursive grep,
  /// at most [maxLines] lines, each cut to [maxLineLength] chars.
  /// [normalizedPath] must already be normalized.
  static String buildCommand(String query, String normalizedPath) {
    return 'grep -r -i -n --binary-files=without-match -- '
        '${shellQuote(query.trim())} ${shellQuote(normalizedPath)} '
        '2>/dev/null | head -n $maxLines | cut -c1-$maxLineLength';
  }

  /// Formats grep output for the model: at most [maxLines] lines,
  /// each truncated to [maxLineLength] chars, or a no-matches line.
  static String formatResults(String output, String normalizedPath) {
    final lines = output
        .split('\n')
        .map((l) => l.trimRight())
        .where((l) => l.isNotEmpty)
        .take(maxLines)
        .map((l) =>
            l.length > maxLineLength ? l.substring(0, maxLineLength) : l)
        .toList();
    if (lines.isEmpty) return 'no matches for the query in $normalizedPath';
    return lines.join('\n');
  }
}
