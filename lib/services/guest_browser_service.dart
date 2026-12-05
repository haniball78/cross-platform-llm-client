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

  /// Server→client CDP events (Page.frameNavigated and friends)
  /// go here when set; null means events are ignored, as before.
  /// The handler must never throw: a throw inside the socket
  /// listener would fail the whole connection, so _onMessage
  /// guards the call.
  void Function(Map<String, dynamic> event)? onEvent;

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
    } else {
      // Anything without a pending id is an event: route it to
      // the handler when one is set, guarded so a handler bug
      // can never fail the socket.
      final method = decoded['method'];
      if (method is String) {
        try {
          onEvent?.call(decoded);
        } catch (_) {
          // A broken handler must not kill the connection.
        }
      }
    }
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
/// Ubuntu 22.04's stock `chromium-browser` package is a snap
/// wrapper, and snap does not work under proot — so "installed"
/// is proven by running `<binary> --version` and requiring a real
/// Chromium version string, never by `command -v` alone. An install
/// that leaves a snap stub behind reports failure honestly instead
/// of pretending the browser works. The install itself comes from
/// the saiarcot895/chromium-beta PPA, which publishes a real arm64
/// `chromium-browser` for jammy (device-proven 2026-12-04:
/// 1:107.0.5304.62); a plain `apt-get install` is never offered,
/// because it can only ever install the stub again.
class GuestBrowserService extends GetxService {
  GuestBrowserService({
    GuestShellFn? guestShell,
    SocketConnector? connectSocket,
    HttpGetFn? httpGet,
    int cdpPort = 9222,
    String cdpHost = '127.0.0.1',
    Duration installPollInterval = const Duration(seconds: 5),
    int installPollMaxAttempts = 180,
  })  : _guestShell = guestShell ?? _defaultGuestShell,
        _connectSocket = connectSocket ?? WebSocket.connect,
        _httpGet = httpGet ?? _defaultHttpGet,
        _cdpPort = cdpPort,
        _cdpHost = cdpHost,
        _installPollInterval = installPollInterval,
        _installPollMaxAttempts = installPollMaxAttempts;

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

  /// Candidate browser binaries, in preference order. The package
  /// is `chromium-browser` from the saiarcot895/chromium-beta PPA
  /// (real arm64 binary; the stock jammy package is only a snap
  /// wrapper). google-chrome-stable is NOT in the guest's lists
  /// (jammy arm64) and the Chrome .deb is amd64 — never used here.
  static const List<String> chromeBinaries = [
    'chromium-browser',
    'chromium',
    'google-chrome-stable',
    'google-chrome',
  ];

  /// Where the PPA installer script, its log, and its exit-code
  /// marker live in the guest. The install runs detached (it takes
  /// ~10 minutes, far beyond the guestShell cap), so the done
  /// marker is how the poll knows it finished.
  static const String installScriptPath =
      '/home/agent/install-chromium.sh';
  static const String installLogPath =
      '/home/agent/.chrome-install.log';
  static const String installDonePath =
      '/home/agent/.chrome-install.done';

  /// The PPA that publishes a real arm64 `chromium-browser` for
  /// jammy. Verified in the guest 2026-12-04: candidate
  /// 1:107.0.5304.62-0ubuntu1~ppa1~22.04.1, key fingerprint
  /// 4B2F369E32D934F066ACB0C3F6C3EADDA7D08424.
  static const String chromiumPpa = 'ppa:saiarcot895/chromium-beta';

  /// Milliseconds the page gets to settle after a navigation before
  /// the screenshot is taken.
  static const int navigateSettleMs = 600;

  /// How many times the CDP endpoint is polled while Chromium
  /// starts, one second apart. Fresh --headless=new instances
  /// usually answer in ~2 s, but DevTools starts are sometimes
  /// much slower under proot (a running instance held the port
  /// without answering for minutes, 2026-12-04) — 45 s costs
  /// nothing when the server is fast, because the loop exits on
  /// the first success.
  static const int cdpPollAttempts = 45;

  final GuestShellFn _guestShell;
  final SocketConnector _connectSocket;
  final HttpGetFn _httpGet;
  final int _cdpPort;
  final String _cdpHost;
  final Duration _installPollInterval;
  final int _installPollMaxAttempts;

  /// True once Chromium's binary was proven to run (a real
  /// `--version` string, not a snap stub).
  final chromeInstalled = false.obs;

