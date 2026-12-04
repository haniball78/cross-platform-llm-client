import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:get/get.dart';

import 'agent_service.dart';

/// A guest-shell command runner, for tests to inject.
typedef GuestShellFn = Future<String> Function(
  String command, {
  int timeout,
});

/// A WebSocket connector, for tests to inject.
typedef SocketConnector = Future<WebSocket> Function(String url);

/// A plain HTTP GET, for tests to inject.
typedef HttpGetFn = Future<String> Function(Uri uri);

Future<String> _defaultHttpGet(Uri uri) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 2);
  try {
    final request = await client.getUrl(uri);
    final response =
        await request.close().timeout(const Duration(seconds: 3));
    return await response.transform(utf8.decoder).join();
  } finally {
    client.close();
  }
}

/// One Chrome DevTools Protocol connection: JSON-RPC over a
/// WebSocket, with incrementing ids. Events (Page.loadEventFired and
/// friends) are ignored — only the reply matching a sent id
/// completes a call. Pure Dart (dart:io only) — unit-testable
/// against a fake WebSocket server.
class CdpClient {
  CdpClient(this._socket) {
    _socket.listen(
      _onMessage,
      onError: (_) => _failAll('CDP socket error'),
      onDone: () => _failAll('CDP socket closed'),
    );
  }

  final WebSocket _socket;
  int _nextId = 1;
  final Map<int, Completer<Map<String, dynamic>>> _pending = {};
  bool _closed = false;

  bool get isClosed => _closed;

  /// Sends one CDP call and awaits the reply with the same id.
  /// Throws [CdpException] when Chrome answers with an error, and
  /// [TimeoutException] after 15 s without a reply.
  Future<Map<String, dynamic>> send(
    String method, [
    Map<String, dynamic>? params,
  ]) {
    if (_closed) throw const CdpException('CDP socket is closed');
    final id = _nextId++;
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = completer;
    _socket.add(jsonEncode({
      'id': id,
      'method': method,
      'params': params ?? const {},
    }));
    return completer.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        _pending.remove(id);
        throw TimeoutException('CDP $method timed out');
      },
    );
  }

  void _onMessage(dynamic data) {
    final decoded = jsonDecode(data as String);
    if (decoded is! Map<String, dynamic>) return;
    final id = decoded['id'];
    if (id is int && _pending.containsKey(id)) {
      final completer = _pending.remove(id)!;
      final error = decoded['error'];
      if (error is Map<String, dynamic>) {
        completer.completeError(CdpException(
            '${error['message'] ?? 'CDP error'} (${error['code'] ?? '?'})'));
      } else {
        completer.complete(decoded);
      }
    }
    // Anything without a pending id is an event — ignored.
  }

  void _failAll(String reason) {
    _closed = true;
    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(CdpException(reason));
      }
    }
    _pending.clear();
  }

  Future<void> close() async {
    _closed = true;
    _failAll('CDP socket closed');
    await _socket.close();
  }
}

class CdpException implements Exception {
  const CdpException(this.message);
  final String message;

  @override
  String toString() => 'CdpException: $message';
}

/// The in-app browser: a headless Chromium running in the Linux
/// guest, driven over Chrome DevTools Protocol and shown as a
/// screenshot in the Terminal tab's Browser pane. The agent drives
/// the same browser through its guestBrowser* tools — it never sees
/// the image, only the text dump ([dump]).
///
/// Chromium is launched through the agent's pipe session
/// ([AgentService.guestShell]) with `nohup ... &`, so it survives
/// the call returning. A guest session TIMEOUT restarts the session
/// underneath — the service therefore re-launches Chromium on CDP
/// failure instead of assuming it stays up.
///
/// Ubuntu 22.04's `chromium-browser` package is a snap wrapper on
/// some installs, and snap does not work under proot — so "installed"
/// is proven by running `<binary> --version` and requiring a real
/// Chromium version string, never by `command -v` alone. An install
/// that leaves a snap stub behind reports failure honestly instead
/// of pretending the browser works.
class GuestBrowserService extends GetxService {
  GuestBrowserService({
    GuestShellFn? guestShell,
    SocketConnector? connectSocket,
    HttpGetFn? httpGet,
    int cdpPort = 9222,
    String cdpHost = '127.0.0.1',
  })  : _guestShell = guestShell ?? _defaultGuestShell,
        _connectSocket = connectSocket ?? WebSocket.connect,
        _httpGet = httpGet ?? _defaultHttpGet,
        _cdpPort = cdpPort,
        _cdpHost = cdpHost;

