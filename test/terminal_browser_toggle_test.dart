import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/guest_browser_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/terminal_service.dart';
import 'package:privatelm/views/terminal_view.dart';

import 'fake_cdp_server.dart';

/// The Terminal tab's Terminal | Browser toggle: the real
/// TerminalView, with the real browser service running against a fake
/// DevTools endpoint and a fake guest shell. Same harness as the
/// model-sheet / files-sheet tests (google_fonts on-disk cache
/// pre-seeded, path_provider mocked).
void main() {
  late Directory dir;
  late FakeCdpServer server;
  late FakeCdpSocket cdpSocket;
  late AgentService agent;
  late GuestBrowserService browser;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('terminal_browser_test');
    Hive.init(dir.path);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async {
        if (call.method == 'getApplicationDocumentsDirectory' ||
            call.method == 'getApplicationSupportDirectory') {
          return dir.path;
        }
        return null;
      },
    );
    // The PTY has no native side in tests: an unmocked channel call
    // never completes (TestDefaultBinaryMessenger forwards it to a
    // nonexistent engine), so the terminal would stay on its
    // spinner forever and pumpAndSettle would never return. Fail
    // the start at once — the honest error state the tests assert.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.orailnoor.privatelm/guestPty'),
      (MethodCall call) async {
        if (call.method == 'guestPtyStart') {
          throw PlatformException(
            code: 'NO_NATIVE',
            message: 'no PTY in tests',
          );
        }
        return null;
      },
    );
    final iconBytes =
        (await rootBundle.load('fonts/MaterialIcons-Regular.otf'))
            .buffer
            .asUint8List();
    const fontHashes = <String, String>{
      'regular':
          'ecdb53099b1a68cd24c6900ea5beeafec81bd3c8cb9d0f3c51b9986583ba3982',
      '500':
          '492dec3bc33255f9d81bd5fb18704ad72f96f9b9318e4171bc9f9be9dd4bf44b',
      '600':
          'd7ba633bab7f40576e539a7e934a1301d7618dceea59c743de477c2c493462fc',
      '700':
          'b7e339223d56e8c4210c86f1ba87b3d43d6c47e03956ea56f0a7a938ae61b2a3',
    };
    for (final entry in fontHashes.entries) {
      await File('${dir.path}/Inter_${entry.key}_${entry.value}.ttf')
          .writeAsBytes(iconBytes);
    }

    server = await FakeCdpServer.start();
    final hive = await HiveService().init();
    Get.put<HiveService>(hive);
    agent = AgentService();
    Get.put<AgentService>(agent);
    Get.put<TerminalService>(TerminalService());
    browser = GuestBrowserService(
      guestShell: (String command, {int timeout = 30}) async {
        if (command.contains('command -v')) {
          return 'exit=0\n/usr/bin/chromium-browser';
        }
        if (command.contains('--version')) {
          return 'exit=0\nChromium 85.0.4183.83 Ubuntu';
        }
        if (command.contains('nohup')) return 'exit=0\n1234';
        return 'exit=0\n';
      },
      // flutter_test mocks HttpClient (every request returns 400);
      // feed the service's HTTP leg from the fake server's canned
      // bodies. The WebSocket leg runs over an in-memory fake
      // socket — real loopback sockets never complete inside
      // testWidgets (see FakeCdpSocket).
      httpGet: (uri) async => server.responseFor(uri),
      connectSocket: (url) async {
        cdpSocket = FakeCdpSocket(server);
        return cdpSocket;
      },
      cdpPort: server.port,
    );
    Get.put<GuestBrowserService>(browser);

    agent.guestSetupState.value = 'ready';
    agent.guestPackagesInstalled.value = true;
  });

  tearDown(() async {
    await server.close();
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('com.orailnoor.privatelm/guestPty'),
            null);
  });

  Future<void> pumpTerminal(WidgetTester tester) async {
    await tester.pumpWidget(
      // Scaffold, like the real app shell: TerminalView's buttons
      // and text fields need a Material ancestor.
      const MaterialApp(home: Scaffold(body: TerminalView())),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('toggle shows Terminal | Browser, Browser pane starts '
      'the browser and shows the screenshot', (tester) async {
    await pumpTerminal(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('Terminal'), findsWidgets);
    expect(find.text('Browser'), findsOneWidget);

    await tester.tap(find.text('Browser'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    // The browser started against the fake endpoint: the URL bar
    // shows the blank page and the screenshot is on screen.
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('about:blank'), findsWidgets);
    expect(find.byTooltip('Back'), findsOneWidget);
    expect(find.byTooltip('Reload'), findsOneWidget);
    expect(browser.screenshot.value, isNotNull);
  });

  testWidgets('tapping the screenshot clicks at the mapped page '
      'coordinates', (tester) async {
    await pumpTerminal(tester);
    await tester.tap(find.text('Browser'));
    await tester.pumpAndSettle();

    cdpSocket.received.clear();
    // The center of a contain-fit image is the page center
    // (640, 400) whatever the box size.
    await tester.tap(find.byType(Image));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final presses = cdpSocket.received
        .where((m) => m['method'] == 'Input.dispatchMouseEvent')
        .toList();
    expect(presses.length, 2);
    expect(presses[0]['params']['type'], 'mousePressed');
    expect(presses[0]['params']['x'], 640);
    expect(presses[0]['params']['y'], 400);
    expect(presses[1]['params']['type'], 'mouseReleased');
  });

  testWidgets('typing a URL and tapping Go navigates', (tester) async {
    await pumpTerminal(tester);
    await tester.tap(find.text('Browser'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'example.com');
    await tester.tap(find.text('Go'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final navigate = cdpSocket.received.firstWhere(
      (m) => m['method'] == 'Page.navigate',
    );
    expect(navigate['params'], {'url': 'https://example.com'});
    expect(browser.currentUrl.value, 'https://example.com');
  });

  testWidgets('typing in the type field and tapping Type sends '
      'Input.insertText and clears the field', (tester) async {
    await pumpTerminal(tester);
    await tester.tap(find.text('Browser'));
    await tester.pumpAndSettle();

    // Two TextFields now: the URL bar first, the type field second.
    cdpSocket.received.clear();
    await tester.enterText(
        find.byType(TextField).at(1), 'hello world');
    await tester.tap(find.text('Type'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final insert = cdpSocket.received.firstWhere(
      (m) => m['method'] == 'Input.insertText',
    );
    expect(insert['params'], {'text': 'hello world'});
    expect(find.text('hello world'), findsNothing);
  });

  testWidgets('tapping Type with an empty type field sends nothing',
      (tester) async {
    await pumpTerminal(tester);
    await tester.tap(find.text('Browser'));
    await tester.pumpAndSettle();

    cdpSocket.received.clear();
    await tester.tap(find.text('Type'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
        cdpSocket.received
            .where((m) => m['method'] == 'Input.insertText'),
        isEmpty);
  });

  testWidgets('tapping the Tab key button sends Tab key events',
      (tester) async {
    await pumpTerminal(tester);
    await tester.tap(find.text('Browser'));
    await tester.pumpAndSettle();

    cdpSocket.received.clear();
    await tester.tap(find.text('Tab'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final keys = cdpSocket.received
        .where((m) => m['method'] == 'Input.dispatchKeyEvent')
        .toList();
    expect(keys.length, 2);
    expect(keys[0]['params']['key'], 'Tab');
    expect(keys[0]['params']['windowsVirtualKeyCode'], 9);
    expect(keys[1]['params']['type'], 'keyUp');
  });

  testWidgets('zoom in applies the zoom style, updates the label, '
      'and tapping the label resets it', (tester) async {
    await pumpTerminal(tester);
    await tester.tap(find.text('Browser'));
    await tester.pumpAndSettle();

    expect(find.text('100%'), findsOneWidget);
    cdpSocket.received.clear();
    await tester.tap(find.byTooltip('Zoom in'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('125%'), findsOneWidget);
    final zooms = cdpSocket.received
        .where((m) => m['method'] == 'Runtime.evaluate')
        .toList();
    expect(zooms.last['params']['expression'],
        "document.documentElement.style.zoom = '1.25'");

    await tester.tap(find.text('125%'));
    await tester.pumpAndSettle();

    expect(find.text('100%'), findsOneWidget);
    final resets = cdpSocket.received
        .where((m) => m['method'] == 'Runtime.evaluate')
        .toList();
    expect(resets.last['params']['expression'],
        "document.documentElement.style.zoom = '1.0'");
  });

  testWidgets('toggling back to Terminal shows the terminal area',
      (tester) async {
    await pumpTerminal(tester);
    await tester.tap(find.text('Browser'));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);

    // 'Terminal' also names the toolbar title — tap the toggle's
    // own Terminal segment, not the title.
    await tester.tap(find.descendant(
      of: find.byType(SegmentedButton<bool>),
      matching: find.text('Terminal'),
    ));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(Image), findsNothing);
    // The PTY session cannot start in tests (no native channel),
    // so the terminal area shows its honest error state — the
    // session itself was never stopped by switching panes.
    expect(find.text('Try again'), findsOneWidget);
  });
}
