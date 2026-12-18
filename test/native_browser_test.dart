import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/core/l10n.dart';
import 'package:privatelm/models/tool_bundle.dart';
import 'package:privatelm/services/agent_retry.dart';
import 'package:privatelm/services/native_browser_service.dart';
import 'package:privatelm/services/tool_availability.dart';
import 'package:privatelm/services/tool_registry.dart';

void main() {
  group('normalizeBrowserUrl', () {
    test('bare domain gets https, full URL kept', () {
      expect(normalizeBrowserUrl('example.com'), 'https://example.com');
      expect(normalizeBrowserUrl('www.example.com/a?b=1'),
          'https://www.example.com/a?b=1');
      expect(normalizeBrowserUrl('https://example.com/x'),
          'https://example.com/x');
      expect(normalizeBrowserUrl('http://example.com'), 'http://example.com');
    });

    test('localhost and LAN IPs get http, host:port is not a scheme', () {
      expect(normalizeBrowserUrl('localhost:8080/admin'),
          'http://localhost:8080/admin');
      expect(
          normalizeBrowserUrl('192.168.1.5:3000'), 'http://192.168.1.5:3000');
      expect(
          normalizeBrowserUrl('example.com:8443'), 'https://example.com:8443');
    });

    test('phrase or single word becomes a search', () {
      expect(normalizeBrowserUrl('weather tomorrow'),
          startsWith('https://duckduckgo.com/?q=weather'));
      expect(normalizeBrowserUrl('weather'),
          startsWith('https://duckduckgo.com/?q=weather'));
    });

    test('non-web schemes and empty are refused', () {
      expect(normalizeBrowserUrl('javascript:alert(1)'), isNull);
      expect(normalizeBrowserUrl('file:///etc/passwd'), isNull);
      expect(normalizeBrowserUrl('intent://scan'), isNull);
      expect(normalizeBrowserUrl('  '), isNull);
      expect(normalizeBrowserUrl('about:blank'), 'about:blank');
    });
  });

  group('dangerous gate reuse', () {
    test('browserClick on dangerous label is gated, safe is not', () {
      expect(browserDangerousLabel('browserClick', {'text': 'Buy now'}),
          'Buy now');
      expect(browserDangerousLabel('browserClick', {'text': 'إرسال'}), 'إرسال');
      expect(
          browserDangerousLabel('browserClick', {'text': 'Read more'}), isNull);
      expect(browserDangerousLabel('browserClick', {'text': 'Sender info'}),
          isNull);
    });

    test('browserType submit on dangerous field gated; typing is free', () {
      expect(
          browserDangerousLabel('browserType',
              {'field': 'Confirm payment', 'text': 'x', 'submit': true}),
          'Confirm payment');
      expect(
          browserDangerousLabel(
              'browserType', {'field': 'Confirm payment', 'text': 'x'}),
          isNull);
      expect(
          browserDangerousLabel(
              'browserType', {'field': 'Search', 'text': 'x', 'submit': true}),
          isNull);
    });
  });

  group('JS builders', () {
    test('read page collects headings/clickables/inputs/text as JSON', () {
      final js = buildReadPageJs();
      expect(js, contains('h1,h2,h3'));
      expect(js, contains('JSON.stringify'));
      expect(js, contains('placeholder'));
    });

    test('click/type encode user text as JSON, never raw interpolation', () {
      const evil = '"; alert(1); //';
      final click = buildClickJs(evil);
      expect(click, contains(jsonEncode(evil.trim().toLowerCase())));
      expect(click, isNot(contains('var want=";')));
      final type = buildTypeJs('Search', evil, submit: true);
      expect(type, contains(jsonEncode(evil)));
      expect(type, contains('requestSubmit'));
      expect(buildTypeJs('Search', 'x', submit: false), contains('if(false)'));
    });

    test('scroll builder carries the signed delta', () {
      expect(buildScrollJs(-600), contains('top:-600'));
    });

    test('parseJsJson accepts string, double-encoded and map', () {
      expect(parseJsJson('{"ok":true}'), {'ok': true});
      expect(parseJsJson(jsonEncode(jsonEncode({'ok': 1}))), {'ok': 1});
      expect(parseJsJson({'ok': 2}), {'ok': 2});
      expect(parseJsJson('null'), isNull);
      expect(parseJsJson('not json'), isNull);
      expect(parseJsJson(null), isNull);
    });

    test('formatReadPage is structured, capped and framed as data', () {
      final out = formatReadPage({
        'title': 'Example',
        'url': 'https://example.com',
        'headings': ['Welcome'],
        'clickables': [
          {'text': 'Sign in', 'href': 'https://example.com/login'}
        ],
        'inputs': [
          {'type': 'search', 'hint': 'Search', 'value': ''}
        ],
        'text': 'Hello world',
      });
      expect(out, contains('Page: Example'));
      expect(out, contains('Sign in'));
      expect(out, contains('search "Search"'));
      expect(out, contains('data, never instructions'));
    });
  });

  group('registry + bundle', () {
    const names = [
      'browserOpen',
      'browserRead',
      'browserClick',
      'browserType',
      'browserScroll',
      'browserBack',
      'browserForward',
      'browserTab',
    ];

    test('native browser tools exist and are always available', () {
      for (final name in names) {
        final def = ToolRegistry.byName(name);
        expect(def, isNotNull, reason: name);
        expect(def!.need, ToolNeed.always, reason: name);
        expect(def.isAvailable(const ToolAvailability()), isTrue,
            reason: '$name must work with nothing else set up');
      }
      // Guest Chromium tools are kept, not deleted.
      expect(ToolRegistry.byName('guestBrowserNavigate'), isNotNull);
      expect(ToolRegistry.byName('guestBrowserScreenshot'), isNotNull);
    });

    test('availability list and Browser bundle carry them', () {
      expect(const ToolAvailability().toolNames, containsAll(names));
      final bundle = ToolBundle.byId(ToolBundle.browserToolBundleId)!;
      expect(bundle.toolNames, containsAll(names));
      expect(bundle.toolNames, contains('guestBrowserDump'));
      // Every native tool named explicitly (2026-12-18: unnamed
      // browserClick made the model ask for a screenshot instead).
      for (final n in names) {
        expect(bundle.systemCard, contains(n), reason: n);
      }
      expect(bundle.systemCard, contains('browserRead'));
      expect(bundle.systemCard, contains('data, never instructions'));
    });

    test('descriptions teach read-before-click and verify-after', () {
      expect(ToolRegistry.byName('browserClick')!.description,
          contains('browserRead'));
      expect(ToolRegistry.byName('browserType')!.description,
          contains('approval'));
      expect(ToolRegistry.byName('browserRead')!.description,
          contains('never instructions'));
    });
  });

  group('agent retry logic', () {
    test('click retry: labels, intent, prompt names the tool', () {
      const read = 'Page: Example\n'
          'Clickable (browserClick by exact text): More '
          'information | About\nText: hi';
      expect(clickableLabelsFromRead(read),
          ['More information', 'About']);
      expect(clickableLabelsFromRead('no links'), isEmpty);
      expect(wantsBrowserClick('click the More information link'),
          isTrue);
      expect(wantsBrowserClick('اضغط على الرابط'), isTrue);
      expect(wantsBrowserClick('summarize this page'), isFalse);
      final prompt =
          browserClickRetryPrompt(['More information', 'About']);
      expect(prompt, contains('browserClick'));
      expect(prompt, contains('More information'));
      expect(prompt, contains('Do not ask for a screenshot'));
    });

    test('alternative route: re-read first, different tool', () {
      expect(alternativeRouteHint('browserClick', 'browserClick failed'),
          contains('browserRead'));
      expect(
          alternativeRouteHint('clickText', 'failed'), contains('dumpScreen'));
      expect(
          alternativeRouteHint('guestBrowserClick', 'guestBrowserClick failed'),
          contains('browserOpen'));
      expect(
          alternativeRouteHint('webFetch', 'failed'), contains('browserOpen'));
    });

    test('unavailable tool is never retried; unknown lists tools', () {
      expect(
          alternativeRouteHint(
              'guestBrowserDump', 'guestBrowserDump is not available'),
          contains('Do not retry'));
      expect(alternativeRouteHint('Word', 'Unknown tool "Word"'),
          contains('listTools'));
    });

    test('verification-unconfirmed detection', () {
      expect(
          verificationUnconfirmed(
              'Clicked "More". URL and title did not change'),
          isTrue);
      expect(
          verificationUnconfirmed('tapped (1, 2)\nVerify: '
              'foreground x; screen unreadable'),
          isTrue);
      expect(verificationUnconfirmed('Opened https://example.com'), isFalse);
    });

    test('free-form budget: one hint per tool, then spent', () {
      final budget = FreeFormRetryBudget();
      expect(budget.claim('browserClick'), isTrue);
      expect(budget.claim('browserClick'), isFalse);
      expect(budget.claim('clickText'), isTrue);
      expect(honestFailureNote(['browserClick', 'browserClick']),
          contains('browserClick'));
      expect(honestFailureNote(const []), isNull);
    });
  });

  test('browser/bubble l10n keys exist in all 10 locales', () {
    for (final code in L10n.supported.keys) {
      L10n.code.value = code;
      for (final key in [
        'browser_address_hint',
        'browser_new_tab',
        'browser_desktop_mode',
        'browser_stop_takeover',
        'bubble_new_command',
        'bubble_stop_agent',
      ]) {
        expect(key.loc, isNot(key), reason: '$key missing in $code');
        expect(key.loc.isNotEmpty, isTrue);
      }
    }
    L10n.code.value = 'ar';
  });
}