  static Future<String> _defaultGuestShell(
    String command, {
    int timeout = 30,
  }) {
    if (!Get.isRegistered<AgentService>()) {
      return Future.value(
          'guestShell failed: agent service is not available');
    }
    return Get.find<AgentService>()
        .guestShell(command, timeout: timeout);
  }

  /// The fixed page size: every screenshot is 1280×800 and every
  /// click coordinate is in this space.
  static const int pageWidth = 1280;
  static const int pageHeight = 800;

  /// The DevTools HTTP port Chromium listens on, in the guest.
  static const int defaultCdpPort = 9222;

  /// Candidate browser binaries, in preference order. The apt
  /// package is `chromium-browser` (probe 2026-12-04: candidate
  /// 1:85.0.4183.83-0ubuntu2, jammy-updates/universe arm64).
  /// google-chrome-stable is NOT in the guest's lists (jammy arm64)
  /// and the Chrome .deb is amd64 — never used here.
  static const List<String> chromeBinaries = [
    'chromium-browser',
    'chromium',
    'google-chrome-stable',
    'google-chrome',
  ];

  /// Milliseconds the page gets to settle after a navigation before
  /// the screenshot is taken.
  static const int navigateSettleMs = 600;

  /// How many times the CDP endpoint is polled while Chromium
  /// starts, one second apart.
  static const int cdpPollAttempts = 20;

  final GuestShellFn _guestShell;
  final SocketConnector _connectSocket;
  final HttpGetFn _httpGet;
  final int _cdpPort;
  final String _cdpHost;

  /// True once Chromium's binary was proven to run (a real
  /// `--version` string, not a snap stub).
  final chromeInstalled = false.obs;

  /// True while the apt install is running.
  final installing = false.obs;

  /// The install's status line, and the honest failure reason when
  /// an install leaves a binary that does not run.
  final installMessage = ''.obs;

  /// True while Chromium is starting.
  final starting = false.obs;

  /// The page's current URL (empty until the first navigation).
  final currentUrl = ''.obs;

  /// True while a navigation is in flight.
  final loading = false.obs;

  /// The latest screenshot, or null before the first one. Held in
  /// memory only — never stored in chat or Hive.
  final screenshot = Rxn<Uint8List>();

  /// The last browser error, shown in the Browser pane's status
  /// line. Empty when there is nothing to report.
  final statusMessage = ''.obs;

  String? _chromeBinary;
  CdpClient? _client;
  bool _chromeProbed = false;

  /// True when the agent may use the browser tools: Chromium is
  /// proven installed AND its DevTools endpoint answers. Fail-closed
  /// and cheap (one localhost GET) — [AgentService.toolAvailability]
  /// reads this fresh on every run. The endpoint probe is the ground
  /// truth: a running Chromium is what makes the tools usable, not
  /// a cached flag.
  Future<bool> get isReady async {
    if (!chromeInstalled.value) return false;
    return _cdpReachable();
  }

  /// Proves Chromium is installed by running the binary's
  /// `--version` and requiring a real version string. `command -v`
  /// alone is not proof: the jammy transitional package installs a
  /// snap wrapper that exists as a file but cannot run under proot.
  Future<bool> probeChromeInstalled() async {
    for (final bin in chromeBinaries) {
      final which = _parseGuestResult(
          await _guestShell('command -v $bin 2>/dev/null'));
      if (which.exitCode != 0 || which.output.trim().isEmpty) continue;
      final version =
          _parseGuestResult(await _guestShell('$bin --version 2>&1'));
      final out = version.output;
      if (version.exitCode == 0 &&
          (out.contains('Chromium') || out.contains('Google Chrome'))) {
        _chromeBinary = bin;
        chromeInstalled.value = true;
        _chromeProbed = true;
        return true;
      }
    }
    _chromeBinary = null;
    chromeInstalled.value = false;
    _chromeProbed = true;
    return false;
  }

