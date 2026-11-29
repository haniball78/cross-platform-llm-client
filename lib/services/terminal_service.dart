import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:xterm2/xterm.dart';

import 'app_log_service.dart';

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

  StreamSubscription<dynamic>? _events;
  late final ByteConversionSink _utf8Sink;
  bool _restarting = false;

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

  Future<void> start({int rows = 24, int cols = 80}) async {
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
        '/phone, /sdcard and /shared reach the phone.\r\n',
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
