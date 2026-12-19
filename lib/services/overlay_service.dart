import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

import '../controllers/server_controller.dart';
import '../core/l10n.dart';
import 'hive_service.dart';
import 'session_controller.dart';

/// Draw-over-apps bubble and the system permission shortcuts behind it.
///
/// All platform work lives in MainActivity / BubbleService behind one
/// MethodChannel; this service forwards calls, keeps the granted /
/// running state as observables for Settings, and carries the agent
/// bubble's live status plus the commands the user sends from its
/// panel (new command / voice / stop-takeover) back into the app.
/// The bubble itself is adaptive and tiny: an idle gem dot, a
/// working gem with a progress ring and one tiny step line, and a
/// small panel only while tapped open.
class OverlayService extends GetxService with WidgetsBindingObserver {
  static const _channel = MethodChannel('com.orailnoor.privatelm/overlay');
  static const _agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  @override
  void onInit() {
    super.onInit();
    // The overlay-permission row must re-read the granted flag when the
    // user comes back from the system Settings screen, where the grant
    // actually happens. refreshStatus() right after opening Settings
    // runs too early and still reads "not granted".
    WidgetsBinding.instance.addObserver(this);
    loadVoiceWake();
    // Panel actions from the native bubble (same process, routed
    // through MainActivity): a typed command, a voice request, or
    // stop/takeover. ChatController consumes these observables.
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'bubbleCommand':
          final text = '${(call.arguments as Map?)?['text'] ?? ''}'.trim();
          if (text.isNotEmpty) pendingCommand.value = text;
        case 'bubbleVoice':
          voiceRequests.value++;
        case 'bubbleStop':
          stopRequests.value++;
          agentWorking.value = false;
          agentStatus.value = 'bubble_idle'.loc;
          if (Get.isRegistered<SessionController>()) {
            Get.find<SessionController>().stop();
          }
        case 'sessionStop':
          // Stop tapped on the one live notification.
          if (Get.isRegistered<SessionController>()) {
            Get.find<SessionController>().onNativeStop();
          }
          stopRequests.value++;
          agentWorking.value = false;
        case 'sessionPauseToggle':
          if (Get.isRegistered<SessionController>()) {
            Get.find<SessionController>().onNativePauseToggle();
          }
        case 'sessionStartRequest':
          // QS tile / widget / app shortcut declared a session.
          final source = '${(call.arguments as Map?)?['source'] ?? ''}';
          sessionStartRequests.value++;
          sessionStartSource.value = source;
          if (Get.isRegistered<SessionController>()) {
            Get.find<SessionController>().declare(switch (source) {
              'qsTile' => SessionSource.qsTile,
              'widget' => SessionSource.widget,
              'shortcut' => SessionSource.shortcut,
              _ => SessionSource.bubble,
            });
          }
      }
      return null;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refreshStatus());
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    super.onClose();
  }

  /// Whether the user granted "Draw over other apps" to PrivateLM.
  final canDrawOverlays = false.obs;

  /// Whether the floating bubble is on screen right now.
  final isBubbleRunning = false.obs;

  /// Live agent status shown on the bubble (tiny step text while
  /// working, idle when done) and whether the agent is working.
  final agentStatus = ''.obs;
  final agentWorking = false.obs;

  /// The agent wanted the bubble but "Draw over other apps" is not
  /// granted — the honest state Settings shows, with the settings
  /// path (requestOverlayPermission) beside it.
  final bubbleNoPermission = false.obs;

  /// A command typed in the bubble panel, waiting for ChatController
  /// to send it as a chat message (consumed = set back to null).
  final pendingCommand = Rx<String?>(null);

  /// Bubble panel stop/takeover and voice taps, as counters so a
  /// listener never misses one.
  final stopRequests = 0.obs;
  final voiceRequests = 0.obs;

  /// Session declared from outside the app (QS tile / widget /
  /// shortcut). ChatController consumes: bubble up, voice window
  /// opens if the toggle is on.
  final sessionStartRequests = 0.obs;
  final sessionStartSource = ''.obs;

  /// Voice wake mode: bubble on -> 160 s direct voice commands,
  /// then wake-phrase-only («hey loca»). Persisted, default ON when
  /// the bubble is enabled (user order 2026-12-18).
  final voiceWakeEnabled = true.obs;
  final voiceListening = false.obs;

  void loadVoiceWake() {
    if (Get.isRegistered<HiveService>()) {
      voiceWakeEnabled.value = Get.find<HiveService>()
              .getSetting<bool>('voice_wake_enabled', defaultValue: true) ??
          true;
    }
  }

  Future<void> setVoiceWakeEnabled(bool on) async {
    voiceWakeEnabled.value = on;
    if (Get.isRegistered<HiveService>()) {
      Get.find<HiveService>().setSetting('voice_wake_enabled', on);
    }
    if (!on) await setListening(false);
  }

  /// Visible listening state on the gem (mic indicator + pulse).
  Future<void> setListening(bool listening) async {
    voiceListening.value = listening;
    try {
      await _channel.invokeMethod('setListening', {'listening': listening});
    } catch (_) {}
  }

  /// MindLoca's accessibility service is switched on in system
  /// Settings (the user's one manual enable).
  final accessibilityEnabled = false.obs;

  /// The accessibility service is actually bound right now. Samsung
  /// battery saving can kill the bound service while the setting
  /// stays on — enabled-but-not-bound is its own honest state.
  final accessibilityBound = false.obs;

  /// Reads the flags from the platform. Safe to call when the channel
  /// has no handler (e.g. web): everything defaults to false.
  /// Runs on resume (see [didChangeAppLifecycleState]), so coming
  /// back from system Settings shows the new state at once.
  Future<bool> refreshStatus() async {
    try {
      canDrawOverlays.value =
          await _channel.invokeMethod<bool>('canDrawOverlays') ?? false;
      isBubbleRunning.value =
          await _channel.invokeMethod<bool>('isBubbleRunning') ?? false;
    } catch (_) {
      canDrawOverlays.value = false;
      isBubbleRunning.value = false;
    }
    try {
      final state = await _agentChannel
          .invokeMethod<Map<Object?, Object?>>('agentAccessibilityState');
      final wasBound = accessibilityBound.value;
      accessibilityEnabled.value = state?['enabled'] == true;
      accessibilityBound.value = state?['bound'] == true;
      // Service death announced, not silent: it was running, now
      // it is enabled-but-not-bound (Samsung killed it).
      if (wasBound &&
          accessibilityEnabled.value &&
          !accessibilityBound.value) {
        agentStatus.value =
            'خدمة إمكانية الوصول توقفت — فعّلها من جديد من الإعدادات';
        if (Get.isRegistered<SessionController>()) {
          Get.find<SessionController>()
              .setStatus('خدمة إمكانية الوصول توقفت');
        }
      }
    } catch (_) {
      accessibilityEnabled.value = false;
      accessibilityBound.value = false;
    }
    return canDrawOverlays.value;
  }

  /// Opens the system "Draw over other apps" screen for PrivateLM, then
  /// re-reads the granted flag when the user comes back.
  Future<void> requestOverlayPermission() async {
    try {
      await _channel.invokeMethod('requestOverlayPermission');
    } catch (_) {}
    await refreshStatus();
  }

  /// Opens the system Accessibility settings, where the user enables
  /// PrivateLM by hand. Android never lets an app enable this itself.
  Future<void> openAccessibilitySettings() async {
    try {
      await _channel.invokeMethod('openAccessibilitySettings');
    } catch (_) {}
  }

  /// Shows the floating bubble. Throws a PlatformException when the
  /// overlay permission is not granted yet.
  Future<void> startBubble() async {
    final serving = Get.isRegistered<ServerController>()
        ? Get.find<ServerController>().isRunning.value
        : false;
    await _channel.invokeMethod('setServerRunning', {'running': serving});
    await _channel.invokeMethod('setBubbleLabels', bubbleLabels());
    await _channel.invokeMethod('setAgentStatus', {
      'status': agentStatus.value,
      'working': agentWorking.value,
    });
    await _channel.invokeMethod('startBubble');
    // Bubble on = the user declared a session (phase 3). Declare
    // BEFORE refreshStatus flips isBubbleRunning: the voice-wake
    // sync listening to that flip must already see a declared,
    // unstopped session, or it refuses the 160 s window and
    // nothing re-triggers it (voice then only worked by button).
    if (Get.isRegistered<SessionController>()) {
      Get.find<SessionController>().declare(SessionSource.bubble);
    }
    await refreshStatus();
  }

  /// Pushes a live status line to the native bubble (transcript,
  /// listening, errors) without touching the working state.
  /// agentStatus alone never reached the overlay before
  /// 2026-12-19, so voice feedback was invisible outside the app.
  Future<void> pushStatus(String status) async {
    agentStatus.value = status;
    try {
      await _channel.invokeMethod('setAgentStatus', {
        'status': status,
        'working': agentWorking.value,
      });
    } catch (_) {}
  }

  /// Localized panel labels for the native bubble, in the app's
  /// current language (all 10 via l10n).
  Map<String, String> bubbleLabels() => {
        'commandHint': 'bubble_new_command'.loc,
        'command': 'bubble_new_command'.loc,
        'send': 'bubble_send'.loc,
        'voice': 'bubble_voice'.loc,
        'stop': 'bubble_stop_agent'.loc,
        'openApp': 'bubble_open_app'.loc,
        'dismiss': 'bubble_dismiss'.loc,
        'idle': 'bubble_idle'.loc,
        'working': 'bubble_working'.loc,
        'listening': L10n.code.value == 'ar' ? 'عم اسمعك…' : 'Listening…',
      };

  /// Agent status for the bubble. While working, the bubble is
  /// raised if the overlay permission is granted (so the user sees
  /// and can stop the agent over other apps); without the
  /// permission nothing is faked — [bubbleNoPermission] records it
  /// for Settings. When work ends the bubble shrinks back to the
  /// idle dot by itself.
  Future<void> noteAgentStatus(String status, {required bool working}) async {
    agentStatus.value = status;
    agentWorking.value = working;
    try {
      await _channel.invokeMethod(
          'setAgentStatus', {'status': status, 'working': working});
    } catch (_) {}
    if (!working) return;
    await refreshStatus();
    if (!canDrawOverlays.value) {
      bubbleNoPermission.value = true;
      return;
    }
    bubbleNoPermission.value = false;
    if (!isBubbleRunning.value) {
      try {
        await startBubble();
      } catch (_) {
        // Permission raced away; refreshStatus tells the truth.
        await refreshStatus();
      }
    }
  }

  /// Hides the floating bubble.
  Future<void> stopBubble() async {
    try {
      await _channel.invokeMethod('stopBubble');
    } catch (_) {}
    await refreshStatus();
    // Bubble off ends the declared session and its listening.
    if (Get.isRegistered<SessionController>()) {
      Get.find<SessionController>().endSession();
    }
    await setListening(false);
  }

  /// Tells the bubble whether the local API server is serving, so its
  /// dot turns green. Called with the server state when the bubble starts,
  /// and by ServerController whenever the server starts or stops.
  Future<void> setServerRunning(bool running) async {
    try {
      await _channel.invokeMethod('setServerRunning', {'running': running});
    } catch (_) {}
  }
}
