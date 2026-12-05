import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

/// A fake Chromium DevTools endpoint for tests: serves /json/version
/// and /json/list over HTTP and upgrades /devtools/page/1 to a
/// WebSocket that answers CDP calls with canned results and records
/// every method call it receives. Test-only — never shipped.
class FakeCdpServer {
  FakeCdpServer._(this._server);

  final HttpServer _server;

  /// Every CDP call the client sent, in order.
  final List<Map<String, dynamic>> received = [];

  /// The connected page WebSocket, when a client has upgraded it.
  /// Tests push server→client CDP events (Page.frameNavigated)
  /// through [pushEvent]; null means no client is connected.
  WebSocket? _pageSocket;

  /// Sends a server→client CDP event to the connected page
  /// socket. No-op when no client is connected.
  void pushEvent(Map<String, dynamic> event) {
    _pageSocket?.add(jsonEncode(event));
  }

  int get port => _server.port;

  /// A 1×1 transparent PNG, the canned screenshot.
  static const kScreenshotBase64 =
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

  /// The canned page dump: title, URL, two clickable elements.
  static const kDumpJson =
      '{"title":"Example","url":"https://example.com","elements":['
      '{"text":"More information","x":10,"y":20,"w":120,"h":18,"tag":"a"},'
      '{"text":"Sign in","x":200,"y":20,"w":60,"h":18,"tag":"button"}]}';

  /// The canned page elements for the paginated dump: the dump
  /// script slices this list by the offset/limit in its expression,
  /// so pagination is testable end to end.
  static const kDumpElements = [
    {
      'text': 'More information',
      'x': 10,
      'y': 20,
      'w': 120,
      'h': 18,
      'tag': 'a',
    },
    {
      'text': 'Sign in',
      'x': 200,
      'y': 20,
      'w': 60,
      'h': 18,
      'tag': 'button',
    },
    {
      'text': 'Search the web',
      'x': 10,
      'y': 60,
      'w': 200,
      'h': 24,
      'tag': 'input',
    },
    {
      'text': 'About',
      'x': 300,
      'y': 20,
      'w': 50,
      'h': 18,
      'tag': 'a',
    },
  ];

  /// Override for Runtime.evaluate calls that ask for the live page
  /// info (location.href + body text, the navigate error check):
  /// when set, those calls return this JSON string instead of the
  /// default live-page JSON. Null means the default (a healthy
  /// example.com page).
  String? pageInfoOverride;

  /// Override for Runtime.evaluate calls that ask for the session
  /// history length (history.length, the goBack/goForward gate):
  /// when set, those calls return this number instead of the
  /// default dump JSON. Null means the default (2 — a page with
  /// history).
  int? historyLengthOverride;

  /// A CDP error to answer Runtime.evaluate with when the
  /// expression contains [evaluateErrorExpression] — the
  /// device-proof -32601 "method not found" shape. Null means
  /// evaluate always succeeds.
  String? evaluateErrorExpression;

  /// The canned HTTP response body for [uri], without any network.
  /// flutter_test mocks HttpClient (every request returns 400), so
  /// the service's injectable httpGet uses this in tests instead of
  /// a real GET. The live HTTP handler below serves the same bodies
  /// — one source of truth, so a test that exercises the real
  /// endpoint and one that uses this fake cannot drift apart.
  String responseFor(Uri uri) {
    final path = uri.path;
    switch (path) {
      case '/json/version':
        return jsonEncode({
          'Browser': 'Chromium/85.0.4183.83',
          'webSocketDebuggerUrl':
              'ws://127.0.0.1:$port/devtools/browser/1',
        });
      case '/json/list':
        return jsonEncode([
          {
            'id': '1',
            'type': 'page',
            'url': 'about:blank',
            'webSocketDebuggerUrl':
                'ws://127.0.0.1:$port/devtools/page/1',
          },
        ]);
      case '/json/new':
        return jsonEncode({
          'id': '2',
          'type': 'page',
          'url': uri.queryParameters['url'] ?? 'about:blank',
          'webSocketDebuggerUrl':
              'ws://127.0.0.1:$port/devtools/page/1',
        });
      default:
        throw StateError('no canned response for $path');
    }
  }

