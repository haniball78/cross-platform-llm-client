import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// Built-in web search + page fetch for the agent tools `webSearch`
/// and `webFetch`.
///
/// Why this exists (device-proven 2026-12-12): research used to be
/// assembled by the model from the guest browser + a DuckDuckGo
/// results page. That dead-ended three ways at once — a small model
/// picked `guestSearch` (file grep) by name, DuckDuckGo bot-blocked
/// the guest Chromium, and a fresh user without Chromium installed
/// had no search tool at all. These two tools run in the app
/// process over plain HTTPS, so they work on a fresh install with
/// no guest, no Chromium, and no toggles: the only prerequisites
/// are network and a loaded model. The guest browser remains the
/// route for JavaScript/login/interactive pages.
///
/// Search tries Bing first (its HTML results page answered 3/3
/// probe queries with parseable results and no challenge) and
/// falls back to DuckDuckGo's HTML endpoint when Bing challenges,
/// errors, or parses to nothing (DDG intermittently serves a bot
/// challenge even to plain HTTP clients — that is detected, never
/// reported as "no results").
///
/// Pure parsing is separated from fetching so it is unit-testable
/// on fixtures; the fetch functions take an injectable [http.Client]
/// for tests.
class WebSearchResult {
  final String title;
  final String url;
  final String snippet;

  const WebSearchResult({
    required this.title,
    required this.url,
    required this.snippet,
  });
}

class WebSearch {
  WebSearch._();

  static const String userAgent =
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  static const int maxResults = 8;
  static const int maxSnippetChars = 220;
  static const int maxFetchChars = 8000;
  static const int maxFetchBytes = 2 * 1024 * 1024;
  static const Duration fetchTimeout = Duration(seconds: 20);

  static Uri bingUri(String query) =>
      Uri.https('www.bing.com', '/search', {'q': query});

  static Uri duckDuckGoUri(String query) =>
      Uri.https('html.duckduckgo.com', '/html/', {'q': query});

  /// True when [body] (or a non-200 [statusCode]) is a bot
  /// challenge / captcha page rather than real results.
  static bool looksChallenged(int statusCode, String body) {
    if (statusCode == 202 || statusCode == 429 || statusCode == 403) {
      return true;
    }
    final lower = body.toLowerCase();
    return lower.contains('bots use duckduckgo') ||
        lower.contains('select all squares containing') ||
        lower.contains('anomaly') && lower.contains('duckduckgo') ||
        lower.contains('<title>captcha</title>') ||
        lower.contains('verify you are human');
  }

