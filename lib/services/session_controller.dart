/// Unified declared-session controller (Joyride-style, phase 3).
///
/// One session covers every surface that can make the agent act or
/// listen: the floating bubble, the 160 s voice window + «hey loca»
/// wake, the native browser, and phone (accessibility) acts — plus
/// the entry points that declare a session: chat, the QS tile, the
/// home-screen widget, and the app shortcut.
///
/// Pure state machine ([SessionMachine]) + a GetX wrapper
/// ([SessionController]) that mirrors every transition into the one
/// live foreground notification (stop / pause / status). Listening
/// is impossible outside a declared session: [SessionMachine]
/// refuses it, and stopping the session ends listening at once.
library;

import 'package:flutter/services.dart';
import 'package:get/get.dart';

enum SessionState {
  idle,
  listening,
  executing,
  awaitingApproval,
  paused,
  stopped,
}

enum SessionSource {
  chat,
  bubble,
  voice,
  browser,
  phone,
  qsTile,
  widget,
  shortcut,
}

/// Pure session state. Flags compose; [state] is the priority view:
/// stopped > paused > awaitingApproval > executing > listening >
/// idle. A voice window can stay open under an executing run and
/// resurface as listening when the run ends — one session, not four.
class SessionMachine {
  bool declared = false;
  bool stopped = false;
  bool paused = false;
  bool listeningWanted = false;
  bool executing = false;
  bool awaitingApproval = false;
  SessionSource? source;
  String statusText = '';

  SessionState get state {
    if (stopped) return SessionState.stopped;
    if (paused && (executing || awaitingApproval)) {
      return SessionState.paused;
    }
    if (awaitingApproval) return SessionState.awaitingApproval;
    if (executing) return SessionState.executing;
    if (listeningWanted && declared) return SessionState.listening;
    return SessionState.idle;
  }

  bool get isListening => state == SessionState.listening;

  /// The user declares a session (bubble on, QS tile, widget,
  /// shortcut, a chat command…). The only way out of stopped.
  void declare(SessionSource from, {String status = ''}) {
    declared = true;
    stopped = false;
    paused = false;
    source = from;
    if (status.isNotEmpty) statusText = status;
  }

  /// Listening may only start inside a declared, unstopped session.
  /// Returns false when refused — the caller must not open the mic.
  bool beginListening() {
    if (!declared || stopped) return false;
    listeningWanted = true;
    return true;
  }

  void endListening() => listeningWanted = false;

  void beginExecuting(SessionSource from, {String status = ''}) {
    if (!declared || stopped) declare(from);
    executing = true;
    if (status.isNotEmpty) statusText = status;
  }

  void endExecuting() {
    executing = false;
    awaitingApproval = false;
    paused = false;
    // A run-declared session (chat/browser/phone act) ends with
    // the run; a user-declared one (bubble/voice/tile/widget/
    // shortcut) stays declared until stopped or bubble off.
    if (!listeningWanted &&
        (source == SessionSource.chat ||
            source == SessionSource.browser ||
            source == SessionSource.phone)) {
      declared = false;
      statusText = '';
    }
  }

  void setAwaitingApproval(bool waiting) {
    awaitingApproval = waiting;
    if (waiting && !declared) declare(SessionSource.phone);
  }

  /// Pause freezes acts (the executor waits); resume releases them.
  /// Pausing with nothing running is a no-op state-wise.
  void pause() {
    if (executing || awaitingApproval) paused = true;
  }

  void resume() => paused = false;

  /// User stop (notification / bubble / tile): everything ends,
  /// listening included, until a fresh declaration.
  void stop() {
    stopped = true;
    declared = false;
    paused = false;
    listeningWanted = false;
    executing = false;
    awaitingApproval = false;
    statusText = '';
  }

  /// Session ends normally (bubble off, voice toggle off): back to
  /// idle, not stopped — the next declaration needs no ceremony.
  void endSession() {
    declared = false;
    paused = false;
    listeningWanted = false;
    executing = false;
    awaitingApproval = false;
    statusText = '';
  }

  String get arabicLabel => switch (state) {
        SessionState.idle => 'جلسة معلنة — جاهز',
        SessionState.listening => 'عم اسمعك…',
        SessionState.executing => 'الوكيل عم يشتغل',
        SessionState.awaitingApproval => 'بانتظار موافقتك',
        SessionState.paused => 'متوقف مؤقتاً',
        SessionState.stopped => 'الجلسة موقوفة',
      };
}

/// GetX wrapper: observable state + one live notification sync.
/// Native side is the merged BubbleService foreground service —
/// bubble and session share one notification, never two.
class SessionController extends GetxService {
  static const _channel = MethodChannel('com.orailnoor.privatelm/agent');

  final machine = SessionMachine();
  final state = SessionState.idle.obs;
  final statusText = ''.obs;

  /// Bumped when the user stops/pauses/resumes from the
  /// notification, so chat/voice can react (stop generation, end
  /// the mic loop) without polling.
  final stopRequests = 0.obs;
  final pauseRequests = 0.obs;

  bool get declared => machine.declared;
  bool get stopped => machine.stopped;
  bool get paused => machine.paused;
  bool get isListening => machine.isListening;

  void _publish({bool notifyNative = true}) {
    state.value = machine.state;
    statusText.value = machine.statusText;
    if (!notifyNative) return;
    // One live notification: declared/executing/listening sessions
    // show it with stop+pause+status; idle-undeclared/stopped hide
    // it (the bubble, if on, keeps its own merged notification).
    final show = machine.declared && !machine.stopped;
    _channel.invokeMethod('agentControlSessionUpdate', {
      'show': show,
      'state': machine.state.name,
      'label': machine.arabicLabel,
      'status': machine.statusText,
      'paused': machine.paused,
    }).catchError((_) => null);
  }

  void declare(SessionSource from, {String status = ''}) {
    machine.declare(from, status: status);
    _publish();
  }

  bool beginListening() {
    final ok = machine.beginListening();
    if (ok) _publish();
    return ok;
  }

  void endListening() {
    machine.endListening();
    _publish();
  }

  void beginExecuting(SessionSource from, {String status = ''}) {
    machine.beginExecuting(from, status: status);
    _publish();
  }

  void setStatus(String status) {
    machine.statusText = status;
    _publish();
  }

  void endExecuting() {
    machine.endExecuting();
    _publish();
  }

  void setAwaitingApproval(bool waiting) {
    machine.setAwaitingApproval(waiting);
    _publish();
  }

  void pause() {
    machine.pause();
    _publish();
  }

  void resume() {
    machine.resume();
    _publish();
  }

  /// Stop from inside the app (bubble stop, chat stop).
  void stop() {
    machine.stop();
    _publish();
  }

  void endSession() {
    machine.endSession();
    _publish();
  }

  /// Stop tapped on the live notification (native already hid it).
  void onNativeStop() {
    machine.stop();
    _publish(notifyNative: false);
    stopRequests.value++;
  }

  void onNativePauseToggle() {
    if (machine.paused) {
      machine.resume();
    } else {
      machine.pause();
    }
    _publish();
    pauseRequests.value++;
  }
}