  /// True while the PPA install is running.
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
  /// and cheap (one localhost GET). A passive read only — the agent
  /// path does not use this to decide (it starts Chromium on demand
  /// via [ensureStarted]); the Browser pane and tests read it to
  /// tell a running browser from a dead one. The endpoint probe is
  /// the ground truth: a running Chromium is what makes the tools
  /// usable, not a cached flag.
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
        // A proven install clears a stale status: prepare() at pane
        // open may have set "Browser is not installed" before the
        // install ran (live proof 2026-12-04 — the line stayed wrong
        // until "Start browser" was pressed).
        statusMessage.value = '';
        return true;
      }
    }
    _chromeBinary = null;
    chromeInstalled.value = false;
    _chromeProbed = true;
    return false;
  }

  /// Installs a real Chromium from the saiarcot895/chromium-beta
  /// PPA and proves the result by running the binary. The stock
  /// Ubuntu package is only a snap wrapper that cannot run under
  /// proot (device-proven 2026-12-04), so a plain `apt-get install`
  /// is never attempted: the PPA install replaces the stub, and a
  /// proven stub is never re-offered as an install path.
  ///
  /// The full install takes ~10 minutes, far beyond the 120 s
  /// guestShell cap, so it runs detached (nohup) and is polled
  /// for its done marker; the probe afterwards is the proof.
  /// Returns false — with [installMessage] saying why — when the
  /// installer fails, when it is still running after the poll
  /// budget, OR when the install leaves a binary that does not
  /// run (a snap stub).
  Future<bool> installChrome() async {
    if (installing.value) return false;
    installing.value = true;
    installMessage.value = 'Installing Chromium…';
    try {
      // Clear any stale marker/log from a previous attempt first,
      // so the poll below can only see THIS run's marker.
      await _guestShell('rm -f $installDonePath $installLogPath');
      // The installer script, written with printf so the whole
      // thing is one guestShell call (no heredoc through the pipe
      // session). The subshell's `set -e` stops at the first
      // failing step, so a failed PPA add can never fall through
      // to an apt install of the stock snap stub.
      final scriptLines = <String>[
        '#!/bin/bash',
        'export DEBIAN_FRONTEND=noninteractive',
        'rm -f $installDonePath',
        '( set -e',
        '  command -v add-apt-repository >/dev/null 2>&1 || '
            'apt-get install -y software-properties-common',
        '  add-apt-repository -y $chromiumPpa',
        '  apt-get install -y chromium-browser',
        ') > $installLogPath 2>&1',
        'echo \$? > $installDonePath',
      ];
      final write = _parseGuestResult(await _guestShell(
        "printf '%s\\n' ${scriptLines.map((l) => "'$l'").join(' ')} "
        '> $installScriptPath',
      ));
      if (write.exitCode != 0) {
        installMessage.value = 'Install failed: could not write the '
            'installer script (exit ${write.exitCode})';
        return false;
      }
      final launch = _parseGuestResult(await _guestShell(
        'nohup bash $installScriptPath >/dev/null 2>&1 & echo started',
      ));
      if (launch.exitCode != 0) {
        installMessage.value = 'Install failed: could not start the '
            'installer (exit ${launch.exitCode})';
        return false;
      }
      final code = await _pollInstallDone();
      if (code == null) {
        installMessage.value = 'Install is still running — the '
            'installer keeps running in the guest; wait a few '
            'minutes and tap Install again.';
        return false;
      }
      if (code != 0) {
        final tail = _parseGuestResult(await _guestShell(
            'tail -1 $installLogPath 2>/dev/null'));
        final reason = tail.output.trim().isEmpty
            ? 'installer exit $code'
            : tail.output.trim();
        installMessage.value =
            'Install failed (installer exit $code): $reason';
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

  /// Polls for the detached installer's done marker and returns
  /// its exit code, or null when the poll budget runs out. The
  /// installer's log tail is shown as progress every ~30 s so
  /// the UI does not sit on a bare "Installing…" for ten minutes.
  Future<int?> _pollInstallDone() async {
    for (var i = 0; i < _installPollMaxAttempts; i++) {
      final marker = _parseGuestResult(
          await _guestShell('cat $installDonePath 2>/dev/null'));
      final code = int.tryParse(marker.output.trim());
      if (code != null) return code;
      if (i % 6 == 5) {
        final tail = _parseGuestResult(await _guestShell(
            'tail -1 $installLogPath 2>/dev/null'));
        final line = tail.output.trim();
        if (line.isNotEmpty) {
          installMessage.value = 'Installing Chromium… $line';
        }
      }
      await Future.delayed(_installPollInterval);
    }
    return null;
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
      final client = CdpClient(socket);
      client.onEvent = _onCdpEvent;
      _client = client;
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

  /// Keeps the pane address bar honest when the page navigates
  /// without a service call — a link click, a JS navigation, a
  /// redirect. Page.enable is already on, so Page.frameNavigated
  /// arrives for every main-frame commit; only the main frame
  /// (no parentId) updates currentUrl, and chrome-error pages
  /// are skipped so a failed navigation keeps the target URL
  /// navigate() already set. Costs nothing per click: no settle,
  /// no extra evaluate — the event arrives exactly when the
  /// navigation commits, which a cheap immediate re-read after
  /// the click cannot see (the commit is asynchronous; that is
  /// why goBack/goForward wait the settle first).
  void _onCdpEvent(Map<String, dynamic> event) {
    if (event['method'] != 'Page.frameNavigated') return;
    final params = event['params'];
    if (params is! Map<String, dynamic>) return;
    final frame = params['frame'];
    if (frame is! Map<String, dynamic>) return;
    if (frame['parentId'] != null) return;
    final url = frame['url'];
    if (url is! String || url.isEmpty) return;
    if (url.startsWith('chrome-error://')) return;
    currentUrl.value = url;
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
  /// A failed navigation still lands somewhere: Chromium shows a
  /// chrome-error page with the error code in its body text, but
  /// the old code reported 'Opened <url>' either way — so the
  /// agent described a page that never loaded (live proof
  /// 2026-12-04: duckduckgo.com navigated to chrome-error, the
  /// agent confabulated a DDG homepage). The error code is surfaced
  /// instead; the first line carries 'failed', so the step fails
  /// honestly instead of passing on a black page.
  Future<String> navigate(String rawUrl) async {
    final url = normalizeUrl(rawUrl);
    loading.value = true;
    try {
      await _send('Page.navigate', {'url': url});
      currentUrl.value = url;
      await Future<void>.delayed(
          const Duration(milliseconds: navigateSettleMs));
      final info = await _currentPageInfo();
      if (info != null && info.url.startsWith('chrome-error://')) {
        final lines = info.text
            .split('\n')
            .map((l) => l.trim())
            .where((l) => l.isNotEmpty)
            .toList();
        final code = lines.firstWhere(
          (l) => l.startsWith('ERR_'),
          orElse: () => lines.isEmpty ? '' : lines.first,
        );
        await refreshScreenshot();
        return code.isEmpty
            ? 'Opened $url — the page failed to load (browser error)'
            : 'Opened $url — the page failed to load '
                '(browser error: $code)';
      }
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

  /// The live page URL + visible body text, or null when the page
  /// does not answer. Never throws: a failed read leaves navigate
  /// on its plain 'Opened <url>' result.
  Future<({String url, String text})?> _currentPageInfo() async {
    try {
      final result = await _send('Runtime.evaluate', {
        'expression': 'JSON.stringify({url: location.href, text: '
            '(document.body ? document.body.innerText : "")'
            '.slice(0, 500)})',
        'returnByValue': true,
      });
      final value = result['result']?['result']?['value'] as String?;
      if (value == null || value.isEmpty) return null;
      final parsed = jsonDecode(value);
      if (parsed is! Map<String, dynamic>) return null;
      return (
        url: '${parsed['url'] ?? ''}',
        text: '${parsed['text'] ?? ''}',
      );
    } catch (_) {
      return null;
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

  /// Presses one of the four keys the browser pane offers: Enter
  /// (submit a form), Tab (move between fields), Escape (dismiss
  /// a dialog) and Backspace (delete). Sent as rawKeyDown + keyUp
  /// with the standard virtual-key codes, the same Input
  /// dispatch the pane's tap/scroll path already uses.
  Future<String> pressKey(String key) async {
    final int code;
    switch (key) {
      case 'Enter':
        code = 13;
      case 'Tab':
        code = 9;
      case 'Escape':
        code = 27;
      case 'Backspace':
        code = 8;
      default:
        return 'Browser key failed: only Enter, Tab, Escape and '
            'Backspace are supported';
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

  /// Zooms the page view to [factor] (1.0 = 100%).
  ///
  /// CSS zoom on the document element, applied through
  /// Runtime.evaluate — the same proven call the dump and the
  /// history navigation use. No new CDP method is invented:
  /// Emulation.setPageScaleFactor was NOT used — it is unproven
  /// in this tree, and a wrong CDP method name fails at runtime
  /// with -32601 (the Page.goBack lesson). Taps keep mapping
  /// correctly with zoom: clicks are dispatched at page-viewport
  /// coordinates and the browser hit-tests against the zoomed
  /// layout, so the element shown at a tapped point is the one
  /// that gets clicked and [mapTapToPage] needs no change. The
  /// factor is clamped to 0.5–2.0; a navigation loads a fresh
  /// document and drops the style, so the pane resets its factor
  /// when the URL changes.
  Future<String> setZoom(double factor) async {
    final f = factor.clamp(0.5, 2.0);
    try {
      await _send('Runtime.evaluate', {
        'expression': "document.documentElement.style.zoom = '$f'",
        'returnByValue': true,
      });
      await refreshScreenshot();
      return 'Zoom ${(f * 100).round()}%';
    } on CdpException catch (e) {
      return 'Browser zoom failed: ${e.message}';
    } on TimeoutException {
      return 'Browser zoom failed: the browser did not answer';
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
  ///
  /// Page.goBack is NOT a CDP method — live proof 2026-12-04: the
  /// device answered -32601 Method not found for it (and the same
  /// for Page.goForward). History navigation goes through
  /// Runtime.evaluate('history.back()') instead. Whether there is
  /// anything to go back to is read from history.length first:
  /// length <= 1 means a single-entry session, so there is
  /// certainly no back entry. A length that cannot be read is
  /// treated as unknown and the navigation is attempted anyway —
  /// failing to read the length must not block a navigation that
  /// might work.
  Future<String> goBack() async {
    try {
      final length = await _historyLength();
      if (length != null && length <= 1) {
        return 'Nothing to go back to';
      }
      await _send('Runtime.evaluate', {
        'expression': 'history.back()',
        'returnByValue': true,
      });
      // History navigation commits asynchronously, so the live URL
      // is read after the same settle navigate() waits — otherwise
      // the pane keeps showing the old URL (the address bar
      // follows currentUrl, which nothing else refreshes here). A
      // failed read leaves the old label: never worse than today.
      await Future<void>.delayed(
          const Duration(milliseconds: navigateSettleMs));
      await refreshScreenshot();
      final backInfo = await _currentPageInfo();
      if (backInfo != null && backInfo.url.isNotEmpty) {
        currentUrl.value = backInfo.url;
      }
      return 'Went back';
    } on CdpException catch (e) {
      return 'Browser back failed: ${e.message}';
    } on TimeoutException {
      return 'Browser back failed: the browser did not answer';
    }
  }

  /// Goes forward in history.
  ///
  /// Same shape as [goBack]: Page.goForward is not a CDP method
  /// either (same -32601 device proof), so this evaluates
  /// history.forward(). The history.length gate is approximate
  /// here — the length cannot tell the current position, so a
  /// length > 1 may still mean "already at the end". Only
  /// length <= 1 is certain: a single-entry session has no
  /// forward entry either. Otherwise the navigation is attempted
  /// and reported.
  Future<String> goForward() async {
    try {
      final length = await _historyLength();
      if (length != null && length <= 1) {
        return 'Nothing to go forward to';
      }
      await _send('Runtime.evaluate', {
        'expression': 'history.forward()',
        'returnByValue': true,
      });
      // Same settle + live-URL read as goBack: history navigation
      // commits asynchronously, and the pane label follows
      // currentUrl.
      await Future<void>.delayed(
          const Duration(milliseconds: navigateSettleMs));
      await refreshScreenshot();
      final forwardInfo = await _currentPageInfo();
      if (forwardInfo != null && forwardInfo.url.isNotEmpty) {
        currentUrl.value = forwardInfo.url;
      }
      return 'Went forward';
    } on CdpException catch (e) {
      return 'Browser forward failed: ${e.message}';
    } on TimeoutException {
      return 'Browser forward failed: the browser did not answer';
    }
  }

  /// The session-history entry count, or null when the page does
  /// not answer with a number. history.length is the only honest
  /// signal for "is there anything to go back to" — there is no
  /// CDP call that asks. A non-numeric or missing answer is
  /// unknown, not zero: the caller attempts the navigation
  /// anyway.
  Future<int?> _historyLength() async {
    try {
      final result = await _send('Runtime.evaluate', {
        'expression': 'history.length',
        'returnByValue': true,
      });
      final value = result['result']?['result']?['value'];
      if (value is num) return value.toInt();
      return null;
    } catch (_) {
      return null;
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
  /// dumpScreen, so the model clicks by coordinates. Each line also
  /// gives the element's clickable center ("click at"), so the model
  /// copies the point straight into guestBrowserClick instead of
  /// doing rect arithmetic. The agent never sees the image; this is
  /// its eyes.
  /// A large page reads in batches: [offset] skips that many
  /// visible elements and [limit] caps the batch (at most 50 — 50
  /// lines fit the 4000-char tool-result budget; 100 did not, and
  /// the tail was truncated away). The header names the batch range
  /// and the page total, so each batch is self-locating and the
  /// agent reads the next batch instead of re-dumping from 0.
  Future<String> dump({int offset = 0, int limit = 50}) async {
    final start = offset < 0 ? 0 : offset;
    final count = limit < 1 ? 1 : (limit > 50 ? 50 : limit);
    try {
      final result = await _send('Runtime.evaluate', {
        'expression': _dumpScript(offset: start, limit: count),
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
      final elements = parsed['elements'];
      final total =
          (parsed['total'] as num?)?.toInt() ?? _countElements(elements);
      final buffer = StringBuffer(
          'Page: $title — $url (elements $start–'
          '${start + _countElements(elements)} of $total)\n');
      if (elements is List && elements.isEmpty) {
        buffer.write('No clickable elements on this page.');
      } else if (elements is List) {
        for (final el in elements) {
          if (el is! Map<String, dynamic>) continue;
          // The clickable point is the element's center: the model
          // copies it straight into guestBrowserClick instead of
          // doing rect arithmetic (live proof 2026-12-04: with only
          // the rect it emitted a selector-based call and then asked
          // the user for coordinates).
          final x = (el['x'] as num?)?.toInt() ?? 0;
          final y = (el['y'] as num?)?.toInt() ?? 0;
          final w = (el['w'] as num?)?.toInt() ?? 0;
          final h = (el['h'] as num?)?.toInt() ?? 0;
          buffer.writeln(
            '* ${el['text']} ($x,$y,$w,$h) — click at '
            '(${x + w ~/ 2},${y + h ~/ 2})',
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

  /// Element maps in a parsed dump payload (tolerates a payload
  /// from before [total] existed, where the count is the list).
  static int _countElements(Object? elements) {
    if (elements is! List) return 0;
    return elements.whereType<Map<String, dynamic>>().length;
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

  /// Maps a point the model read off a browser screenshot back to
  /// page coordinates. The screenshot sent to the model is the page
  /// resized to [imageWidth] × [imageHeight] (768 max side, the same
  /// cap as chat vision images), so a point in image space scales
  /// back by the same factor on each axis. A degenerate image size
  /// maps to the origin rather than dividing by zero. Pure —
  /// unit-tested.
  static ({int x, int y}) mapImagePointToPage({
    required int imageWidth,
    required int imageHeight,
    required int x,
    required int y,
  }) {
    if (imageWidth < 1 || imageHeight < 1) return (x: 0, y: 0);
    return (
      x: (x * pageWidth / imageWidth).round().clamp(0, pageWidth - 1),
      y: (y * pageHeight / imageHeight).round().clamp(0, pageHeight - 1),
    );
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
  /// (80 chars) and bounding box. The window is [offset] visible
  /// elements in, [limit] long; [total] counts every visible
  /// element on the page, so the caller knows how many batches the
  /// page holds. Returns a JSON string:
  /// {title, url, total, elements:[{text,x,y,w,h,tag}]}.
  static String _dumpScript({required int offset, required int limit}) =>
      '''
(() => {
  const els = [...document.querySelectorAll(
      'a,button,input,select,textarea,[role=button]')];
  const out = [];
  let seen = 0;
  for (const el of els) {
    const r = el.getBoundingClientRect();
    if (r.width <= 0 || r.height <= 0) continue;
    const style = getComputedStyle(el);
    if (style.visibility === 'hidden' || style.display === 'none') {
      continue;
    }
    if (seen < $offset) { seen++; continue; }
    seen++;
    if (out.length >= $limit) continue;
    let text = (el.innerText || el.value ||
        el.getAttribute('aria-label') ||
        el.getAttribute('placeholder') || '')
        .trim().replace(/\\s+/g, ' ');
    if (text.length > 80) text = text.slice(0, 80);
    out.push({text: text, x: Math.round(r.x), y: Math.round(r.y),
        w: Math.round(r.width), h: Math.round(r.height),
        tag: el.tagName.toLowerCase()});
  }
  return JSON.stringify({title: document.title, url: location.href,
      total: seen, elements: out});
})()''';

  @override
  void onClose() {
    _disconnect();
    super.onClose();
  }
}
