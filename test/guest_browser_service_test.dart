import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/guest_browser_service.dart';
import 'package:privatelm/services/tool_availability.dart';
import 'package:privatelm/services/tool_registry.dart';

import 'fake_cdp_server.dart';

/// The in-app browser: a headless Chromium in the guest, driven over
/// CDP and shown as a screenshot. These tests run the real CDP client
/// and the real service against a fake DevTools endpoint (HTTP +
/// WebSocket on localhost) and a fake guest shell — no guest, no
/// Chromium, no phone.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CdpClient — JSON-RPC over a fake WebSocket', () {
    late FakeCdpServer server;

    setUp(() async {
      server = await FakeCdpServer.start();
    });

    tearDown(() async {
      await server.close();
    });

    Future<CdpClient> connectClient() async {
      final socket = await WebSocket.connect(
          'ws://127.0.0.1:${server.port}/devtools/page/1');
      return CdpClient(socket);
    }

    test('navigate sends Page.navigate with the url', () async {
      final client = await connectClient();
      addTearDown(client.close);
      await client.send('Page.navigate', {'url': 'https://example.com'});
      final call = server.received.last;
      expect(call['method'], 'Page.navigate');
      expect(call['params'], {'url': 'https://example.com'});
      expect(call['id'], isA<int>());
    });

    test('ids increment and replies match by id', () async {
      final client = await connectClient();
      addTearDown(client.close);
      final first = client.send('Page.reload');
      final second = client.send('Page.reload');
      await Future.wait([first, second]);
      expect(server.received[0]['id'], isNot(server.received[1]['id']));
    });

    test('screenshot returns the base64 PNG bytes', () async {
      final client = await connectClient();
      addTearDown(client.close);
      final result = await client.send('Page.captureScreenshot', {
        'format': 'png',
      });
      final data = result['result']?['data'] as String?;
      expect(data, isNotNull);
      expect(base64Decode(data!), isNotEmpty);
    });

    test('evaluate returns the dump JSON string', () async {
      final client = await connectClient();
      addTearDown(client.close);
      final result = await client.send('Runtime.evaluate', {
        'expression': '1+1',
        'returnByValue': true,
      });
      final value = result['result']?['result']?['value'] as String?;
      expect(value, contains('"title":"Example"'));
    });

    test('events without a pending id go to onEvent', () async {
      // Anything the server sends without an id is an event, not
      // a reply — it must reach the handler instead of being
      // dropped, so the service can hear Page.frameNavigated.
      final client = await connectClient();
      addTearDown(client.close);
      final events = <Map<String, dynamic>>[];
      client.onEvent = events.add;
      server.pushEvent({
        'method': 'Page.loadEventFired',
        'params': {'timestamp': 1},
      });
      for (var i = 0; i < 100 && events.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(events.length, 1);
      expect(events.single['method'], 'Page.loadEventFired');
    });
  });

  group('GuestBrowserService — pure helpers', () {
    test('normalizeUrl prepends https:// when the scheme is missing',
        () {
      expect(GuestBrowserService.normalizeUrl('example.com'),
          'https://example.com');
      expect(GuestBrowserService.normalizeUrl('https://example.com'),
          'https://example.com');
      expect(GuestBrowserService.normalizeUrl('http://example.com'),
          'http://example.com');
      expect(GuestBrowserService.normalizeUrl('  example.com  '),
          'https://example.com');
      expect(GuestBrowserService.normalizeUrl(''), 'about:blank');
      expect(GuestBrowserService.normalizeUrl('about:blank'),
          'about:blank');
    });

    test('mapTapToPage scales a centered contain-fit image', () {
      // A 1280×800 image shown contain-fit in a 640×400 box fills
      // it exactly: the center tap is the page center.
      final center = GuestBrowserService.mapTapToPage(640, 400, 320, 200);
      expect(center.x, 640);
      expect(center.y, 400);
      // A 1280×800 image in a wide 1280×400 box letterboxes
      // vertically: the displayed image is 640×400, centered, so a
      // tap at the box center is still the page center.
      final wide = GuestBrowserService.mapTapToPage(1280, 400, 640, 200);
      expect(wide.x, 640);
      expect(wide.y, 400);
      // A tap inside the image maps through the scale: (640, 10) in
      // the widget is (640, 20) on the page (scale 0.5, no vertical
      // offset). A tap in the left letterbox band clamps to x = 0.
      final edge = GuestBrowserService.mapTapToPage(1280, 400, 640, 10);
      expect(edge.x, 640);
      expect(edge.y, 20);
      final band = GuestBrowserService.mapTapToPage(1280, 400, 10, 200);
      expect(band.x, 0);
      expect(band.y, 400);
      final corner =
          GuestBrowserService.mapTapToPage(640, 400, 0, 0);
      expect(corner.x, 0);
      expect(corner.y, 0);
    });

    test('mapImagePointToPage scales a resized screenshot back to '
        'the page', () {
      // The model sees the 1280×800 page as a 768×480 picture: a
      // point at the picture center is the page center.
      final center = GuestBrowserService.mapImagePointToPage(
        imageWidth: 768,
        imageHeight: 480,
        x: 384,
        y: 240,
      );
      expect(center.x, 640);
      expect(center.y, 400);
      // Each axis scales by its own factor: (768, 0) is the page's
      // right edge, (0, 480) the bottom edge (clamped inside).
      final right = GuestBrowserService.mapImagePointToPage(
        imageWidth: 768,
        imageHeight: 480,
        x: 768,
        y: 0,
      );
      expect(right.x, 1279);
      expect(right.y, 0);
      // A full-size image maps identically: no resize, no scale.
      final full = GuestBrowserService.mapImagePointToPage(
        imageWidth: 1280,
        imageHeight: 800,
        x: 632,
        y: 775,
      );
      expect(full.x, 632);
      expect(full.y, 775);
      // Out-of-range points clamp inside the page instead of
      // clicking outside it, and a degenerate image size maps to
      // the origin instead of dividing by zero.
      final over = GuestBrowserService.mapImagePointToPage(
        imageWidth: 768,
        imageHeight: 480,
        x: 900,
        y: 600,
      );
      expect(over.x, 1279);
      expect(over.y, 799);
      final degenerate = GuestBrowserService.mapImagePointToPage(
        imageWidth: 0,
        imageHeight: 0,
        x: 10,
        y: 10,
      );
      expect(degenerate.x, 0);
      expect(degenerate.y, 0);
    });
  });

  group('GuestBrowserService — chrome probe and install', () {
    Future<String> installedShell(String command, {int timeout = 30}) async {
      if (command.contains('command -v')) {
        return 'exit=0\n/usr/bin/chromium-browser';
      }
      if (command.contains('--version')) {
        return 'exit=0\nChromium 107.0.5304.62 Ubuntu';
      }
      return 'exit=0\n';
    }

    Future<String> snapStubShell(String command, {int timeout = 30}) async {
      if (command.contains('command -v')) {
        return 'exit=0\n/usr/bin/chromium-browser';
      }
      if (command.contains('--version')) {
        // The jammy snap wrapper: the file exists, but it cannot
        // run under proot — no Chromium version string, non-zero.
        return 'exit=1\nCommand \'chromium-browser\' requires the '
            'chromium snap';
      }
      return 'exit=0\n';
    }

    test('a real --version string proves the binary runs', () async {
      final service =
          GuestBrowserService(guestShell: installedShell);
      expect(await service.probeChromeInstalled(), isTrue);
      expect(service.chromeInstalled.value, isTrue);
    });

    test('a proven install clears a stale "not installed" status',
        () async {
      // Live proof 2026-12-04: prepare() at pane open set the status
      // before the install ran, and it stayed wrong until "Start
      // browser" was pressed. A probe that proves the binary runs
      // means the message is false.
      final service =
          GuestBrowserService(guestShell: installedShell);
      service.statusMessage.value = 'Browser is not installed';
      expect(await service.probeChromeInstalled(), isTrue);
      expect(service.statusMessage.value, isEmpty);
    });

    test('a snap stub is NOT proof: --version fails, no Chromium '
        'string', () async {
      final service = GuestBrowserService(guestShell: snapStubShell);
      expect(await service.probeChromeInstalled(), isFalse);
      expect(service.chromeInstalled.value, isFalse);
    });

    test('no binary at all is not installed', () async {
      final service = GuestBrowserService(
        guestShell: (command, {timeout = 30}) async => 'exit=1\n',
      );
      expect(await service.probeChromeInstalled(), isFalse);
    });

    /// Fake shell for the PPA install flow: the installer script
    /// is written (printf), launched detached (nohup), and polled
    /// for its done marker; the probe then runs as usual. [marker]
    /// is the installer's exit code the poll sees; [probe] is the
    /// shell the probe runs against.
    Future<String> Function(String command, {int timeout})
        ppaInstallShell({
      String marker = '0',
      Future<String> Function(String, {int timeout})? probe,
    }) {
      final probeShell = probe ?? installedShell;
      return (String command, {int timeout = 30}) async {
        if (command.startsWith('rm -f /home/agent/.chrome-install')) {
          return 'exit=0\n';
        }
        if (command.contains("printf '")) return 'exit=0\n';
        if (command
            .contains('nohup bash /home/agent/install-chromium.sh')) {
          return 'exit=0\nstarted';
        }
        if (command.contains('cat /home/agent/.chrome-install.done')) {
          return 'exit=0\n$marker';
        }
        if (command
            .contains('tail -1 /home/agent/.chrome-install.log')) {
          return 'exit=0\nE: Unable to fetch some archives';
        }
        return probeShell(command, timeout: timeout);
      };
    }

    test('install succeeds when the PPA install works and the '
        'binary runs', () async {
      final service =
          GuestBrowserService(guestShell: ppaInstallShell());
      expect(await service.installChrome(), isTrue);
      expect(service.chromeInstalled.value, isTrue);
      expect(service.installMessage.value, isEmpty);
    });

    test('the installer adds the PPA before installing, and never '
        'runs a plain foreground apt install', () async {
      final seen = <String>[];
      Future<String> recording(String command, {int timeout = 30}) async {
        seen.add(command);
        return ppaInstallShell()(command, timeout: timeout);
      }

      final service = GuestBrowserService(guestShell: recording);
      expect(await service.installChrome(), isTrue);
      final scriptCmd = seen.firstWhere((c) => c.contains("printf '"));
      expect(scriptCmd, contains('ppa:saiarcot895/chromium-beta'));
      expect(
        scriptCmd.indexOf('add-apt-repository'),
        lessThan(scriptCmd.indexOf('apt-get install -y chromium-browser')),
      );
      // The install comes from the PPA, never a plain foreground
      // apt install (which can only ever install the snap stub)
      // and never an amd64 .deb.
      expect(
        seen.where((c) => c.startsWith(
            'DEBIAN_FRONTEND=noninteractive apt-get install')),
        isEmpty,
      );
      expect(scriptCmd, isNot(contains('.deb')));
    });

    test('install reports honestly when the binary still does not '
        'run after the PPA install', () async {
      final service = GuestBrowserService(
        guestShell: ppaInstallShell(probe: snapStubShell),
      );
      expect(await service.installChrome(), isFalse);
      expect(service.installMessage.value, contains('snap stub'));
      expect(service.chromeInstalled.value, isFalse);
    });

    test('install fails honestly when the installer exits '
        'non-zero', () async {
      final service = GuestBrowserService(
        guestShell: ppaInstallShell(marker: '100'),
      );
      expect(await service.installChrome(), isFalse);
      expect(service.installMessage.value, contains('installer exit 100'));
      expect(service.installMessage.value,
          contains('Unable to fetch some archives'));
    });

    test('install gives up honestly when the done marker never '
        'appears', () async {
      Future<String> neverDone(String command, {int timeout = 30}) async {
        if (command.contains('cat /home/agent/.chrome-install.done')) {
          return 'exit=1\n';
        }
        return ppaInstallShell()(command, timeout: timeout);
      }

      final service = GuestBrowserService(
        guestShell: neverDone,
        installPollInterval: Duration.zero,
        installPollMaxAttempts: 3,
      );
      expect(await service.installChrome(), isFalse);
      expect(service.installMessage.value, contains('still running'));
    });

    test('install fails honestly when the installer script cannot '
        'be written', () async {
      Future<String> writeFails(String command, {int timeout = 30}) async {
        if (command.contains("printf '")) return 'exit=1\n';
        return ppaInstallShell()(command, timeout: timeout);
      }

      final service = GuestBrowserService(guestShell: writeFails);
      expect(await service.installChrome(), isFalse);
      expect(service.installMessage.value, contains('could not write'));
    });
  });

  group('GuestBrowserService — CDP actions against the fake server',
      () {
    late FakeCdpServer server;

    setUp(() async {
      server = await FakeCdpServer.start();
    });

    tearDown(() async {
      await server.close();
    });

    Future<String> launchingShell(String command, {int timeout = 30}) async {
      if (command.contains('command -v')) {
        return 'exit=0\n/usr/bin/chromium-browser';
      }
      if (command.contains('--version')) {
        return 'exit=0\nChromium 85.0.4183.83 Ubuntu';
      }
      if (command.contains('nohup')) return 'exit=0\n1234';
      return 'exit=0\n';
    }

    // flutter_test mocks HttpClient (every request returns 400), so
    // the service's HTTP leg is fed from the fake server's canned
    // bodies instead of a real GET. The WebSocket leg still runs
    // over a real loopback socket (the mock does not cover it).
    GuestBrowserService makeService() => GuestBrowserService(
          guestShell: launchingShell,
          httpGet: (uri) async => server.responseFor(uri),
          cdpPort: server.port,
        );

    test('ensureStarted connects and takes the first screenshot',
        () async {
      final service = makeService();
      expect(await service.ensureStarted(), isTrue);
      expect(service.screenshot.value, isNotNull);
      expect(service.screenshot.value!.length, greaterThan(0));
      expect(
        server.received.map((m) => m['method']),
        contains('Page.captureScreenshot'),
      );
    });

    test('isReady is true once the endpoint answers', () async {
      final service = makeService();
      expect(await service.isReady, isFalse);
      await service.ensureStarted();
      expect(await service.isReady, isTrue);
    });

    test('navigate sends Page.navigate and refreshes the screenshot',
        () async {
      final service = makeService();
      await service.ensureStarted();
      server.received.clear();
      final result = await service.navigate('example.com');
      expect(result, 'Opened https://example.com');
      expect(service.currentUrl.value, 'https://example.com');
      final methods =
          server.received.map((m) => m['method']).toList();
      expect(methods, contains('Page.navigate'));
      expect(methods, contains('Page.captureScreenshot'));
      final navigate =
          server.received.firstWhere((m) => m['method'] == 'Page.navigate');
      expect(navigate['params'], {'url': 'https://example.com'});
    });

    test('navigate surfaces the browser error code when the page '
        'fails to load', () async {
      // Live proof 2026-12-04: duckduckgo.com navigated to a
      // chrome-error page and the old 'Opened <url>' result let the
      // agent confabulate a DDG homepage. The error page's body
      // text carries the code; the first line of the result says
      // 'failed', so the step fails honestly.
      final service = makeService();
      await service.ensureStarted();
      server.pageInfoOverride =
          '{"url":"chrome-error://chromewebdata/","text":'
          '"This site can\'t be reached\\nduckduckgo.com\\n'
          'ERR_NAME_NOT_RESOLVED"}';
      final result = await service.navigate('duckduckgo.com');
      expect(result, startsWith('Opened https://duckduckgo.com'));
      expect(result, contains('failed to load'));
      expect(result, contains('ERR_NAME_NOT_RESOLVED'));
    });

    test('navigate still reports Opened when the error page has no '
        'readable code', () async {
      final service = makeService();
      await service.ensureStarted();
      server.pageInfoOverride =
          '{"url":"chrome-error://chromewebdata/","text":""}';
      final result = await service.navigate('duckduckgo.com');
      expect(result,
          'Opened https://duckduckgo.com — the page failed to load '
          '(browser error)');
    });

    test('click sends press + release at the page coordinates',
        () async {
      final service = makeService();
      await service.ensureStarted();
      server.received.clear();
      final result = await service.click(120, 300);
      expect(result, 'Clicked (120, 300)');
      final presses = server.received
          .where((m) => m['method'] == 'Input.dispatchMouseEvent')
          .toList();
      expect(presses.length, 2);
      expect(presses[0]['params']['type'], 'mousePressed');
      expect(presses[0]['params']['x'], 120);
      expect(presses[0]['params']['y'], 300);
      expect(presses[0]['params']['button'], 'left');
      expect(presses[1]['params']['type'], 'mouseReleased');
    });

    test('a click pays no page-info read', () async {
      // The pane URL now follows Page.frameNavigated events, so
      // click() needs no settle and no Runtime.evaluate: a click
      // that only presses a button costs exactly the two mouse
      // events plus the screenshot refresh.
      final service = makeService();
      await service.ensureStarted();
      server.received.clear();
      expect(await service.click(120, 300), 'Clicked (120, 300)');
      final methods =
          server.received.map((m) => m['method']).toList();
      expect(methods, contains('Input.dispatchMouseEvent'));
      expect(methods, contains('Page.captureScreenshot'));
      expect(methods, isNot(contains('Runtime.evaluate')));
    });

    test('typeText sends Input.insertText', () async {
      final service = makeService();
      await service.ensureStarted();
      server.received.clear();
      final result = await service.typeText('hello');
      expect(result, 'Typed "hello"');
      final insert = server.received.firstWhere(
          (m) => m['method'] == 'Input.insertText');
      expect(insert['params'], {'text': 'hello'});
    });

    test('pressKey sends rawKeyDown + keyUp for Enter', () async {
      final service = makeService();
      await service.ensureStarted();
      server.received.clear();
      final result = await service.pressKey('Enter');
      expect(result, 'Pressed Enter');
      final keys = server.received
          .where((m) => m['method'] == 'Input.dispatchKeyEvent')
          .toList();
      expect(keys.length, 2);
      expect(keys[0]['params']['type'], 'rawKeyDown');
      expect(keys[0]['params']['windowsVirtualKeyCode'], 13);
      expect(keys[1]['params']['type'], 'keyUp');
    });

    test('pressKey sends Tab and Escape with their virtual-key codes',
        () async {
      final service = makeService();
      await service.ensureStarted();
      server.received.clear();
      expect(await service.pressKey('Tab'), 'Pressed Tab');
      expect(await service.pressKey('Escape'), 'Pressed Escape');
      final keys = server.received
          .where((m) => m['method'] == 'Input.dispatchKeyEvent')
          .toList();
      expect(keys.length, 4);
      expect(keys[0]['params']['key'], 'Tab');
      expect(keys[0]['params']['code'], 'Tab');
      expect(keys[0]['params']['windowsVirtualKeyCode'], 9);
      expect(keys[2]['params']['key'], 'Escape');
      expect(keys[2]['params']['code'], 'Escape');
      expect(keys[2]['params']['windowsVirtualKeyCode'], 27);
    });

    test('pressKey rejects an unsupported key', () async {
      final service = makeService();
      await service.ensureStarted();
      server.received.clear();
      expect(await service.pressKey('F5'),
          contains('only Enter, Tab, Escape and Backspace'));
      expect(
          server.received
              .where((m) => m['method'] == 'Input.dispatchKeyEvent'),
          isEmpty);
    });

    test('setZoom evaluates the zoom style and reports the percent',
        () async {
      final service = makeService();
      await service.ensureStarted();
      server.received.clear();
      final result = await service.setZoom(1.25);
      expect(result, 'Zoom 125%');
      final evaluate = server.received.firstWhere(
          (m) => m['method'] == 'Runtime.evaluate');
      expect(evaluate['params']['expression'],
          "document.documentElement.style.zoom = '1.25'");
    });

    test('setZoom clamps the factor to 0.5–2.0', () async {
      final service = makeService();
      await service.ensureStarted();
      server.received.clear();
      expect(await service.setZoom(3.0), 'Zoom 200%');
      expect(await service.setZoom(0.1), 'Zoom 50%');
      final evaluates = server.received
          .where((m) => m['method'] == 'Runtime.evaluate')
          .toList();
      expect(evaluates.length, 2);
      expect(evaluates[0]['params']['expression'],
          "document.documentElement.style.zoom = '2.0'");
      expect(evaluates[1]['params']['expression'],
          "document.documentElement.style.zoom = '0.5'");
    });

    test('scrollBy sends a wheel event with the delta', () async {
      final service = makeService();
      await service.ensureStarted();
      server.received.clear();
      final result = await service.scrollBy(-600);
      expect(result, 'Scrolled by -600');
      final wheel = server.received.firstWhere(
          (m) => m['method'] == 'Input.dispatchMouseEvent');
      expect(wheel['params']['type'], 'mouseWheel');
      expect(wheel['params']['deltaY'], -600);
    });

    test('dump formats the page like dumpScreen, with a click point '
        'per element', () async {
      final service = makeService();
      await service.ensureStarted();
      final result = await service.dump();
      expect(result, contains('Page: Example — https://example.com'));
      // Each line keeps the rect and adds the clickable center, so
      // the model copies the point instead of doing rect arithmetic
      // (live proof 2026-12-04: with only the rect it emitted a
      // selector-based click and then asked the user for coordinates).
      expect(result,
          contains('* More information (10,20,120,18) — click at (70,29)'));
      expect(result,
          contains('* Sign in (200,20,60,18) — click at (230,29)'));
      expect(service.currentUrl.value, 'https://example.com');
    });

    test('dump paginates: offset skips elements and the header '
        'names the range and the total', () async {
      final service = makeService();
      await service.ensureStarted();
      // Batch 1: elements 0–1 of 4.
      final first = await service.dump(offset: 0, limit: 2);
      expect(first,
          contains('Page: Example — https://example.com '
              '(elements 0–2 of 4)'));
      expect(first, contains('* More information'));
      expect(first, contains('* Sign in'));
      expect(first, isNot(contains('* Search the web')));
      // Batch 2: elements 2–3 of 4 — the continuation, not a
      // re-dump from 0.
      final second = await service.dump(offset: 2, limit: 2);
      expect(second,
          contains('Page: Example — https://example.com '
              '(elements 2–4 of 4)'));
      expect(second, contains('* Search the web'));
      expect(second, contains('* About'));
      expect(second, isNot(contains('* More information')));
      // Past the end: an empty batch, still self-locating.
      final past = await service.dump(offset: 4, limit: 2);
      expect(past, contains('(elements 4–4 of 4)'));
      expect(past, contains('No clickable elements on this page.'));
    });

    test('the dump script caps the element list at 50', () async {
      // A 100-element dump is ~6 KB — past the 4000-char tool-result
      // budget, so the tail (with the elements the model needs) is
      // truncated before it ever reaches the model. 50 lines fit.
      // The cap is now the limit parameter, not a hard-coded break.
      final service = makeService();
      await service.ensureStarted();
      server.received.clear();
      await service.dump();
      final evaluate = server.received.firstWhere(
          (m) => m['method'] == 'Runtime.evaluate');
      expect(evaluate['params']['expression'],
          contains('out.length >= 50'));
      expect(evaluate['params']['expression'], contains('seen < 0'));
      // A limit past 50 clamps to 50 in the sent script.
      server.received.clear();
      await service.dump(offset: 0, limit: 500);
      final clamped = server.received.firstWhere(
          (m) => m['method'] == 'Runtime.evaluate');
      expect(clamped['params']['expression'],
          contains('out.length >= 50'));
    });

    test('goBack evaluates history.back() — Page.goBack is not a '
        'CDP method', () async {
      // Live proof 2026-12-04: the device answered -32601 Method
      // not found for Page.goBack, so history navigation goes
      // through Runtime.evaluate('history.back()').
      final service = makeService();
      await service.ensureStarted();
      server.received.clear();
      expect(await service.goBack(), 'Went back');
      final evaluates = server.received
          .where((m) => m['method'] == 'Runtime.evaluate')
          .map((m) => m['params']['expression'] as String)
          .toList();
      expect(evaluates, contains('history.length'));
      expect(evaluates, contains('history.back()'));
      expect(server.received.map((m) => m['method']),
          isNot(contains('Page.goBack')));
      expect(server.received.map((m) => m['method']),
          contains('Page.captureScreenshot'));
    });

    test('goBack reports nothing to go back to when the session '
        'has a single history entry', () async {
      final service = makeService();
      await service.ensureStarted();
      server.historyLengthOverride = 1;
      server.received.clear();
      expect(await service.goBack(), 'Nothing to go back to');
      final evaluates = server.received
          .where((m) => m['method'] == 'Runtime.evaluate')
          .map((m) => m['params']['expression'] as String)
          .toList();
      expect(evaluates, contains('history.length'));
      expect(evaluates, isNot(contains('history.back()')));
    });

    test('goForward evaluates history.forward()', () async {
      final service = makeService();
      await service.ensureStarted();
      server.received.clear();
      expect(await service.goForward(), 'Went forward');
      final evaluates = server.received
          .where((m) => m['method'] == 'Runtime.evaluate')
          .map((m) => m['params']['expression'] as String)
          .toList();
      expect(evaluates, contains('history.length'));
      expect(evaluates, contains('history.forward()'));
      expect(server.received.map((m) => m['method']),
          isNot(contains('Page.goForward')));
    });

    test('goForward reports nothing to go forward to when the '
        'session has a single history entry', () async {
      final service = makeService();
      await service.ensureStarted();
      server.historyLengthOverride = 1;
      expect(await service.goForward(), 'Nothing to go forward to');
    });

    test('goBack refreshes the pane URL from the live page', () async {
      // The address bar follows currentUrl, which goBack never
      // refreshed — after a history navigation it kept showing the
      // last navigated URL. The fake starts on about:blank; the
      // page-info override names the page history landed on.
      final service = makeService();
      await service.ensureStarted();
      expect(service.currentUrl.value, 'about:blank');
      server.pageInfoOverride = '{"url":"https://iana.org/","text":""}';
      expect(await service.goBack(), 'Went back');
      expect(service.currentUrl.value, 'https://iana.org/');
    });

    test('goForward refreshes the pane URL from the live page',
        () async {
      final service = makeService();
      await service.ensureStarted();
      expect(service.currentUrl.value, 'about:blank');
      server.pageInfoOverride = '{"url":"https://iana.org/","text":""}';
      expect(await service.goForward(), 'Went forward');
      expect(service.currentUrl.value, 'https://iana.org/');
    });

    test('a Page.frameNavigated event refreshes the pane URL',
        () async {
      // A link click navigates without a service call, so the
      // pane label can only follow the live URL if the service
      // hears the navigation. Page.enable is already on, so
      // Chromium sends Page.frameNavigated for every main-frame
      // commit — the service updates currentUrl from it, with
      // no settle and no extra evaluate per click.
      final service = makeService();
      await service.ensureStarted();
      expect(service.currentUrl.value, 'about:blank');
      server.pushEvent({
        'method': 'Page.frameNavigated',
        'params': {
          'frame': {'id': '1', 'url': 'https://iana.org/'},
        },
      });
      // The event crosses the real loopback socket; poll briefly
      // instead of asserting on a fixed sleep.
      for (var i = 0;
          i < 100 && service.currentUrl.value != 'https://iana.org/';
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(service.currentUrl.value, 'https://iana.org/');
    });

    test('a subframe navigation does not refresh the pane URL',
        () async {
      // An iframe navigating must not steal the address bar: only
      // the main frame (no parentId) updates currentUrl.
      final service = makeService();
      await service.ensureStarted();
      server.pushEvent({
        'method': 'Page.frameNavigated',
        'params': {
          'frame': {
            'id': '2',
            'parentId': '1',
            'url': 'https://ads.example.com/',
          },
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(service.currentUrl.value, 'about:blank');
    });

    test('other CDP events do not refresh the pane URL', () async {
      final service = makeService();
      await service.ensureStarted();
      server.pushEvent({
        'method': 'Page.loadEventFired',
        'params': {'timestamp': 1},
      });
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(service.currentUrl.value, 'about:blank');
    });

    test('a chrome-error navigation does not refresh the pane URL',
        () async {
      // A failed navigation keeps the target URL navigate()
      // already set, instead of showing the error page's URL.
      final service = makeService();
      await service.ensureStarted();
      server.pushEvent({
        'method': 'Page.frameNavigated',
        'params': {
          'frame': {
            'id': '1',
            'url': 'chrome-error://chromewebdata/',
          },
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(service.currentUrl.value, 'about:blank');
    });

    test('goBack fails honestly when the page answers with a CDP '
        'error', () async {
      // The device-proof shape: -32601 Method not found, the
      // error the old Page.goBack call died with.
      final service = makeService();
      await service.ensureStarted();
      server.evaluateErrorExpression = 'history.back()';
      expect(await service.goBack(),
          "Browser back failed: 'Page.goBack' wasn't found (-32601)");
    });
  });

  group('ToolRegistry — browser tools are gated on browserReady', () {
    test('hidden when the browser is not ready', () {
      const noBrowser = ToolAvailability(guestReady: true);
      final names =
          ToolRegistry.available(noBrowser).map((d) => d.name).toList();
      expect(names, contains('guestShell'));
      expect(names, isNot(contains('guestBrowserNavigate')));
      expect(names, isNot(contains('guestBrowserClick')));
      expect(names, isNot(contains('guestBrowserType')));
      expect(names, isNot(contains('guestBrowserScroll')));
      expect(names, isNot(contains('guestBrowserDump')));
      expect(names, isNot(contains('guestBrowserBack')));
      expect(names, isNot(contains('guestBrowserForward')));
    });

    test('shown when the browser is ready', () {
      const ready = ToolAvailability(guestReady: true, browserReady: true);
      final names =
          ToolRegistry.available(ready).map((d) => d.name).toList();
      expect(names, contains('guestBrowserNavigate'));
      expect(names, contains('guestBrowserClick'));
      expect(names, contains('guestBrowserType'));
      expect(names, contains('guestBrowserScroll'));
      expect(names, contains('guestBrowserDump'));
      expect(names, contains('guestBrowserBack'));
      expect(names, contains('guestBrowserForward'));
      // The screenshot stays hidden for a text-only model even
      // with the browser running: it needs the vision gate too.
      expect(names, isNot(contains('guestBrowserScreenshot')));
      const visionReady = ToolAvailability(
        guestReady: true,
        browserReady: true,
        visionSupported: true,
      );
      expect(
        ToolRegistry.available(visionReady).map((d) => d.name).toList(),
        contains('guestBrowserScreenshot'),
      );
      // The filter finds them by the word "browser".
      final filtered = ToolRegistry.availableMatching(ready, 'browser')
          .map((d) => d.name)
          .toList();
      expect(filtered, [
        'guestBrowserNavigate',
        'guestBrowserClick',
        'guestBrowserType',
        'guestBrowserScroll',
        'guestBrowserDump',
        'guestBrowserBack',
        'guestBrowserForward',
      ]);
    });

    test('all() lists every tool in prompt order, browser group '
        'after the guest files group', () {
      expect(
        ToolAvailability.all().toolNames,
        [
          'listTools',
          'tap',
          'clickText',
          'swipe',
          'back',
          'home',
          'recents',
          'dumpScreen',
          'wirelessStatus',
          'wirelessShell',
          'guestShell',
          'guestWrite',
          'guestRead',
          'guestList',
          'guestShare',
          'guestWriteDocx',
          'guestBrowserNavigate',
          'guestBrowserClick',
          'guestBrowserType',
          'guestBrowserScroll',
          'guestBrowserDump',
          'guestBrowserBack',
          'guestBrowserForward',
          'guestBrowserScreenshot',
          'remember',
          'guestDownload',
          'guestSearch',
          'backgroundShell',
          'opencodeRun',
          'claudeRun',
        ],
      );
    });

    test('required args come from the registry, like every tool', () {
      expect(
        ToolRegistry.byName('guestBrowserNavigate')?.requiredArgs,
        ['url'],
      );
      expect(
        ToolRegistry.byName('guestBrowserClick')?.requiredArgs,
        ['x', 'y'],
      );
      expect(
        ToolRegistry.byName('guestBrowserScroll')?.requiredArgs,
        ['dy'],
      );
      expect(
        ToolRegistry.byName('guestBrowserDump')?.requiredArgs,
        isEmpty,
      );
      expect(
        AgentService.missingToolArgs(
            {'tool': 'guestBrowserNavigate'}),
        contains('url'),
      );
      expect(
        AgentService.missingToolArgs(
            {'tool': 'guestBrowserNavigate', 'url': 'https://x.com'}),
        isNull,
      );
      expect(
        AgentService.missingToolArgs(
            {'tool': 'guestBrowserClick', 'x': 1}),
        contains('y'),
      );
    });
  });

  group('AgentService.executeTool — browser gate', () {
    late AgentService service;
    late FakeCdpServer server;

    setUp(() async {
      service = AgentService();
      server = await FakeCdpServer.start();
    });

    tearDown(() async {
      await server.close();
      Get.reset();
    });

    Future<String> launchingShell(String command, {int timeout = 30}) async {
      if (command.contains('command -v')) {
        return 'exit=0\n/usr/bin/chromium-browser';
      }
      if (command.contains('--version')) {
        return 'exit=0\nChromium 85.0.4183.83 Ubuntu';
      }
      if (command.contains('nohup')) return 'exit=0\n1234';
      return 'exit=0\n';
    }

    Future<GuestBrowserService> startedBrowser() async {
      final browser = GuestBrowserService(
        guestShell: launchingShell,
        httpGet: (uri) async => server.responseFor(uri),
        cdpPort: server.port,
      );
      Get.put<GuestBrowserService>(browser);
      expect(await browser.ensureStarted(), isTrue);
      return browser;
    }

    test('browser tools are rejected while the browser is not ready',
        () async {
      for (final tool in [
        'guestBrowserNavigate',
        'guestBrowserClick',
        'guestBrowserType',
        'guestBrowserScroll',
        'guestBrowserDump',
        'guestBrowserBack',
        'guestBrowserForward',
        'guestBrowserScreenshot',
      ]) {
        final result = await service.executeTool(
          {
            'tool': tool,
            'url': 'https://example.com',
            'x': 1,
            'y': 2,
            'text': 'hi',
            'dy': -100,
          },
          availability:
              const ToolAvailability(guestReady: true),
        );
        expect(result, contains('is not available'), reason: tool);
        expect(result, contains('Terminal tab'), reason: tool);
      }
    });

    test('toolAvailability starts installed-but-dead Chromium', () async {
      // 2026-12-04: after an app restart the browser service is
      // fresh (chromeInstalled false) and the old passive read hid
      // all six browser tools. The snapshot now starts Chromium.
      final browser = GuestBrowserService(
        guestShell: launchingShell,
        httpGet: (uri) async => server.responseFor(uri),
        cdpPort: server.port,
      );
      Get.put<GuestBrowserService>(browser);
      service.guestSetupState.value = 'ready';
      final avail = await service.toolAvailability();
      expect(avail.guestReady, isTrue);
      expect(avail.browserReady, isTrue);
      expect(avail.browserInstalled, isTrue);
      expect(await browser.isReady, isTrue);
    });

    test('toolAvailability stays false when Chromium is not installed',
        () async {
      Future<String> noChromeShell(String command, {int timeout = 30}) async {
        return 'exit=1\n';
      }

      final browser = GuestBrowserService(
        guestShell: noChromeShell,
        httpGet: (uri) async => server.responseFor(uri),
        cdpPort: server.port,
      );
      Get.put<GuestBrowserService>(browser);
      service.guestSetupState.value = 'ready';
      final avail = await service.toolAvailability();
      expect(avail.guestReady, isTrue);
      expect(avail.browserReady, isFalse);
      expect(avail.browserInstalled, isFalse);
    });

    test('browser tool runs from a stale snapshot after the gate '
        'retries the start', () async {
      // A retained plan may carry a snapshot from before Chromium
      // died; the gate must retry the start instead of refusing.
      final browser = GuestBrowserService(
        guestShell: launchingShell,
        httpGet: (uri) async => server.responseFor(uri),
        cdpPort: server.port,
      );
      Get.put<GuestBrowserService>(browser);
      expect(await browser.isReady, isFalse);
      final result = await service.executeTool(
        {'tool': 'guestBrowserNavigate', 'url': 'example.com'},
        availability: const ToolAvailability(guestReady: true),
      );
      expect(result, 'Opened https://example.com');
      expect(await browser.isReady, isTrue);
      expect(
        server.received.map((m) => m['method']).contains('Page.navigate'),
        isTrue,
      );
    });

    test('browser tool stays honest when Chromium is not installed',
        () async {
      Future<String> noChromeShell(String command, {int timeout = 30}) async {
        return 'exit=1\n';
      }

      final browser = GuestBrowserService(
        guestShell: noChromeShell,
        httpGet: (uri) async => server.responseFor(uri),
        cdpPort: server.port,
      );
      Get.put<GuestBrowserService>(browser);
      for (final tool in ['guestBrowserNavigate', 'guestBrowserClick']) {
        final result = await service.executeTool(
          {
            'tool': tool,
            'url': 'https://example.com',
            'x': 1,
            'y': 2,
          },
          availability: const ToolAvailability(guestReady: true),
        );
        expect(result, contains('is not available'), reason: tool);
        expect(result, contains('not installed'), reason: tool);
        expect(result, contains('Terminal tab'), reason: tool);
      }
    });

    test('navigate runs through the real browser service', () async {
      await startedBrowser();
      final result = await service.executeTool(
        {'tool': 'guestBrowserNavigate', 'url': 'example.com'},
        availability:
            const ToolAvailability(guestReady: true, browserReady: true),
      );
      expect(result, 'Opened https://example.com');
      expect(
        server.received
            .map((m) => m['method'])
            .contains('Page.navigate'),
        isTrue,
      );
    });

    test('click, type, scroll, dump, back and forward run through '
        'the service', () async {
      await startedBrowser();
      const avail =
          ToolAvailability(guestReady: true, browserReady: true);
      expect(
        await service.executeTool(
          {'tool': 'guestBrowserClick', 'x': 120, 'y': 300},
          availability: avail,
        ),
        'Clicked (120, 300)',
      );
      expect(
        await service.executeTool(
          {'tool': 'guestBrowserType', 'text': 'hello'},
          availability: avail,
        ),
        'Typed "hello"',
      );
      expect(
        await service.executeTool(
          {'tool': 'guestBrowserScroll', 'dy': -600},
          availability: avail,
        ),
        'Scrolled by -600',
      );
      final dump = await service.executeTool(
        {'tool': 'guestBrowserDump'},
        availability: avail,
      );
      expect(dump, contains('Page: Example'));
      expect(
        await service.executeTool(
          {'tool': 'guestBrowserBack'},
          availability: avail,
        ),
        'Went back',
      );
      expect(
        await service.executeTool(
          {'tool': 'guestBrowserForward'},
          availability: avail,
        ),
        'Went forward',
      );
    });

    test('unknown tool never names a hidden browser tool', () async {
      final result = await service.executeTool(
        {'tool': 'nope'},
        availability: const ToolAvailability(guestReady: true),
      );
      expect(result, contains('Unknown tool "nope"'));
      expect(result, isNot(contains('guestBrowserNavigate')));
    });
  });
}