  static Future<FakeCdpServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeCdpServer._(server);
    server.listen((request) async {
      final path = request.uri.path;
      if (path == '/json/version' ||
          path == '/json/list' ||
          path == '/json/new') {
        _json(request, jsonDecode(fake.responseFor(request.uri)));
      } else if (path == '/devtools/page/1' &&
          WebSocketTransformer.isUpgradeRequest(request)) {
        final socket = await WebSocketTransformer.upgrade(request);
        fake._pageSocket = socket;
        socket.listen((dynamic data) {
          final msg = jsonDecode(data as String) as Map<String, dynamic>;
          fake.received.add(msg);
          final method = msg['method'] as String? ?? '';
          socket.add(jsonEncode(fake.replyFor(
            msg['id'] as int,
            method,
            msg['params'] as Map<String, dynamic>?,
          )));
        });
      } else {
        request.response.statusCode = 404;
        await request.response.close();
      }
    });
    return fake;
  }

  static void _json(HttpRequest request, Object body) {
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(body));
    request.response.close();
  }

  Map<String, dynamic> _resultFor(
    String method,
    Map<String, dynamic>? params,
  ) {
    switch (method) {
      case 'Page.captureScreenshot':
        return {'data': kScreenshotBase64};
      case 'Runtime.evaluate':
        final expression = (params?['expression'] as String?) ?? '';
        if (expression.contains('document.body.innerText')) {
          // The navigate error check: location.href + body text.
          return {
            'result': {
              'type': 'string',
              'value': pageInfoOverride ??
                  '{"url":"https://example.com","text":""}',
            },
          };
        }
        if (expression.contains('getBoundingClientRect')) {
          // The dump script: slice the canned elements by the
          // offset/limit in the expression (defaults 0/50), so the
          // paginated dump is testable end to end.
          final offset = int.tryParse(
                RegExp(r'seen < (\d+)').firstMatch(expression)?.group(1) ??
                    '',
              ) ??
              0;
          final limit = int.tryParse(
                RegExp(r'out\.length >= (\d+)')
                        .firstMatch(expression)
                        ?.group(1) ??
                    '',
              ) ??
              50;
          final end =
              math.min(offset + limit, kDumpElements.length);
          final slice = offset >= kDumpElements.length
              ? const <Map<String, dynamic>>[]
              : kDumpElements.sublist(offset, end);
          return {
            'result': {
              'type': 'string',
              'value': jsonEncode({
                'title': 'Example',
                'url': 'https://example.com',
                'total': kDumpElements.length,
                'elements': slice,
              }),
            },
          };
        }
        if (expression.contains('history.length')) {
          // The goBack/goForward gate: the session-history entry
          // count. history.back()/forward() do not contain this
          // string, so they fall through to the default below.
          return {
            'result': {
              'type': 'number',
              'value': historyLengthOverride ?? 2,
            },
          };
        }
        return {
          'result': {'type': 'string', 'value': kDumpJson},
        };
      default:
        return {};
    }
  }

  /// The full JSON-RPC reply for one CDP call: a normal `result`
  /// reply, or an `error` reply when a test injects one (see
  /// [evaluateErrorExpression]). One source of truth for both the
  /// real-socket handler and [FakeCdpSocket].
  Map<String, dynamic> replyFor(
    int id,
    String method,
    Map<String, dynamic>? params,
  ) {
    final error = _errorFor(method, params);
    if (error != null) return {'id': id, 'error': error};
    return {'id': id, 'result': _resultFor(method, params)};
  }

  /// A CDP error reply for [method]/[params], or null for a normal
  /// result. Test-only injection: when [evaluateErrorExpression]
  /// is set, a Runtime.evaluate whose expression contains it is
  /// answered with the device-proof -32601 "method not found"
  /// error.
  Map<String, dynamic>? _errorFor(
    String method,
    Map<String, dynamic>? params,
  ) {
    if (method == 'Runtime.evaluate' &&
        evaluateErrorExpression != null &&
        ((params?['expression'] as String?) ?? '')
            .contains(evaluateErrorExpression!)) {
      return {
        'code': -32601,
        'message': "'Page.goBack' wasn't found",
      };
    }
    return null;
  }

  Future<void> close() => _server.close(force: true);
}

/// An in-memory WebSocket for widget tests: real loopback sockets
/// never complete inside testWidgets (the test binding's fake clock
/// starves the handshake), so the widget test drives the real
/// GuestBrowserService through this instead of a real socket. It
/// answers CDP calls with the same canned results as the fake
/// server — one source of truth, via [FakeCdpServer.replyFor].
/// The service-level tests keep the real socket (plain test() lets
/// real sockets through) and prove the wire protocol end to end.
///
/// Only the three members CdpClient uses are implemented (listen,
/// add, close); the rest of the WebSocket interface falls through
/// to noSuchMethod and is never called.
class FakeCdpSocket implements WebSocket {
  FakeCdpSocket(this._server);

  final FakeCdpServer _server;

  /// Every CDP call the client sent, in order.
  final List<Map<String, dynamic>> received = [];

  final StreamController<String> _incoming = StreamController<String>();
  bool _closed = false;

  @override
  void add(dynamic data) {
    final msg = jsonDecode(data as String) as Map<String, dynamic>;
    received.add(msg);
    final method = msg['method'] as String? ?? '';
    // Reply on a microtask, like a real server — never a Timer,
    // so the reply does not depend on the test's fake clock.
    scheduleMicrotask(() {
      if (_closed) return;
      _incoming.add(jsonEncode(_server.replyFor(
        msg['id'] as int,
        method,
        msg['params'] as Map<String, dynamic>?,
      )));
    });
  }

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      _incoming.stream.listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );

  @override
  Future<void> close([int? code, String? reason]) async {
    _closed = true;
    await _incoming.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