  static String _clean(String html) {
    var text = html.replaceAll(RegExp(r'<[^>]+>'), ' ');
    text = text
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&nbsp;', ' ');
    text = text.replaceAllMapped(
      RegExp(r'&#(\d+);'),
      (m) => String.fromCharCode(int.tryParse(m.group(1)!) ?? 32),
    );
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String _cap(String text, int max) =>
      text.length <= max ? text : '${text.substring(0, max)}…';

  /// Unwraps a Bing `/ck/a?…&u=a1<base64url>` redirect href to the
  /// real result URL. Returns [href] unchanged when it is not a
  /// Bing redirect or does not decode.
  static String unwrapBingUrl(String href) {
    final uri = Uri.tryParse(href.replaceAll('&amp;', '&'));
    if (uri == null) return href;
    final u = uri.queryParameters['u'];
    if (u == null || !u.startsWith('a1') || u.length <= 2) return href;
    try {
      var b64 = u.substring(2).replaceAll('-', '+').replaceAll('_', '/');
      while (b64.length % 4 != 0) {
        b64 += '=';
      }
      final decoded = utf8.decode(base64.decode(b64));
      if (decoded.startsWith('http://') || decoded.startsWith('https://')) {
        return decoded;
      }
    } catch (_) {
      // Not a decodable redirect — keep the original href.
    }
    return href;
  }

  /// Unwraps a DuckDuckGo `//duckduckgo.com/l/?uddg=<urlenc>`
  /// redirect href to the real result URL.
  static String unwrapDuckDuckGoUrl(String href) {
    var fixed = href.replaceAll('&amp;', '&');
    if (fixed.startsWith('//')) fixed = 'https:$fixed';
    final uri = Uri.tryParse(fixed);
    final uddg = uri?.queryParameters['uddg'];
    if (uddg != null && uddg.isNotEmpty) return uddg;
    return fixed;
  }

  /// Parses a Bing results page (`li.b_algo` blocks).
  static List<WebSearchResult> parseBing(String html) {
    final results = <WebSearchResult>[];
    final blockRe = RegExp(
      r'<li class="b_algo".*?</li>',
      dotAll: true,
      caseSensitive: false,
    );
    final linkRe = RegExp(
      r'<h2[^>]*>\s*<a[^>]+href="([^"]+)"[^>]*>(.*?)</a>',
      dotAll: true,
      caseSensitive: false,
    );
    final snippetRe = RegExp(
      r'<p[^>]*>(.*?)</p>',
      dotAll: true,
      caseSensitive: false,
    );
    for (final block in blockRe.allMatches(html)) {
      final text = block.group(0)!;
      final link = linkRe.firstMatch(text);
      if (link == null) continue;
      final title = _clean(link.group(2)!);
      final url = unwrapBingUrl(link.group(1)!);
      if (title.isEmpty || !url.startsWith('http')) continue;
      final snippet = snippetRe.firstMatch(text);
      results.add(WebSearchResult(
        title: title,
        url: url,
        snippet: _cap(
          snippet == null ? '' : _clean(snippet.group(1)!),
          maxSnippetChars,
        ),
      ));
      if (results.length >= maxResults) break;
    }
    return results;
  }

  /// Parses a DuckDuckGo HTML results page (`a.result__a` links
  /// with `a.result__snippet` snippets, in document order).
  static List<WebSearchResult> parseDuckDuckGo(String html) {
    final results = <WebSearchResult>[];
    final linkRe = RegExp(
      r'<a[^>]+class="[^"]*result__a[^"]*"[^>]+href="([^"]+)"[^>]*>(.*?)</a>',
      dotAll: true,
      caseSensitive: false,
    );
    final snippetRe = RegExp(
      r'class="[^"]*result__snippet[^"]*"[^>]*>(.*?)</a>',
      dotAll: true,
      caseSensitive: false,
    );
    final snippets = snippetRe
        .allMatches(html)
        .map((m) => _cap(_clean(m.group(1)!), maxSnippetChars))
        .toList();
    var i = 0;
    for (final link in linkRe.allMatches(html)) {
      final title = _clean(link.group(2)!);
      final url = unwrapDuckDuckGoUrl(link.group(1)!);
      if (title.isEmpty || !url.startsWith('http')) continue;
      results.add(WebSearchResult(
        title: title,
        url: url,
        snippet: i < snippets.length ? snippets[i] : '',
      ));
      i++;
      if (results.length >= maxResults) break;
    }
    return results;
  }

  /// True when [uri] points at this phone / the local network.
  /// webFetch must never become a LAN scanner: only public
  /// http(s) pages are fetchable.
  static bool isPrivateHost(Uri uri) {
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return true;
    if (host == 'localhost' || host.endsWith('.local')) return true;
    final v4 = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$')
        .firstMatch(host);
    if (v4 != null) {
      final a = int.parse(v4.group(1)!);
      final b = int.parse(v4.group(2)!);
      if (a == 10 || a == 127 || a == 0) return true;
      if (a == 192 && b == 168) return true;
      if (a == 172 && b >= 16 && b <= 31) return true;
      if (a == 169 && b == 254) return true;
      if (a == 100 && b >= 64 && b <= 127) return true; // CGNAT/Tailscale
      return false;
    }
    if (host.contains(':')) {
      // IPv6 literal: loopback, link-local, unique-local.
      return host == '::1' ||
          host.startsWith('fe8') ||
          host.startsWith('fe9') ||
          host.startsWith('fea') ||
          host.startsWith('feb') ||
          host.startsWith('fc') ||
          host.startsWith('fd');
    }
    return false;
  }

  /// Strips a fetched HTML page to readable text (script/style
  /// removed first), capped at [maxFetchChars].
  static String htmlToText(String html) {
    var text = html.replaceAll(
      RegExp(r'<(script|style|noscript)[^>]*>.*?</\1>',
          dotAll: true, caseSensitive: false),
      ' ',
    );
    text = text.replaceAll(
      RegExp(r'</(p|div|li|h[1-6]|tr|section|article)>', caseSensitive: false),
      '\n',
    );
    text = text.replaceAll(RegExp(r'<br[^>]*>', caseSensitive: false), '\n');
    final lines =
        text.split('\n').map(_clean).where((line) => line.isNotEmpty).toList();
    return _cap(lines.join('\n'), maxFetchChars);
  }

  static Map<String, String> get _headers => {
        'User-Agent': userAgent,
        'Accept-Language': 'en-US,en;q=0.9,ar;q=0.8',
        'Accept': 'text/html,application/xhtml+xml',
      };

  /// Runs a web search and returns the result string for the
  /// model: a numbered title/URL/snippet list, or an honest
  /// failure line (never a fake "no results" for a bot block).
  static Future<String> search(
    String query, {
    http.Client? client,
  }) async {
    final q = query.trim();
    if (q.isEmpty) return 'webSearch failed: query is required';
    final own = client == null;
    final c = client ?? http.Client();
    try {
      final attempts = <(String, Uri, List<WebSearchResult> Function(String))>[
        ('Bing', bingUri(q), parseBing),
        ('DuckDuckGo', duckDuckGoUri(q), parseDuckDuckGo),
      ];
      final failures = <String>[];
      for (final (name, uri, parse) in attempts) {
        try {
          final response =
              await c.get(uri, headers: _headers).timeout(fetchTimeout);
          final body = utf8.decode(response.bodyBytes, allowMalformed: true);
          if (looksChallenged(response.statusCode, body)) {
            failures.add('$name bot-blocked the request');
            continue;
          }
          if (response.statusCode != 200) {
            failures.add('$name answered HTTP ${response.statusCode}');
            continue;
          }
          final results = parse(body);
          if (results.isEmpty) {
            failures.add('$name returned no parseable results');
            continue;
          }
          final buffer =
              StringBuffer('Web search results for "$q" (via $name). '
                  'Open the best result with webFetch before answering — '
                  'a snippet alone is not evidence:\n');
          for (var i = 0; i < results.length; i++) {
            final r = results[i];
            buffer.writeln('${i + 1}. ${r.title}');
            buffer.writeln('   ${r.url}');
            if (r.snippet.isNotEmpty) buffer.writeln('   ${r.snippet}');
          }
          return buffer.toString().trim();
        } catch (e) {
          failures.add('$name unreachable ($e)');
        }
      }
      return 'webSearch failed: ${failures.join('; ')}. '
          'Check the internet connection and try again.';
    } finally {
      if (own) c.close();
    }
  }

  /// Fetches one public web page and returns its readable text,
  /// or an honest failure line. Private/LAN hosts are refused.
  static Future<String> fetch(
    String url, {
    http.Client? client,
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return 'webFetch failed: only http(s) URLs can be fetched';
    }
    if (isPrivateHost(uri)) {
      return 'webFetch failed: refusing to fetch a local/private '
          'address (${uri.host}) — only public web pages';
    }
    final own = client == null;
    final c = client ?? http.Client();
    try {
      final response =
          await c.get(uri, headers: _headers).timeout(fetchTimeout);
      if (response.statusCode != 200) {
        return 'webFetch failed: HTTP ${response.statusCode} for $url';
      }
      if (response.bodyBytes.length > maxFetchBytes) {
        return 'webFetch failed: page is too large '
            '(${response.bodyBytes.length} bytes) for $url';
      }
      final body = utf8.decode(response.bodyBytes, allowMalformed: true);
      final text = htmlToText(body);
      if (text.isEmpty) {
        return 'webFetch failed: no readable text at $url — the page '
            'may need JavaScript or a login (the in-app browser, '
            'Terminal tab → Browser, can open such pages)';
      }
      return 'Page text from $url:\n$text';
    } catch (e) {
      return 'webFetch failed: could not load $url ($e)';
    } finally {
      if (own) c.close();
    }
  }
}