  /// Installs Chromium from apt and proves the result by running
  /// the binary. The probe said no `apt-get update` is needed (the
  /// candidate is already in the lists). Returns false — with
  /// [installMessage] saying why — when apt fails OR when the
  /// install leaves a binary that does not run (a snap stub).
  Future<bool> installChrome() async {
    if (installing.value) return false;
    installing.value = true;
    installMessage.value = 'Installing Chromium…';
    try {
      final result = _parseGuestResult(await _guestShell(
        'DEBIAN_FRONTEND=noninteractive apt-get install -y '
        'chromium-browser',
        timeout: 120,
      ));
      if (result.exitCode != 0) {
        final firstLine = result.output.trim().split('\n').firstOrNull ??
            'apt failed';
        installMessage.value =
            'Install failed (apt exit ${result.exitCode}): $firstLine';
        return false;
      }
      final ok = await probeChromeInstalled();
      if (!ok) {
        installMessage.value = 'Installed, but the browser binary does '
            'not run — this looks like a snap stub, which cannot run '
            'under proot. The browser is not usable.';
        return false;
      }
      installMessage.value = '';
      return true;
    } finally {
      installing.value = false;
    }
  }

  /// Prepares the Browser pane: proves Chromium is installed (once),
  /// then starts it when it is not already running. Cheap to call
  /// again — a running browser is left alone and only the screenshot
  /// is refreshed.
  Future<bool> prepare() async {
    if (!_chromeProbed && !chromeInstalled.value) {
      if (!await probeChromeInstalled()) {
        statusMessage.value = 'Browser is not installed';
        return false;
      }
    }
    if (_client != null && await _cdpReachable()) {
      await refreshScreenshot();
      return true;
    }
    return ensureStarted();
  }

  /// Starts Chromium (launching it in the guest when needed) and
  /// connects the CDP client. Returns false — with [statusMessage]
  /// saying why — when Chromium never answers. Retries the launch
  /// once with `--single-process` when the zygote fails under
  /// proot. Never assumes a previous launch is still up.
  Future<bool> ensureStarted() async {
    if (_client != null && await _cdpReachable()) return true;
    await _disconnect();
    if (_chromeBinary == null && !chromeInstalled.value) {
      if (!await probeChromeInstalled()) {
        statusMessage.value = 'Browser is not installed';
        return false;
      }
    }
    final bin = _chromeBinary;
    if (bin == null) {
      statusMessage.value = 'Browser is not installed';
      return false;
    }
    starting.value = true;
    try {
      for (final extraFlags in <String>['', ' --single-process']) {
        await _launchChromium(bin, extraFlags);
        if (await _pollCdpReady() && await _connectPage()) {
          statusMessage.value = '';
          await refreshScreenshot();
          return true;
        }
      }
      statusMessage.value = 'Chromium did not answer on port $_cdpPort';
      return false;
    } finally {
      starting.value = false;
    }
  }

  Future<void> _launchChromium(String bin, String extraFlags) async {
    await _guestShell(
      'nohup $bin --headless=new --remote-debugging-port=$_cdpPort '
      '--no-sandbox --disable-gpu --disable-dev-shm-usage$extraFlags '
      '--window-size=$pageWidth,$pageHeight '
      '--user-data-dir=/home/agent/.chrome '
      'about:blank >/home/agent/.chrome.log 2>&1 & echo started',
    );
  }

