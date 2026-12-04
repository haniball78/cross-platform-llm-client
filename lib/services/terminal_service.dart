import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:xterm2/xterm.dart';

import 'app_log_service.dart';

/// One-shot guard for the Terminal tab auto-start: the tab auto-starts
/// a session once, when first entered; after any session ends, only
/// an explicit Restart tap starts a new one. Without this, a session
/// that exits at once (e.g. exit 255) loops forever, printing a new
/// "[session exited: …]" line on every rebuild.
class AutoStartGuard {
  bool _taken = false;

  /// Returns true only the first time it is called.
  bool take() {
    if (_taken) return false;
    _taken = true;
    return true;
  }
}

/// The Terminal tab's own PTY session to the Linux guest.
///
/// Separate from the agent's pipe session (AgentService guest tools):
/// the model never types into the user's terminal and the user never
/// types into the model's session.
class TerminalService extends GetxService {
  static const _ptyChannel = MethodChannel('com.orailnoor.privatelm/guestPty');
  static const _ptyEvents =
      EventChannel('com.orailnoor.privatelm/guestPtyStream');

  late final Terminal terminal;
  final running = false.obs;
  final starting = false.obs;
  final exited = false.obs;
  final error = ''.obs;

  /// The Terminal tab's Terminal | Browser toggle. The PTY session
  /// keeps running underneath while the browser pane is shown.
  final showBrowser = false.obs;

  StreamSubscription<dynamic>? _events;
  late final ByteConversionSink _utf8Sink;
  bool _restarting = false;
  final _autoStartGuard = AutoStartGuard();

  TerminalService() {
    terminal = Terminal(
      maxLines: 2000,
      onOutput: _onUserInput,
      onResize: _onResize,
    );
    // Chunked decode: a multi-byte character split across two PTY
    // reads still decodes instead of becoming a replacement char.
    _utf8Sink = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(_TerminalWriteSink(terminal.write));
  }

  /// Starts the PTY session. With [auto] true (the Terminal tab's
  /// auto-start) this is one-shot per app lifetime: a session that
  /// exits at once must not restart itself in a loop — after any
  /// session end, only an explicit [restart] (or [start]) tap starts
  /// a new one.
  Future<void> start({int rows = 24, int cols = 80, bool auto = false}) async {
    if (auto && !_autoStartGuard.take()) return;
    if (running.value || starting.value) return;
    starting.value = true;
    exited.value = false;
    error.value = '';
    try {
      await _events?.cancel();
      _events = _ptyEvents.receiveBroadcastStream().listen(
        _onEvent,
        onError: (Object e) {
          if (!_restarting) error.value = '$e';
        },
        cancelOnError: false,
      );
      await _ptyChannel.invokeMethod('guestPtyStart', {
        'rows': rows,
        'cols': cols,
      });
      running.value = true;
      terminal.write(
        'Ubuntu guest — /home/agent is the workspace; '
        '/phone, /sdcard and /shared reach the phone.\r\n'
        'You are already root inside proot — no sudo needed.\r\n',
      );
    } on PlatformException catch (e) {
      error.value = e.message ?? '$e';
      running.value = false;
    } catch (e) {
      error.value = '$e';
      running.value = false;
    } finally {
      starting.value = false;
    }
  }

  void _onEvent(dynamic event) {
    if (event is Uint8List) {
      _utf8Sink.add(event);
    } else if (event is Map) {
      // Diagnostics from the native side (GuestPty.start logs the
      // exact proot argv + env keys): keep them in the app log so a
      // silent session exit can be matched against what launched.
      final logLine = event['log'];
      if (logLine is String) {
        if (Get.isRegistered<AppLogService>()) {
          Get.find<AppLogService>().info(logLine);
        }
      }
      final code = event['exit'];
      if (code != null) {
        running.value = false;
        exited.value = true;
        terminal.write('\r\n[session exited: $code — tap Restart]\r\n');
        // The exit code is also the clue for the next diagnosis
        // (why the guest shell died), so keep it in the app log.
        if (Get.isRegistered<AppLogService>()) {
          Get.find<AppLogService>().error(
              'Terminal session exited: $code');
        }
      }
    }
  }

  void _onUserInput(String data) {
    if (!running.value) return;
    _ptyChannel.invokeMethod('guestPtyWrite', {
      'bytes': utf8.encode(data),
    });
  }

  void _onResize(int width, int height, int pixelWidth, int pixelHeight) {
    if (!running.value) return;
    _ptyChannel.invokeMethod('guestPtyResize', {
      'rows': height,
      'cols': width,
    });
  }

  Future<void> restart() async {
    if (_restarting) return;
    _restarting = true;
    try {
      await stop();
      await start();
    } finally {
      _restarting = false;
    }
  }

  Future<void> stop() async {
    try {
      await _ptyChannel.invokeMethod('guestPtyStop');
    } catch (_) {}
    await _events?.cancel();
    _events = null;
    running.value = false;
  }

  @override
  void onClose() {
    stop();
    super.onClose();
  }
}

class _TerminalWriteSink implements ChunkedConversionSink<String> {
  final void Function(String) onString;
  _TerminalWriteSink(this.onString);

  @override
  void add(String chunk) => onString(chunk);

  @override
  void close() {}
}
