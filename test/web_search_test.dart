import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:privatelm/services/tool_availability.dart';
import 'package:privatelm/services/tool_registry.dart';
import 'package:privatelm/services/web_search.dart';

const _bingFixture = '''
<html><body><ol id="b_results">
<li class="b_algo"><h2><a href="https://www.bing.com/ck/a?!&amp;&amp;p=abc&amp;u=a1aHR0cHM6Ly9lbi53aWtpcGVkaWEub3JnL3dpa2kvUGFyaXM&amp;ntb=1">Paris - Wikipedia</a></h2>
<div class="b_caption"><p class="b_lineclamp2">As the <strong>capital of France</strong>, Paris is the seat of government.</p></div></li>
<li class="b_algo"><h2><a href="https://www.bing.com/ck/a?!&amp;&amp;p=def&amp;u=a1aHR0cHM6Ly93d3cuYnJpdGFubmljYS5jb20vcGxhY2UvUGFyaXM&amp;ntb=1">Paris | Britannica</a></h2>
<div class="b_caption"><p>Paris, city and capital of France.</p></div></li>
</ol></body></html>
''';

const _ddgFixture = '''
<html><body>
<div class="result"><a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fen.wikipedia.org%2Fwiki%2FParis&amp;rut=abc">Paris - Wikipedia</a>
<a class="result__snippet" href="//duckduckgo.com/l/?uddg=x">The capital of France is Paris.</a></div>
</body></html>
''';

const _challengeFixture = '''
<html><head><title>DuckDuckGo</title></head><body>
Unfortunately, bots use DuckDuckGo too. Select all squares containing a duck.
</body></html>
''';

void main() {
  group('WebSearch parsing', () {
    test('parses Bing results and unwraps redirect URLs', () {
      final results = WebSearch.parseBing(_bingFixture);
      expect(results, hasLength(2));
      expect(results.first.title, 'Paris - Wikipedia');
      expect(results.first.url, 'https://en.wikipedia.org/wiki/Paris');
      expect(results.first.snippet, contains('capital of France'));
      expect(results[1].url, 'https://www.britannica.com/place/Paris');
    });

    test('parses DuckDuckGo results and unwraps uddg URLs', () {
      final results = WebSearch.parseDuckDuckGo(_ddgFixture);
      expect(results, hasLength(1));
      expect(results.single.url, 'https://en.wikipedia.org/wiki/Paris');
      expect(results.single.snippet, contains('capital of France'));
    });

    test('bot challenge is detected, never read as no results', () {
      expect(WebSearch.looksChallenged(202, _challengeFixture), isTrue);
      expect(WebSearch.looksChallenged(200, _challengeFixture), isTrue);
      expect(WebSearch.looksChallenged(200, _bingFixture), isFalse);
    });

    test('search falls back to DuckDuckGo when Bing challenges', () async {
      final client = MockClient((request) async {
        if (request.url.host.contains('bing')) {
          return http.Response(_challengeFixture, 202);
        }
        return http.Response(_ddgFixture, 200);
      });
      final out = await WebSearch.search('capital of France', client: client);
      expect(out, contains('via DuckDuckGo'));
      expect(out, contains('https://en.wikipedia.org/wiki/Paris'));
    });

    test('search failure is honest when both engines block', () async {
      final client =
          MockClient((request) async => http.Response(_challengeFixture, 202));
      final out = await WebSearch.search('anything', client: client);
      expect(out, startsWith('webSearch failed:'));
      expect(out, contains('bot-blocked'));
    });
  });

  group('WebSearch fetch guard', () {
    test('private and local hosts are refused', () async {
      for (final url in [
        'http://192.168.1.1/admin',
        'http://10.0.0.5/',
        'http://172.16.0.1/',
        'http://127.0.0.1:8080/',
        'http://100.108.219.22:8022/',
        'http://localhost/',
        'http://printer.local/',
        'ftp://example.com/file',
      ]) {
        final out = await WebSearch.fetch(url);
        expect(out, startsWith('webFetch failed:'), reason: url);
      }
    });

    test('public host is not private', () {
      expect(WebSearch.isPrivateHost(Uri.parse('https://en.wikipedia.org')),
          isFalse);
      expect(WebSearch.isPrivateHost(Uri.parse('https://8.8.8.8')), isFalse);
    });

    test('htmlToText strips script/style and tags', () {
      final text = WebSearch.htmlToText(
          '<html><head><style>x{}</style><script>evil()</script></head>'
          '<body><h1>Paris</h1><p>Capital &amp; largest city.</p></body></html>');
      expect(text, contains('Paris'));
      expect(text, contains('Capital & largest city.'));
      expect(text, isNot(contains('evil')));
    });
  });

  group('fresh-user availability', () {
    test('webSearch/webFetch listed with everything else off', () {
      const fresh = ToolAvailability();
      expect(fresh.toolNames, containsAll(['webSearch', 'webFetch']));
      final available =
          ToolRegistry.available(fresh).map((d) => d.name).toList();
      expect(available, containsAll(['webSearch', 'webFetch']));
      expect(available, isNot(contains('guestSearch')));
      expect(available, isNot(contains('guestBrowserNavigate')));
    });

    test('guestSearch description says NOT web search', () {
      final def = ToolRegistry.byName('guestSearch');
      expect(def, isNotNull);
      expect(def!.description, contains('NOT web search'));
      expect(def.description, contains('webSearch'));
    });

    test('research skill starts with webSearch, no DDG navigation', () {
      final skill =
          File('assets/skills/research-and-answer/SKILL.md').readAsStringSync();
      expect(skill, contains('{"tool":"webSearch"'));
      expect(skill, isNot(contains('html.duckduckgo.com')));
      expect(skill, contains('NEVER use `guestSearch`'));
      expect(skill, contains('Terminal tab → Browser'));
    });
  });

  test('bing unwrap keeps non-redirect hrefs', () {
    expect(WebSearch.unwrapBingUrl('https://example.com/x'),
        'https://example.com/x');
    final encoded = base64Url.encode(utf8.encode('https://dart.dev'));
    expect(
      WebSearch.unwrapBingUrl('https://www.bing.com/ck/a?u=a1$encoded'),
      'https://dart.dev',
    );
  });
}