  Future<bool> _pollCdpReady() async {
    for (var i = 0; i < cdpPollAttempts; i++) {
      if (await _cdpReachable()) return true;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    return false;
  }

  Future<bool> _cdpReachable() async {
    try {
      final body = await _httpGet(_cdpUri('/json/version'))
          .timeout(const Duration(seconds: 1));
      return body.contains('webSocketDebuggerUrl');
    } catch (_) {
      return false;
    }
  }

  Future<bool> _connectPage() async {
    try {
      final listBody = await _httpGet(_cdpUri('/json/list'))
          .timeout(const Duration(seconds: 3));
      final targets = jsonDecode(listBody);
      String? wsUrl;
      String? pageUrl;
      if (targets is List) {
        for (final target in targets) {
          if (target is Map<String, dynamic> &&
              target['type'] == 'page') {
            wsUrl = target['webSocketDebuggerUrl'] as String?;
            pageUrl = target['url'] as String?;
            break;
          }
        }
      }
      wsUrl ??= await _createPageTarget();
      if (wsUrl == null) return false;
      final socket = await _connectSocket(wsUrl);
      _client = CdpClient(socket);
      await _client!.send('Page.enable');
      if (pageUrl != null && pageUrl.isNotEmpty) {
        currentUrl.value = pageUrl;
      }
      return true;
    } catch (_) {
      await _disconnect();
      return false;
    }
  }

  /// Opens a fresh blank page target when the browser has none
  /// (headless=new usually already has one).
  Future<String?> _createPageTarget() async {
    try {
      final body = await _httpGet(
        _cdpUri('/json/new').replace(
          queryParameters: {'url': 'about:blank'},
        ),
      ).timeout(const Duration(seconds: 3));
      final target = jsonDecode(body);
      if (target is Map<String, dynamic>) {
        return target['webSocketDebuggerUrl'] as String?;
      }
    } catch (_) {}
    return null;
  }

  Uri _cdpUri(String path) =>
      Uri.parse('http://$_cdpHost:$_cdpPort$path');

  Future<void> _disconnect() async {
    final client = _client;
    _client = null;
    if (client != null) await client.close();
  }

  /// One CDP call. When the socket is gone — a guest session
  /// TIMEOUT restarts the session underneath — the browser is
  /// re-launched once and the call is retried once, then the
  /// failure is thrown to the caller (which turns it into text).
  Future<Map<String, dynamic>> _send(
    String method, [
    Map<String, dynamic>? params,
  ]) async {
    var client = _client;
    if (client == null || client.isClosed) {
      if (!await ensureStarted()) {
        throw const CdpException('Browser is not running');
      }
      client = _client;
      if (client == null) {
        throw const CdpException('Browser is not running');
      }
    }
    try {
      return await client.send(method, params);
    } catch (_) {
      await _disconnect();
      if (!await ensureStarted()) rethrow;
      final retry = _client;
      if (retry == null) {
        throw const CdpException('Browser is not running');
      }
      return retry.send(method, params);
    }
  }

  /// Opens [rawUrl] (a missing scheme becomes https://) and
  /// refreshes the screenshot so the user sees the new page.
  Future<String> navigate(String rawUrl) async {
    final url = normalizeUrl(rawUrl);
    loading.value = true;
    try {
      await _send('Page.navigate', {'url': url});
      currentUrl.value = url;
      await Future<void>.delayed(
          const Duration(milliseconds: navigateSettleMs));
      await refreshScreenshot();
      return 'Opened $url';
    } on CdpException catch (e) {
      return 'Browser navigate failed: ${e.message}';
    } on TimeoutException {
      return 'Browser navigate failed: the browser did not answer';
    } finally {
      loading.value = false;
    }
  }

  /// Clicks at page coordinates (1280×800 space).
  Future<String> click(int x, int y) async {
    try {
      await _send('Input.dispatchMouseEvent', {
        'type': 'mousePressed',
        'x': x,
        'y': y,
        'button': 'left',
        'clickCount': 1,
      });
      await _send('Input.dispatchMouseEvent', {
        'type': 'mouseReleased',
        'x': x,
        'y': y,
        'button': 'left',
        'clickCount': 1,
      });
      await refreshScreenshot();
      return 'Clicked ($x, $y)';
    } on CdpException catch (e) {
      return 'Browser click failed: ${e.message}';
    } on TimeoutException {
      return 'Browser click failed: the browser did not answer';
    }
  }

  /// Types [text] into the focused field.
  Future<String> typeText(String text) async {
    try {
      await _send('Input.insertText', {'text': text});
      await refreshScreenshot();
      final shown = text.length > 60 ? '${text.substring(0, 60)}…' : text;
      return 'Typed "$shown"';
    } on CdpException catch (e) {
      return 'Browser type failed: ${e.message}';
    } on TimeoutException {
      return 'Browser type failed: the browser did not answer';
    }
  }

  /// Presses Enter or Backspace (the only keys the browser needs).
  Future<String> pressKey(String key) async {
    final int code;
    switch (key) {
      case 'Enter':
        code = 13;
      case 'Backspace':
        code = 8;
      default:
        return 'Browser key failed: only Enter and Backspace are '
            'supported';
    }
    try {
      for (final type in ['rawKeyDown', 'keyUp']) {
        await _send('Input.dispatchKeyEvent', {
          'type': type,
          'key': key,
          'code': key,
          'windowsVirtualKeyCode': code,
        });
      }
      await refreshScreenshot();
      return 'Pressed $key';
    } on CdpException catch (e) {
      return 'Browser key failed: ${e.message}';
    } on TimeoutException {
      return 'Browser key failed: the browser did not answer';
    }
  }

  /// Scrolls the page vertically by [dy] pixels (negative scrolls
  /// up, like a wheel event).
  Future<String> scrollBy(int dy) async {
    try {
      await _send('Input.dispatchMouseEvent', {
        'type': 'mouseWheel',
        'x': pageWidth ~/ 2,
        'y': pageHeight ~/ 2,
        'deltaX': 0,
        'deltaY': dy,
      });
      await refreshScreenshot();
      return 'Scrolled by $dy';
    } on CdpException catch (e) {
      return 'Browser scroll failed: ${e.message}';
    } on TimeoutException {
      return 'Browser scroll failed: the browser did not answer';
    }
  }

  /// Goes back in history.
  Future<String> goBack() async {
    try {
      final result = await _send('Page.goBack');
      await refreshScreenshot();
      return result['result'] == false
          ? 'Nothing to go back to'
          : 'Went back';
    } on CdpException catch (e) {
      return 'Browser back failed: ${e.message}';
    } on TimeoutException {
      return 'Browser back failed: the browser did not answer';
    }
  }

  /// Goes forward in history.
  Future<String> goForward() async {
    try {
      final result = await _send('Page.goForward');
      await refreshScreenshot();
      return result['result'] == false
          ? 'Nothing to go forward to'
          : 'Went forward';
    } on CdpException catch (e) {
      return 'Browser forward failed: ${e.message}';
    } on TimeoutException {
      return 'Browser forward failed: the browser did not answer';
    }
  }

  /// Reloads the current page.
  Future<String> reload() async {
    try {
      await _send('Page.reload');
      await Future<void>.delayed(
          const Duration(milliseconds: navigateSettleMs));
      await refreshScreenshot();
      return 'Reloaded';
    } on CdpException catch (e) {
      return 'Browser reload failed: ${e.message}';
    } on TimeoutException {
      return 'Browser reload failed: the browser did not answer';
    }
  }

  /// The page as text: title, URL, and every visible clickable
  /// element with its page coordinates — the same shape as
  /// dumpScreen, so the model clicks by coordinates. The agent
  /// never sees the image; this is its eyes.
  Future<String> dump() async {
    try {
      final result = await _send('Runtime.evaluate', {
        'expression': _dumpScript,
        'returnByValue': true,
      });
      final value = result['result']?['result']?['value'] as String?;
      if (value == null || value.isEmpty) {
        return 'Browser is empty — no page loaded.';
      }
      final parsed = jsonDecode(value);
      if (parsed is! Map<String, dynamic>) {
        return 'Browser dump failed: unexpected page data';
      }
      final title = '${parsed['title'] ?? ''}';
      final url = '${parsed['url'] ?? ''}';
      if (url.isNotEmpty) currentUrl.value = url;
      final buffer = StringBuffer('Page: $title — $url\n');
      final elements = parsed['elements'];
      if (elements is List && elements.isEmpty) {
        buffer.write('No clickable elements on this page.');
      } else if (elements is List) {
        for (final el in elements) {
          if (el is! Map<String, dynamic>) continue;
          buffer.writeln(
            '* ${el['text']} (${el['x']},${el['y']},${el['w']},${el['h']})',
          );
        }
      }
      return buffer.toString().trim();
    } on CdpException catch (e) {
      return 'Browser dump failed: ${e.message}';
    } on TimeoutException {
      return 'Browser dump failed: the browser did not answer';
    }
  }

  /// Takes a fresh screenshot into [screenshot]. Never throws.
  Future<bool> refreshScreenshot() async {
    try {
      final result = await _send('Page.captureScreenshot', {
        'format': 'png',
      });
      final data = result['result']?['data'] as String?;
      if (data == null || data.isEmpty) return false;
      screenshot.value = base64Decode(data);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// A URL with no scheme gets https:// (the address bar's rule).
  static String normalizeUrl(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return 'about:blank';
    if (trimmed.startsWith('http://') ||
        trimmed.startsWith('https://') ||
        trimmed.startsWith('about:') ||
        trimmed.startsWith('file://')) {
      return trimmed;
    }
    return 'https://$trimmed';
  }

  /// Maps a tap on the displayed screenshot to page coordinates.
  /// The image is shown with BoxFit.contain in a [widgetWidth] ×
  /// [widgetHeight] box, so the displayed image is centered with
  /// letterboxing on the shorter side. Pure — unit-tested.
  static ({int x, int y}) mapTapToPage(
    double widgetWidth,
    double widgetHeight,
    double tapX,
    double tapY,
  ) {
    final scale = math.min(
      widgetWidth / pageWidth,
      widgetHeight / pageHeight,
    );
    final displayedW = pageWidth * scale;
    final displayedH = pageHeight * scale;
    final offsetX = (widgetWidth - displayedW) / 2;
    final offsetY = (widgetHeight - displayedH) / 2;
    final x =
        ((tapX - offsetX) / scale).round().clamp(0, pageWidth - 1);
    final y =
        ((tapY - offsetY) / scale).round().clamp(0, pageHeight - 1);
    return (x: x, y: y);
  }

  /// Splits a guestShell result ('exit=<code>\n<output>', or a
  /// failure line) into its exit code and body. Pure — unit-tested
  /// through the probe tests.
  static ({int exitCode, String output}) _parseGuestResult(
    String result,
  ) {
    if (result.startsWith('exit=')) {
      final firstLineEnd = result.indexOf('\n');
      final codeText = firstLineEnd < 0
          ? result.substring(5)
          : result.substring(5, firstLineEnd);
      final code = int.tryParse(codeText.trim()) ?? -1;
      final output = firstLineEnd < 0 ? '' : result.substring(firstLineEnd + 1);
      return (exitCode: code, output: output);
    }
    return (exitCode: -1, output: result);
  }

  /// The DOM dump: every visible clickable element — links, buttons,
  /// inputs, selects, textareas, role=button — with trimmed text
  /// (80 chars) and bounding box, capped at 100 elements. Returns
  /// a JSON string: {title, url, elements:[{text,x,y,w,h,tag}]}.
  static const String _dumpScript = '''
(() => {
  const els = [...document.querySelectorAll(
      'a,button,input,select,textarea,[role=button]')];
  const out = [];
  for (const el of els) {
    const r = el.getBoundingClientRect();
    if (r.width <= 0 || r.height <= 0) continue;
    const style = getComputedStyle(el);
    if (style.visibility === 'hidden' || style.display === 'none') {
      continue;
    }
    let text = (el.innerText || el.value ||
        el.getAttribute('aria-label') ||
        el.getAttribute('placeholder') || '')
        .trim().replace(/\\s+/g, ' ');
    if (text.length > 80) text = text.slice(0, 80);
    out.push({text: text, x: Math.round(r.x), y: Math.round(r.y),
        w: Math.round(r.width), h: Math.round(r.height),
        tag: el.tagName.toLowerCase()});
    if (out.length >= 100) break;
  }
  return JSON.stringify({title: document.title, url: location.href,
      elements: out});
})()''';

  @override
  void onClose() {
    _disconnect();
    super.onClose();
  }
}
