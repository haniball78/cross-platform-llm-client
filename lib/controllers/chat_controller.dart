import 'dart:async';
import '../core/l10n.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:get/get.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'package:uuid/uuid.dart';
import 'package:gal/gal.dart';
import '../controllers/settings_controller.dart';
import 'model_controller.dart';
import '../core/constants.dart';
import '../core/ui.dart';
import '../models/chat_message.dart';
import '../models/chat_session.dart';
import '../models/bot.dart';
import '../models/space.dart';
import '../services/phone_bot_safety.dart';
import '../services/phone_routine.dart';
import '../services/voice_service.dart';
import '../services/voice_wake.dart';
import '../ffi/sd_ffi_bindings.dart';
import '../services/hive_service.dart';
import '../services/inference_service.dart';
import '../services/memory_facts.dart';
import '../services/cloud_service.dart';
import '../services/improvement_logic.dart';
import '../services/context_builder.dart';
import '../services/local_image_service.dart';
import '../services/agent_service.dart';
import '../services/agent_memory_service.dart';
import '../services/agent_plan.dart';
import '../services/overlay_service.dart';
import '../services/session_controller.dart';
import '../services/app_log_service.dart';
import '../services/send_stop_guard.dart';
import '../services/image_generation_notification_service.dart';
import '../services/document_extractor_service.dart';
import '../utils/thought_parser.dart';

const int _visionImageMaxSide = 768;
const int _visionImageJpegQuality = 72;

Uint8List? _resizeVisionImageBytes(Map<String, dynamic> args) {
  final bytes = args['bytes'] as Uint8List;
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;

  final longestSide =
      decoded.width > decoded.height ? decoded.width : decoded.height;
  if (longestSide <= _visionImageMaxSide) {
    return bytes;
  }

  final resized = img.copyResize(
    decoded,
    width: decoded.width >= decoded.height ? _visionImageMaxSide : null,
    height: decoded.height > decoded.width ? _visionImageMaxSide : null,
    interpolation: img.Interpolation.average,
  );
  return Uint8List.fromList(
    img.encodeJpg(resized, quality: _visionImageJpegQuality),
  );
}

class ChatController extends GetxController {
  final HiveService _hive = Get.find<HiveService>();
  final _uuid = const Uuid();

  // State
  final sessions = <ChatSession>[].obs;
  final messages = <ChatMessage>[].obs;

  /// In-conversation search: non-empty filters the message list to
  /// matches (with a count + clear bar in the chat view).
  final chatSearchQuery = ''.obs;
  final chatSearchOpen = false.obs;

  List<ChatMessage> get visibleMessages {
    final q = chatSearchQuery.value.trim().toLowerCase();
    if (q.isEmpty) return messages;
    return messages
        .where((m) => m.content.toLowerCase().contains(q))
        .toList();
  }

  int get chatSearchMatchCount => chatSearchQuery.value.trim().isEmpty
      ? 0
      : searchMessageIndices(
              messages.map((m) => m.content).toList(),
              chatSearchQuery.value)
          .length;

  void closeChatSearch() {
    chatSearchOpen.value = false;
    chatSearchQuery.value = '';
  }

  /// This conversation as plain text (export/share/copy).
  String exportCurrentChatText() {
    final session =
        sessions.firstWhereOrNull((s) => s.id == currentSessionId.value);
    return exportConversationText(
      title: session?.title ?? 'MindLoca chat',
      messages: [
        for (final m in messages)
          (
            role: m.role,
            content: m.role == 'assistant'
                ? splitThoughtTags(m.content).answer
                : m.content,
            timestamp: m.timestamp,
            sourceLabel: m.sourceLabel,
            attachmentName: m.fileName ??
                (m.imageBase64 != null ? 'image' : null),
          ),
      ],
    );
  }

  /// Full-text chat search for the drawer: titles + every saved
  /// message body, newest chat first. Returns chat id → snippet.
  Map<String, String> searchAllChats(String query) {
    final q = query.trim();
    if (q.isEmpty) return const {};
    final byChat = <String, List<String>>{};
    for (final raw in _hive.getAllMessages()) {
      final chatId = '${raw['chatId'] ?? ''}';
      final content = '${raw['content'] ?? ''}';
      if (chatId.isEmpty || content.isEmpty) continue;
      (byChat[chatId] ??= []).add(content);
    }
    final ids = searchChats(
      query: q,
      chatIdsNewestFirst: sessions.map((s) => s.id).toList(),
      titles: {for (final s in sessions) s.id: s.title},
      messagesByChat: byChat,
    );
    return {
      for (final id in ids)
        id: () {
          for (final content in byChat[id] ?? const <String>[]) {
            if (content.toLowerCase().contains(q.toLowerCase())) {
              return searchSnippet(content, q);
            }
          }
          return sessions.firstWhereOrNull((s) => s.id == id)?.title ?? '';
        }(),
    };
  }
  final currentSessionId = ''.obs;
  // Phase 4 — the space the current chat runs in. The session stores the
  // id; this is the live, observable copy the UI and prompt read.
  final activeSpaceId = 'general'.obs;

  /// The space of the current chat. Unknown/deleted ids fall back to
  /// General, never to an empty context.
  Space get activeSpace =>
      _hive.getSpace(activeSpaceId.value) ?? Space.general;

  /// Every space the picker offers: built-ins (with stored edits) plus
  /// any custom ones, straight from Hive.
  List<Space> get spaces => _hive.getSpaces();

  /// Phase 4 slice 6 — spaces are opt-in and off by default. While off,
  /// every space behaviour is skipped so the app runs exactly as it did
  /// before spaces existed. Read through SettingsController when it is
  /// available (reactive for the UI), else straight from Hive.
  bool get spacesEnabled {
    if (Get.isRegistered<SettingsController>()) {
      return Get.find<SettingsController>().spacesEnabled.value;
    }
    return _hive.getSetting<bool>(
          AppConstants.keySpacesEnabled,
          defaultValue: false,
        ) ??
        false;
  }

  /// The space policy for this run, or null when spaces are off. A null
  /// policy is the pre-space behaviour the services already implement:
  /// no prompt card, no tool filter, no memory scoping, no cloud lock.
  Space? get policySpace => spacesEnabled ? activeSpace : null;

  // Bots — the bot the current chat talks to. The session stores the
  // id; this is the live, observable copy the UI and prompt read.
  // Bots are ON by default: there is no toggle and no "off" state.
  // A session created before bots existed reads as General Bot.
  final activeBotId = Bot.generalBotId.obs;

  /// The bot of the current chat. Unknown/deleted ids fall back to
  /// General Bot, never to an empty persona.
  Bot get activeBot => _hive.getBot(activeBotId.value) ?? Bot.generalBot;

  /// Every bot the picker offers: built-ins (with stored edits) plus
  /// any custom ones, straight from Hive.
  List<Bot> get bots => _hive.getBots();

  /// The bot policy for this run — always the active bot. Unlike
  /// spaces, bots are never null: the General Bot is the default
  /// for every chat, old or new.
  Bot get policyBot => activeBot;

  // Direct opencode mode: this chat talks straight to opencode in
  // the guest — no local model, no plan/tool layer. Stored per
  // session ('opencode'), restored on open, exactly like the bot.
  final activeChatMode = 'bot'.obs;
  bool get isOpencodeDirect => activeChatMode.value == 'opencode';

  final isLoading = false.obs;
  final inputText = ''.obs;
  final selectedImagePath = Rxn<String>();
  final selectedImageBase64 = Rxn<String>();
  final selectedFileName = Rxn<String>();
  final selectedFileContent = Rxn<String>();
  final selectedFilePath = Rxn<String>();
  final selectedFileType = Rxn<String>();
  final selectedFileSize = 0.obs;

  // Batch Image Generation
  final batchPrompts = <String>[].obs;
  final batchModeAccepted = false.obs;
  final lastBatchImagesBase64 = <String>[].obs;

  // Real-time streaming state — the AI response as it's being generated
  final streamingResponse = ''.obs;
  final isStreaming = false.obs;
  final streamingAttachmentType = Rxn<String>();

  // Image generation progress (lightweight, replaces text-heavy updates)
  final imageGenStep = 0.obs;
  final imageGenTotal = 0.obs;
  final imageGenEstimatedSecs = 0.obs;
  final imageGenStartTime = Rxn<DateTime>();
  final imageGenDecoding = false.obs;

  // Speech-to-text
  final isListening = false.obs;
  final sttAvailable = false.obs;
  final _speech = stt.SpeechToText();
  final _voice = const VoiceService();

  /// True for the listening session started in Phone Bot (or while
  /// an approval is pending): the final recognised words auto-send
  /// as the task / approval answer, and the reply is spoken.
  bool _voiceAutoSend = false;

  /// The in-flight send came from voice: speak its final reply (or
  /// the exact approval question, when one is pending).
  bool _speakNextReply = false;

  final textController = TextEditingController();
  final inputFocus = FocusNode();
  final scrollController = ScrollController();
  Timer? _scrollTimer;
  bool _followStreaming = true;
  bool _scrollListenerAttached = false;
  int _generationSerial = 0;
  final SendStopGuard _sendStopGuard = SendStopGuard();
  bool _batchCancelled = false;
  Worker? _spacesEnabledWorker;

  @override
  void onInit() {
    super.onInit();
    scrollController.addListener(_handleUserScroll);
    _scrollListenerAttached = true;
    // Phase 4 slice 6: spaces are opt-in. The stored last space is never
    // cleared — it is only ignored while the feature is off, so turning
    // it back on restores the user's choice.
    if (spacesEnabled) _restoreStoredSpace();
    // Bots are on by default: the stored last bot is always restored.
    _restoreStoredBot();
    if (Get.isRegistered<SettingsController>()) {
      _spacesEnabledWorker = ever(
        Get.find<SettingsController>().spacesEnabled,
        (enabled) {
          if (enabled == true) _restoreStoredSpace();
        },
      );
    }
    batchModeAccepted.value = _hive.getSetting<bool>(
            AppConstants.keyBatchModeWarningAccepted,
            defaultValue: false) ??
        false;
    _wireBubble();
    loadSessions();
    // The last model loads itself at launch too, not only when a chat
    // is opened: onInit never opens a chat (loadSessions only lists
    // them), so the auto-load inside openChat never ran at launch —
    // live proof 2026-12-04, Gemma "Not loaded" after every start
    // until loaded by hand. The gates still apply (_localMayBeUsed
    // + shouldAutoLoad), so cloud mode stays unloaded.
    _autoLoadLastModel();
    _initSpeech();
  }

  /// Floating-bubble panel actions: a typed command sends as a chat
  /// message, voice starts listening (auto-send in Phone Bot, as
  /// usual), stop/takeover stops the running generation/agent.
  /// A command sent before this controller existed is consumed here.
  void _wireBubble() {
    if (!Get.isRegistered<OverlayService>()) return;
    final overlay = Get.find<OverlayService>();
    void consume(String? command) {
      if (command == null || command.trim().isEmpty) return;
      overlay.pendingCommand.value = null;
      textController.text = command.trim();
      inputText.value = command.trim();
      unawaited(sendMessage());
    }

    ever(overlay.pendingCommand, consume);
    consume(overlay.pendingCommand.value);
    ever(overlay.stopRequests, (_) => stopGenerating(force: true));
    // Bubble mic: (re)start the direct 160 s window in the
    // overlay session — never open the app, never a one-shot
    // in-chat dictation toggle.
    ever(overlay.voiceRequests, (_) => _restartVoiceWindow());
    // Voice wake mode: bubble on + toggle on -> 160 s direct
    // commands, then «hey loca» wake-only. On-device STT only.
    ever(overlay.isBubbleRunning, (_) => _syncVoiceWake());
    ever(overlay.voiceWakeEnabled, (_) => _syncVoiceWake());
    // QS tile / widget / shortcut declared a session: bubble up
    // (if permitted), then the voice window follows the toggle.
    ever(overlay.sessionStartRequests, (_) async {
      try {
        await overlay.startBubble();
      } catch (_) {
        // No overlay permission: the declared session still lives
        // in-app + on the live notification; nothing is faked.
      }
      _syncVoiceWake(freshDeclaration: true);
    });
    // Any session transition re-syncs the mic: declare starts the
    // window, notification stop ends listening at once (phase 3).
    if (Get.isRegistered<SessionController>()) {
      ever(Get.find<SessionController>().state, (_) => _syncVoiceWake());
    }
    _syncVoiceWake();
  }

  final _wakeMachine = VoiceWakeMachine();
  bool _wakeLoopRunning = false;
  Timer? _wakeTick;

  /// Bubble mic tap: fresh declaration + fresh 160 s window,
  /// staying in the overlay (the app UI never opens for voice).
  void _restartVoiceWindow() {
    if (!Get.isRegistered<OverlayService>()) return;
    final overlay = Get.find<OverlayService>();
    if (!overlay.voiceWakeEnabled.value) {
      overlay.setVoiceWakeEnabled(true);
    }
    _wakeMachine.stop();
    _syncVoiceWake(freshDeclaration: true);
  }

  void _syncVoiceWake({bool freshDeclaration = false}) {
    if (!Get.isRegistered<OverlayService>()) return;
    final overlay = Get.find<OverlayService>();
    // No listening outside a declared session: bubble on + toggle
    // on declares it (the user's own switches), a notification
    // stop un-declares it until the next declaration.
    final session = Get.isRegistered<SessionController>()
        ? Get.find<SessionController>()
        : null;
    var want = overlay.isBubbleRunning.value && overlay.voiceWakeEnabled.value;
    if (want && session != null) {
      if (freshDeclaration) {
        // Tile/widget/shortcut/mic tap: a new declaration clears a
        // previous notification stop. A plain re-sync (bubble
        // already running, stop tapped) must not resurrect it.
        session.declare(SessionSource.voice);
      } else if (session.stopped) {
        want = false;
      } else if (!session.declared) {
        session.declare(SessionSource.voice);
      }
    }
    if (!want) session?.endListening();
    if (want && _wakeMachine.phase == VoiceWakePhase.off) {
      if (session != null && !session.beginListening()) return;
      _wakeMachine.start(DateTime.now());
      _wakeTick?.cancel();
      _wakeTick = Timer.periodic(const Duration(seconds: 5), (_) {
        if (_wakeMachine.tick(DateTime.now())) {
          unawaited(overlay.pushStatus( '«hey loca»'));
        }
      });
      unawaited(_wakeListenLoop());
    } else if (!want && _wakeMachine.phase != VoiceWakePhase.off) {
      _wakeMachine.stop();
      _wakeTick?.cancel();
      unawaited(_speech.stop());
      unawaited(overlay.setListening(false));
    }
  }

  Future<void> _wakeListenLoop() async {
    if (_wakeLoopRunning) return;
    _wakeLoopRunning = true;
    final overlay = Get.find<OverlayService>();
    void vlog(String m) {
      if (Get.isRegistered<AppLogService>()) {
        Get.find<AppLogService>().info('[Voice] $m');
      }
    }

    try {
      // Error/status callbacks are wired to the CURRENT listen
      // session: an STT error must end that session at once and
      // be announced, never swallowed while a zombie "listening"
      // state sits on the gem (2026-12-19: voice command outside
      // the app was never taken and nothing said why).
      Completer<String?>? sessionDone;
      var sessionSawCallback = false;
      var onDevice = true;
      Future<bool> init() async {
        // speech_to_text initialize() early-returns once it has
        // worked and NEVER updates the listeners (verified in
        // 7.3.0 source), so _initSpeech's dummy callbacks would
        // swallow every wake-loop error forever. Assign the
        // plugin's public listener fields directly instead.
        _speech.errorListener = (e) {
          sessionSawCallback = true;
          isListening.value = false;
          vlog('STT error: ${e.errorMsg} permanent=${e.permanent}');
          final done = sessionDone;
          if (done != null && !done.isCompleted) {
            done.complete(e.errorMsg);
          }
        };
        _speech.statusListener = (status) {
          sessionSawCallback = true;
          vlog('STT status: $status');
          if (status == 'done' || status == 'notListening') {
            isListening.value = false;
            final done = sessionDone;
            if (done != null && !done.isCompleted) done.complete(null);
          }
        };
        return _speech.initialize();
      }
      // Register the wake callbacks (direct field assignment in
      // init()) even when STT is already available — see init()
      // for why initialize(onError:) alone never took effect and
      // the loop retried a deaf on-device session every 60 s
      // while showing «عم اسمعك» (2026-12-19 root cause, proven
      // in logcat: LANGUAGE_PACK_ERROR 12, ar-AE pack missing).
      sttAvailable.value = await init();
      var localeId = 'en_US';
      try {
        final locales = await _speech.locales();
        localeId = VoiceHelpers.pickSttLocale(
            locales.map((l) => l.localeId).toList());
      } catch (_) {}
      vlog('wake loop start locale=$localeId onDevice=$onDevice');
      unawaited(const VoiceService().audioEffects().then(
          (fx) => vlog('audio effects available: $fx')));
      var consecutiveErrors = 0;
      var statusShown = false;
      var noResultSessions = 0;
      while (_wakeMachine.listening) {
        if (!sttAvailable.value) {
          consecutiveErrors++;
          if (consecutiveErrors > 5) break;
          unawaited(overlay.pushStatus( 'الصوت غير متاح على الجهاز'));
          await Future<void>.delayed(const Duration(seconds: 3));
          try {
            sttAvailable.value = await init();
          } catch (_) {
            sttAvailable.value = false;
          }
          continue;
        }
        await overlay.setListening(true);
        // No visible flicker on session restarts/noise: the
        // listening status is pushed once per loop, not per
        // session (light sounds must trigger nothing visible).
        if (!statusShown) {
          statusShown = true;
          unawaited(overlay.pushStatus( 'عم اسمعك…'));
        }
        sessionDone = Completer<String?>();
        var gotFinal = false;
        sessionSawCallback = false;
        final vad = VadGate();
        vlog('listen start locale=$localeId onDevice=$onDevice');
        // Dead-session watchdog: a healthy recogniser reports a
        // status/result/error within seconds. Silence for 12 s
        // means the session died without a callback — end it and
        // fall back instead of sitting deaf for the full timeout.
        final watchdog = Timer(const Duration(seconds: 12), () {
          if (!sessionSawCallback) {
            vlog('listen watchdog: no callback in 12s, dead session');
            final done = sessionDone;
            if (done != null && !done.isCompleted) {
              done.complete('dead_session');
            }
          }
        });
        try {
          await _speech.listen(
            onResult: (result) {
              sessionSawCallback = true;
              final words = result.recognizedWords.trim();
              if (!result.finalResult) {
                // Live transcript only for clear speech: noise
                // partials never flash on the gem.
                if (words.isNotEmpty && vad.clearSpeech) {
                  unawaited(overlay.pushStatus( words));
                }
                return;
              }
              if (words.isNotEmpty && !vad.clearSpeech) {
                // Small sound/movement, not clear speech: ignore
                // quietly, no command, no clarify nag, no restart
                // churn (debounce delay in the loop below).
                vlog('ignored noise final peak=${vad.peak} words="$words"');
                final done = sessionDone;
                if (done != null && !done.isCompleted) {
                  done.complete('noise');
                }
                return;
              }
              gotFinal = true;
              // Best of up to 10 alternates by command grammar,
              // then confidence; verb/app mishearings corrected.
              final best = pickBestTranscript([
                for (final a in result.alternates)
                  (words: a.recognizedWords, confidence: a.confidence),
              ]);
              vlog('heard: "$words" best="$best" '
                  'conf=${result.confidence} alts=${result.alternates.length}');
              if (best == null) {
                unawaited(overlay.pushStatus(
                    'ما فهمت منيح، عيد الأمر ببساطة'));
                final done = sessionDone;
                if (done != null && !done.isCompleted) done.complete(null);
                return;
              }
              final command = _wakeMachine.onUtterance(
                  best, DateTime.now());
              if (command != null && command.isNotEmpty) {
                unawaited(overlay.pushStatus( 'فهمت: $command'));
                textController.text = command;
                inputText.value = command;
                _speakNextReply = true;
                unawaited(sendMessage());
              } else if (words.isNotEmpty &&
                  _wakeMachine.phase == VoiceWakePhase.active) {
                // Heard something but it was not a usable command:
                // say so and ask simply, never silent failure.
                unawaited(overlay.pushStatus( 'ما فهمت، عيد الأمر ببساطة'));
              } else {
                unawaited(overlay.pushStatus( 'عم اسمعك…'));
              }
              final done = sessionDone;
              if (done != null && !done.isCompleted) done.complete(null);
            },
            onSoundLevelChange: vad.addLevel,
            listenFor: const Duration(seconds: 55),
            // Longer silence window: fewer session restarts on
            // small sounds, more time to finish a command.
            pauseFor: const Duration(seconds: 10),
            localeId: localeId,
            listenOptions: stt.SpeechListenOptions(
              onDevice: onDevice,
              listenMode: stt.ListenMode.dictation,
              partialResults: true,
            ),
          );
        } catch (e) {
          watchdog.cancel();
          vlog('listen threw: $e');
          consecutiveErrors++;
          if (consecutiveErrors > 5) break;
          await Future<void>.delayed(const Duration(seconds: 2));
          continue;
        }
        final error = await sessionDone.future
            .timeout(const Duration(seconds: 60), onTimeout: () => null);
        watchdog.cancel();
        try {
          await _speech.stop();
        } catch (_) {}
        if (error == 'noise') {
          await Future<void>.delayed(const Duration(milliseconds: 2500));
          continue;
        }
        if (error != null && !gotFinal) {
          // On-device Arabic may simply not be downloaded: say
          // so, then fall back to the system recogniser once,
          // announced on the gem — never silent silence.
          final langError = sttNeedsSystemFallback(error);
          if (onDevice && langError) {
            onDevice = false;
            unawaited(overlay.pushStatus(
                'العربية على الجهاز غير جاهزة — أستخدم معرّف النظام'));
            vlog('on-device unavailable, system recogniser fallback');
            await Future<void>.delayed(const Duration(seconds: 1));
            continue;
          }
          if (error.contains('no_match') ||
              error.contains('speech_timeout')) {
            // Nobody spoke: normal idle on the system recogniser.
            // On-device it can also mean the language pack is
            // missing and every session dies empty — two in a row
            // fall back, announced, instead of deaf retry forever.
            noResultSessions++;
            if (onDevice && noResultSessions >= 2) {
              onDevice = false;
              noResultSessions = 0;
              unawaited(overlay.pushStatus(
                  'العربية على الجهاز غير جاهزة — أستخدم معرّف النظام'));
              vlog('empty on-device sessions, system fallback');
            }
            await Future<void>.delayed(
                const Duration(milliseconds: 400));
            continue;
          }
          consecutiveErrors++;
          unawaited(overlay.pushStatus( 'خطأ صوت: $error'));
          if (consecutiveErrors > 5) break;
          await Future<void>.delayed(const Duration(seconds: 2));
          continue;
        }
        consecutiveErrors = 0;
        if (gotFinal) {
          noResultSessions = 0;
        } else {
          // Session ended 'done' with no final result and no
          // error — exactly how the missing ar-AE pack presents
          // through the plugin (2026-12-19 device log). Two such
          // empty on-device sessions = fall back to the system
          // recogniser, announced; never a silent deaf loop.
          noResultSessions++;
          vlog('empty listen session x$noResultSessions onDevice=$onDevice');
          if (onDevice && noResultSessions >= 2) {
            onDevice = false;
            noResultSessions = 0;
            unawaited(overlay.pushStatus(
                'العربية على الجهاز غير جاهزة — أستخدم معرّف النظام'));
            vlog('empty on-device sessions, system fallback');
          }
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
      }
    } catch (e) {
      unawaited(overlay.pushStatus( 'الصوت غير متاح على الجهاز'));
      vlog('wake loop died: $e');
    } finally {
      _wakeLoopRunning = false;
      await overlay.setListening(false);
      if (_wakeMachine.listening) {
        _wakeMachine.stop();
        _wakeTick?.cancel();
      }
    }
  }

  Future<void> _initSpeech() async {
    try {
      sttAvailable.value = await _speech.initialize(
        onError: (_) => isListening.value = false,
        onStatus: (status) {
          if (status == 'done' || status == 'notListening') {
            isListening.value = false;
          }
        },
      );
    } catch (_) {
      sttAvailable.value = false;
    }
  }

  Future<void> toggleListening() async {
    try {
      if (isListening.value) {
        await _speech.stop();
        isListening.value = false;
        return;
      }
      if (!sttAvailable.value) {
        try {
          final ok = await _speech.initialize();
          sttAvailable.value = ok;
        } catch (_) {
          sttAvailable.value = false;
        }
        if (!sttAvailable.value) return;
      }
      // Arabic first: prefer an ar_* locale the device offers,
      // fall back to en_US (VoiceHelpers.pickSttLocale).
      var localeId = 'en_US';
      try {
        final locales = await _speech.locales();
        localeId = VoiceHelpers.pickSttLocale(
            locales.map((l) => l.localeId).toList());
      } catch (_) {
        // Keep the en_US fallback.
      }
      // Voice task: in Phone Bot — or while an approval waits, so
      // a spoken نعم/موافق answers it — the final result auto-sends
      // and the reply is spoken. Elsewhere voice only fills the
      // field, exactly as before.
      _voiceAutoSend = activeBotId.value == Bot.phoneBotId ||
          (Get.isRegistered<AgentService>() &&
              Get.find<AgentService>().hasPendingDestructive);
      await _voice.stop();
      await _speech.listen(
        onResult: (result) {
          textController.text = result.recognizedWords;
          inputText.value = result.recognizedWords;
          // Phase 5: saying a saved routine's name (or a routine
          // command) runs it by voice in any bot, spoken reply
          // included — one word is the whole point of a routine.
          final routineVoice = result.finalResult &&
              PhoneRoutines.parse(
                      result.recognizedWords, _hive.getRoutines()) !=
                  null;
          if (result.finalResult &&
              (_voiceAutoSend || routineVoice) &&
              result.recognizedWords.trim().isNotEmpty) {
            _voiceAutoSend = false;
            isListening.value = false;
            _speakNextReply = true;
            unawaited(sendMessage());
          }
        },
        listenFor: const Duration(seconds: 60),
        pauseFor: const Duration(seconds: 4),
        localeId: localeId,
      );
      isListening.value = true;
    } catch (_) {
      isListening.value = false;
    }
  }

  @override
  void onClose() {
    _spacesEnabledWorker?.dispose();
    _scrollTimer?.cancel();
    if (_scrollListenerAttached) {
      scrollController.removeListener(_handleUserScroll);
    }
    textController.dispose();
    inputFocus.dispose();
    scrollController.dispose();
    super.onClose();
  }

  // ─── Session Management ─────────────────────────

  void acceptBatchMode() {
    batchModeAccepted.value = true;
    _hive.setSetting(AppConstants.keyBatchModeWarningAccepted, true);
  }

  void loadSessions() {
    final raw = _hive.getAllSessions();
    sessions.value = raw.map((m) => ChatSession.fromMap(m)).toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  /// Binds the live space to what is stored: the current chat's own space
  /// when it has one, else the last space the user picked. Only called
  /// while spaces are enabled (at launch and when switched back on).
  void _restoreStoredSpace() {
    final sessionSpace = _currentSession?.spaceId;
    if (sessionSpace != null && sessionSpace.isNotEmpty) {
      activeSpaceId.value =
          (_hive.getSpace(sessionSpace) ?? Space.general).id;
      return;
    }
    final lastSpace = _hive.getSetting<String>(
      AppConstants.keyLastSpaceId,
      defaultValue: Space.general.id,
    );
    activeSpaceId.value =
        (_hive.getSpace(lastSpace ?? '') ?? Space.general).id;
  }

  /// Binds the live bot to what is stored: the current chat's own bot
  /// when it has one, else the last bot the user picked. Bots are on
  /// by default, so this always runs at launch — unlike spaces, there
  /// is no "off" state to skip.
  void _restoreStoredBot() {
    final sessionBot = _currentSession?.botId;
    if (sessionBot != null && sessionBot.isNotEmpty) {
      activeBotId.value = (_hive.getBot(sessionBot) ?? Bot.generalBot).id;
      return;
    }
    final lastBot = _hive.getSetting<String>(
      AppConstants.keyLastBotId,
      defaultValue: Bot.generalBotId,
    );
    activeBotId.value = (_hive.getBot(lastBot ?? '') ?? Bot.generalBot).id;
  }

  void createNewChat() {
    final id = _uuid.v4();
    // The new chat inherits the space the user is in right now — only
    // when spaces are enabled. While off, a session carries no space at
    // all, exactly like chats created before spaces existed.
    // The bot is always bound: bots are on by default and General Bot
    // is the default for every new chat.
    final session = ChatSession(
      id: id,
      title: 'ui_new_chat_2'.loc,
      spaceId: spacesEnabled ? activeSpaceId.value : null,
      botId: activeBotId.value,
      chatMode: isOpencodeDirect ? 'opencode' : null,
    );
    _hive.saveSession(id, session.toMap());
    sessions.insert(0, session);
    openChat(id);
  }

  /// Binds the current chat to another space (Phase 4).
  ///
  /// A chat with history is never reinterpreted: switching space there
  /// starts a fresh chat in the chosen space, and the old session keeps
  /// the space it actually ran in. An empty chat is rebound in place.
  /// The choice is remembered for the next new chat.
  Future<void> setActiveSpace(String spaceId) async {
    // Nothing to switch to while spaces are off, and the stored last
    // space must not be rewritten by a hidden code path.
    if (!spacesEnabled) return;
    final space = _hive.getSpace(spaceId) ?? Space.general;
    activeSpaceId.value = space.id;

    // Bind the chat first, synchronously, so the UI flips at once; the
    // small writes below only persist what is already decided.
    final current = _currentSession;
    if (current != null) {
      if (messages.isNotEmpty) {
        createNewChat();
      } else {
        final updated = current.copyWith(spaceId: space.id);
        await _hive.saveSession(updated.id, updated.toMap());
        _replaceSession(updated);
      }
    }
    await _hive.setSetting(AppConstants.keyLastSpaceId, space.id);
  }

  /// Binds the current chat to another bot.
  ///
  /// A chat with history is never reinterpreted: switching bot there
  /// starts a fresh chat with the chosen bot, and the old session keeps
  /// the bot it actually ran with. An empty chat is rebound in place.
  /// The choice is remembered for the next new chat. No enable gate:
  /// bots are on by default.
  Future<void> setActiveBot(String botId) async {
    final bot = _hive.getBot(botId) ?? Bot.generalBot;
    activeBotId.value = bot.id;
    activeChatMode.value = 'bot';

    // Bind the chat first, synchronously, so the UI flips at once; the
    // small writes below only persist what is already decided.
    final current = _currentSession;
    if (current != null) {
      if (messages.isNotEmpty) {
        createNewChat();
      } else {
        final updated =
            current.copyWith(botId: bot.id, chatMode: 'bot');
        await _hive.saveSession(updated.id, updated.toMap());
        _replaceSession(updated);
      }
    }
    await _hive.setSetting(AppConstants.keyLastBotId, bot.id);
  }

  /// Switches this chat between bot mode and direct opencode.
  /// Same rule as bots: a chat with history is never reinterpreted
  /// — switching starts a fresh chat in the chosen mode, and the
  /// old session keeps the mode (and opencode session) it ran in.
  Future<void> setChatMode(String mode) async {
    final target = mode == 'opencode' ? 'opencode' : 'bot';
    if (target == activeChatMode.value) return;
    activeChatMode.value = target;
    final current = _currentSession;
    if (current != null) {
      if (messages.isNotEmpty) {
        createNewChat();
      } else {
        final updated = current.copyWith(chatMode: target);
        await _hive.saveSession(updated.id, updated.toMap());
        _replaceSession(updated);
      }
    }
  }

  ChatSession? get _currentSession {
    final id = currentSessionId.value;
    if (id.isEmpty) return null;
    return sessions.firstWhereOrNull((s) => s.id == id);
  }

  void _replaceSession(ChatSession session) {
    final idx = sessions.indexWhere((s) => s.id == session.id);
    if (idx >= 0) sessions[idx] = session;
  }

  void _resetInferenceContext() {
    final inference = Get.find<InferenceService>();
    if (inference.isModelLoaded.value) {
      unawaited(inference.resetConversation());
    }
  }

  void openChat(String sessionId) {
    stopGenerating(force: true);
    currentSessionId.value = sessionId;
    // A chat reads the bot it was created with; pre-bot sessions are
    // General Bot. Switching happens only through setActiveBot().
    final sessionBot =
        sessions.firstWhereOrNull((s) => s.id == sessionId)?.botId;
    activeBotId.value =
        (_hive.getBot(sessionBot ?? '') ?? Bot.generalBot).id;
    activeChatMode.value =
        sessions.firstWhereOrNull((s) => s.id == sessionId)?.chatMode ==
                'opencode'
            ? 'opencode'
            : 'bot';
    // A chat reads the space it was created in; pre-space sessions are
    // General. Switching happens only through setActiveSpace().
    // While spaces are off the live space is left alone: nothing reads
    // it, and the stored choice must survive untouched.
    if (spacesEnabled) {
      final sessionSpace =
          sessions.firstWhereOrNull((s) => s.id == sessionId)?.spaceId;
      activeSpaceId.value =
          (_hive.getSpace(sessionSpace ?? '') ?? Space.general).id;
    }
    final raw = _hive.getMessagesForChat(sessionId);
    messages.value = raw.map((m) => ChatMessage.fromMap(m)).toList()
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    final inference = Get.find<InferenceService>();
    if (inference.isModelLoaded.value) {
      inference.refreshContextInfo();
    }
    _resetInferenceContext();
    _scrollToBottom(force: true);
    // The last model loads itself when a chat starts — no Load press.
    _autoLoadLastModel();
  }

  /// Local may be used for the next reply: plain chat runs local, or the
  /// agent tools are on with a brain mode that can fall back to local.
  bool get _localMayBeUsed {
    final settings = Get.find<SettingsController>();
    if (settings.inferenceMode.value == 'local') return true;
    if (Get.isRegistered<AgentService>()) {
      final agent = Get.find<AgentService>();
      return agent.toolsEnabled.value && agent.brainMode.value != 'cloud';
    }
    return false;
  }

  /// Fire-and-forget: load the last model so the chat is ready to answer
  /// locally. No-op when local can't be used or nothing is ready to load.
  void _autoLoadLastModel() {
    if (!_localMayBeUsed) return;
    if (!Get.isRegistered<ModelController>()) return;
    unawaited(Get.find<ModelController>()
        .autoLoadLastModel(localMayBeUsed: true));
  }

  /// Saves an explicit "remember …" request directly, without waiting
  /// for the model to call the `remember` tool (it often does not).
  /// Gated on the memory toggle, exactly like the tool — when memory
  /// is off, nothing is saved. Phase 4: a space that keeps no
  /// long-term memory (Private) saves nothing, and a space-scoped
  /// space saves the fact under its own id so no other space reads
  /// it. A save failure never breaks sending. While spaces are off the
  /// fact is saved globally, exactly as before spaces existed.
  /// Bots: a bot-scoped bot saves the fact under its own id so no
  /// other bot reads it. The bot scope wins over the space scope —
  /// the bot is who the chat talks to; the space is only its context.
  Future<void> _saveExplicitRememberRequest(String text) async {
    final fact = extractRememberRequest(text);
    if (fact == null) return;
    if (!Get.isRegistered<AgentMemoryService>()) return;
    final memory = Get.find<AgentMemoryService>();
    if (!memory.enabled.value) return;
    final space = policySpace;
    if (space != null && !space.memory.longTerm) return;
    final bot = policyBot;
    if (!bot.memory.longTerm) return;
    final botScope = bot.memory.scope == BotMemoryScope.bot;
    final spaceScope =
        !botScope && space != null && space.memory.scope == SpaceMemoryScope.space;
    try {
      await memory.remember(
        fact,
        scope: botScope
            ? MemoryFactScope.bot
            : spaceScope
                ? MemoryFactScope.space
                : MemoryFactScope.global,
        spaceId: spaceScope ? space.id : null,
        botId: botScope ? bot.id : null,
      );
    } catch (_) {
      // A save failure must never break sending the message.
    }
  }

  /// The honest refusal text when the active space forbids cloud
  /// inference for this run, or null when the run may proceed.
  ///
  /// Private promises local-only. A cloud inference mode is refused
  /// before any cloud call, and so is a local run with no local model
  /// loaded (the local engine would only return an error, and an
  /// agent loop could otherwise escalate). The agent brain set to
  /// cloud is refused too: the loop itself is also cloud-locked for
  /// Private, this just tells the user up front. Never a silent
  /// cloud fallback — that would break the space's promise. While spaces
  /// are off nothing is locked.
  String? spaceCloudRefusal({
    required String inferenceMode,
    required bool localModelLoaded,
  }) {
    if (!spacesEnabled) return null;
    final space = activeSpace;
    if (space.cloud != SpaceCloudPolicy.localOnly) return null;
    if (inferenceMode != 'local') {
      return '${space.name} space is local-only — inference is set to '
          'cloud. Load a local model in Models, or switch this chat to '
          'another space. This chat will not use the cloud.';
    }
    if (!localModelLoaded) {
      return '${space.name} space is local-only — no local model is '
          'loaded. Load a GGUF or LiteRT-LM model in Models, or switch '
          'this chat to another space. This chat will not use the cloud.';
    }
    if (Get.isRegistered<AgentService>()) {
      final agent = Get.find<AgentService>();
      if (agent.toolsEnabled.value && agent.brainMode.value == 'cloud') {
        return '${space.name} space is local-only — the agent brain is '
            'set to cloud. Set the brain to local or both in Settings, '
            'or switch this chat to another space. This chat will not '
            'use the cloud.';
      }
    }
    return null;
  }

  /// The honest refusal text when the active bot forbids cloud
  /// inference for this run, or null when the run may proceed.
  /// Mirrors [spaceCloudRefusal] exactly, naming the bot instead of
  /// the space. No built-in bot is local-only, so this is dormant
  /// until a local-only bot exists — the mechanism is proven by
  /// test, not by a built-in.
  String? botCloudRefusal({
    required String inferenceMode,
    required bool localModelLoaded,
  }) {
    final bot = activeBot;
    if (bot.cloud != BotCloudPolicy.localOnly) return null;
    if (inferenceMode != 'local') {
      return '${bot.name} is local-only — inference is set to '
          'cloud. Load a local model in Models, or switch this chat to '
          'another bot. This chat will not use the cloud.';
    }
    if (!localModelLoaded) {
      return '${bot.name} is local-only — no local model is '
          'loaded. Load a GGUF or LiteRT-LM model in Models, or switch '
          'this chat to another bot. This chat will not use the cloud.';
    }
    if (Get.isRegistered<AgentService>()) {
      final agent = Get.find<AgentService>();
      if (agent.toolsEnabled.value && agent.brainMode.value == 'cloud') {
        return '${bot.name} is local-only — the agent brain is '
            'set to cloud. Set the brain to local or both in Settings, '
            'or switch this chat to another bot. This chat will not '
            'use the cloud.';
      }
    }
    return null;
  }

  void deleteChat(String sessionId) => deleteChats([sessionId]);

  /// Deletes several sessions at once (multi-delete in the chat list).
  /// Stops generation once if the open chat is among them and loading;
  /// clears the open chat when it is deleted. No-op for an empty set.
  void deleteChats(Iterable<String> sessionIds) {
    final ids = sessionIds.toSet();
    if (ids.isEmpty) return;
    if (ids.contains(currentSessionId.value) && isLoading.value) {
      stopGenerating(force: true);
    }
    for (final id in ids) {
      _hive.deleteSession(id);
    }
    sessions.removeWhere((s) => ids.contains(s.id));
    if (ids.contains(currentSessionId.value)) {
      currentSessionId.value = '';
      messages.clear();
    }
  }

  // ─── Image Handling ─────────────────────────────

  Future<void> pickImage({ImageSource source = ImageSource.gallery}) async {
    final picker = ImagePicker();
    final file = await picker.pickImage(
      source: source,
      maxWidth: _visionImageMaxSide.toDouble(),
      maxHeight: _visionImageMaxSide.toDouble(),
      imageQuality: _visionImageJpegQuality,
    );
    if (file != null) {
      selectedImagePath.value = file.path;
      selectedImageBase64.value = null;
      selectedFileName.value = file.name;
      selectedFilePath.value = file.path;
      selectedFileType.value = 'image';
      selectedFileSize.value = await file.length();
      selectedFileContent.value = null;
      _checkVisionSupport();
    }
  }

  void clearImage({bool deleteFile = true}) {
    final path = selectedImagePath.value;
    selectedImagePath.value = null;
    selectedImageBase64.value = null;
    if (deleteFile && path != null && path.isNotEmpty) {
      try {
        final f = File(path);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
    if (selectedFileType.value == 'image') {
      clearFile();
    }
  }

  void _checkVisionSupport() {
    final s = Get.find<SettingsController>();
    if (s.inferenceMode.value != 'cloud') return;

    final provider = s.cloudProvider.value;
    String modelName = '';
    switch (provider) {
      case 'anthropic':
        modelName = s.anthropicModel.value;
        break;
      case 'google':
        modelName = s.googleModel.value;
        break;
      case 'kimi':
        modelName = s.kimiModel.value;
        break;
      case 'stability':
        modelName = s.stabilityModel.value;
        break;
      case 'nvidia':
        modelName = s.nvidiaModel.value;
        break;
      case 'openrouter':
        modelName = s.openRouterModel.value;
        break;
      case 'deepseek':
        modelName = s.deepSeekModel.value;
        break;
      case 'groq':
        modelName = s.groqModel.value;
        break;
      case 'cerebras':
        modelName = s.cerebrasModel.value;
        break;
      case 'mistral':
        modelName = s.mistralModel.value;
        break;
      case 'custom':
        modelName = s.customCloudModel.value;
        break;
      default:
        modelName = s.openaiModel.value;
        break;
    }

    // One source of truth for "can this cloud model see images"
    // ([CloudService.modelSupportsVision]) — the agent's vision gate
    // reads the same list.
    final isVision = CloudService.modelSupportsVision(modelName);

    if (!isVision) {
      showToast(
        'Warning: Text-Only Model',
        'The selected model ($modelName) might not support images. If you get an error, switch to a vision model (like Gemini, GPT-4o, or Claude 3).',
        tone: ToastTone.warning,
        duration: const Duration(seconds: 6),
      );
    }
  }

  /// [documentsOnly] limits the picker to PDF/DOCX/text/code — used for
  /// text-only local models (e.g. GGUF) that can't take images or audio.
  Future<void> pickFile({bool documentsOnly = false}) async {
    try {
      const mediaExtensions = {
        'png', 'jpg', 'jpeg', 'webp', 'gif', 'heic', //
        'mp3', 'm4a', 'wav', 'aac', 'ogg', 'flac',
      };
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: [
          'png',
          'jpg',
          'jpeg',
          'webp',
          'gif',
          'heic',
          'pdf',
          'docx',
          'mp3',
          'm4a',
          'wav',
          'aac',
          'ogg',
          'flac',
          'txt',
          'md',
          'json',
          'csv',
          'log',
          'yaml',
          'yml',
          'xml',
          'dart',
          'kt',
          'java',
          'js',
          'ts',
          'py'
        ].where((e) => !documentsOnly || !mediaExtensions.contains(e)).toList(),
        withData: kIsWeb,
      );
      if (result == null) return;
      final file = result.files.single;
      final extension = file.extension?.toLowerCase() ?? '';
      final fileType = _attachmentTypeForExtension(extension);

      // Reject unsupported or extension-less files
      if (documentsOnly && (fileType == 'image' || fileType == 'audio')) {
        showToast(
          'Not supported by this model',
          'This model reads text only. Attach a PDF, DOCX, or text/code file.',
          tone: ToastTone.warning,
        );
        return;
      }

      if (extension.isEmpty || fileType == 'file') {
        showToast(
          'Unsupported file',
          'Only images, audio, PDF, DOCX, and text/code files are supported.',
          tone: ToastTone.warning,
        );
        return;
      }

      if (fileType == 'image') {
        final bytes = file.bytes ??
            (file.path != null ? await File(file.path!).readAsBytes() : null);
        if (bytes == null) return;
        final optimizedPath = await _prepareVisionImagePath(
          bytes: bytes,
          originalName: file.name,
          fallbackPath: file.path,
        );

        selectedFileName.value = file.name;
        selectedFilePath.value = optimizedPath;
        selectedFileType.value = 'image';
        selectedFileSize.value = await File(optimizedPath).length();
        selectedFileContent.value = null;
        selectedImagePath.value = optimizedPath;
        selectedImageBase64.value = null;
        _checkVisionSupport();
        return;
      }

      selectedFileName.value = file.name;
      selectedFilePath.value = file.path;
      selectedFileType.value = fileType;
      selectedFileSize.value = file.size;
      selectedFileContent.value = null;

      selectedImagePath.value = null;
      selectedImageBase64.value = null;

      if (fileType == 'pdf' || fileType == 'docx') {
        final path = file.path;
        if (path != null) {
          try {
            var content = await DocumentExtractorService.extractText(
              path,
              extension,
            );
            selectedFileContent.value = _fitToContext(content);
          } catch (e) {
            Get.find<AppLogService>().warning(
              'Document extraction failed',
              details: e,
            );
            selectedFileContent.value =
                '[Could not extract text from ${selectedFileName.value}: $e]';
          }
        }
      } else if (fileType == 'text') {
        final bytes = file.bytes ??
            (file.path != null ? await File(file.path!).readAsBytes() : null);
        if (bytes == null) return;
        selectedFileSize.value = file.size > 0 ? file.size : bytes.length;
        selectedFileContent.value =
            _fitToContext(utf8.decode(bytes, allowMalformed: true));
      }
    } catch (e) {
      Get.find<AppLogService>().warning('File attachment failed', details: e);
      showToast('File not attached', '$e', tone: ToastTone.error);
    }
  }

  /// Trims extracted document text so it fits the model's context window.
  /// Cloud models get up to 12k chars; local models get roughly half their
  /// context (~4 chars per token), leaving room for history and the reply.
  String _fitToContext(String content) {
    var limit = 12000;
    final s = Get.find<SettingsController>();
    if (s.inferenceMode.value == 'local') {
      final inf = Get.find<InferenceService>();
      final ctx = inf.contextTokensTotal.value > 0
          ? inf.contextTokensTotal.value
          : s.contextSize.value;
      if (ctx > 0) limit = (ctx * 2).clamp(2000, 12000).toInt();
    }
    if (content.length <= limit) return content;
    return '${content.substring(0, limit)}\n\n[File truncated to fit the model\'s context window]';
  }

  void clearFile() {
    selectedFileName.value = null;
    selectedFileContent.value = null;
    selectedFilePath.value = null;
    selectedFileType.value = null;
    selectedFileSize.value = 0;
  }

  Future<String> _prepareVisionImagePath({
    required Uint8List bytes,
    required String originalName,
    String? fallbackPath,
  }) async {
    final resized = await compute(_resizeVisionImageBytes, {'bytes': bytes});
    if (resized == null) {
      if (fallbackPath != null && fallbackPath.isNotEmpty) return fallbackPath;
      final tempDir = await getTemporaryDirectory();
      final failedDecodeFile = File(
        '${tempDir.path}/ai_chat_image_${DateTime.now().millisecondsSinceEpoch}_$originalName',
      );
      await failedDecodeFile.writeAsBytes(bytes, flush: false);
      return failedDecodeFile.path;
    }

    if (resized.length == bytes.length &&
        fallbackPath != null &&
        fallbackPath.isNotEmpty) {
      return fallbackPath;
    }

    final tempDir = await getTemporaryDirectory();
    final file = File(
      '${tempDir.path}/ai_chat_vision_${DateTime.now().millisecondsSinceEpoch}.jpg',
    );
    await file.writeAsBytes(resized, flush: false);
    return file.path;
  }

  // ─── Send Message ───────────────────────────────

  Future<void> generateBatch() async {
    if (batchPrompts.isEmpty || isLoading.value || isStreaming.value) return;

    // Copy the list to avoid concurrent modification issues
    final promptsToRun = List<String>.from(batchPrompts);
    batchPrompts.clear();
    lastBatchImagesBase64.clear();

    final generatedImagesBase64 = <String>[];
    _batchCancelled = false;

    for (final prompt in promptsToRun) {
      if (_batchCancelled) break;
      textController.text = prompt;
      // sendMessage() returns once this prompt's generation has finished.
      await sendMessage();
      if (_batchCancelled) break; // User tapped stop

      // Capture generated image
      final lastMsg = messages.lastOrNull;
      if (lastMsg != null &&
          lastMsg.role == 'assistant' &&
          lastMsg.imageBase64 != null) {
        generatedImagesBase64.add(lastMsg.imageBase64!);
      }

      // Add a small delay between generations to let UI breathe
      await Future.delayed(const Duration(milliseconds: 1000));
    }

    if (generatedImagesBase64.isNotEmpty) {
      lastBatchImagesBase64.value = generatedImagesBase64;
    }
  }

  Future<void> downloadLastBatch() async {
    if (lastBatchImagesBase64.isEmpty) return;
    try {
      final hasAccess = await Gal.hasAccess();
      if (!hasAccess) {
        final granted = await Gal.requestAccess();
        if (!granted) {
          showToast(
              'Permission Denied', 'Cannot save images without gallery access.',
              tone: ToastTone.error);
          return;
        }
      }
      for (final base64 in lastBatchImagesBase64) {
        await Gal.putImageBytes(base64Decode(base64));
      }
      showToast(
          'Success', 'Saved ${lastBatchImagesBase64.length} images to gallery.',
          tone: ToastTone.success);
      lastBatchImagesBase64.clear();
    } catch (e) {
      showToast('Error', 'Failed to save images: $e', tone: ToastTone.error);
    }
  }

  /// Sends the typed (or voice-filled) message. A voice task's
  /// reply is spoken Arabic: the exact approval question when an
  /// action waits for approval, else a short summary of the final
  /// assistant reply. Typed sends never speak.
  Future<void> sendMessage() async {
    final speak = _speakNextReply;
    _speakNextReply = false;
    await _sendMessage();
    if (!speak) return;
    if (Get.isRegistered<AgentService>()) {
      final pending = Get.find<AgentService>().pendingDestructiveCall;
      if (pending != null) {
        await _voice.speak(
            VoiceHelpers.approvalQuestionForPending(pending));
        return;
      }
    }
    final last = messages.lastOrNull;
    if (last != null && last.role == 'assistant') {
      await _voice.speak(VoiceHelpers.spokenSummary(
          splitThoughtTags(last.content).answer));
    }
  }

  /// Approval card موافق: runs the pending action through the
  /// existing gate and reports its output in chat.
  Future<void> approvePending() async {
    if (!Get.isRegistered<AgentService>()) return;
    final output = await Get.find<AgentService>().runPendingDestructive() ??
        'Nothing to run.';
    _saveAssistantMessage(content: output);
    _scrollToBottom(force: true);
  }

  /// Approval card إلغاء: clears the pending action; nothing is
  /// sent or executed.
  void cancelPending() {
    if (!Get.isRegistered<AgentService>()) return;
    Get.find<AgentService>().clearPendingDestructive();
    _saveAssistantMessage(
        content: 'ألغيت الإجراء. لم يُرسل ولم يُنفذ شيء.');
    _scrollToBottom(force: true);
  }

  Future<void> _sendMessage() async {
    final text = textController.text.trim();
    final hasAttachment =
        selectedImagePath.value != null || selectedFileName.value != null;
    if (text.isEmpty && !hasAttachment) return;
    if (isLoading.value || isStreaming.value) return;
    // Session first, while still idle: createNewChat opens the chat,
    // which force-stops any in-flight generation — it must not see
    // this send as in-flight and cancel it.
    if (currentSessionId.value.isEmpty) {
      createNewChat();
    }
    // One tap, one action: a send is accepted only while idle, and
    // busy is marked synchronously before the first await so the
    // button flips to Stop exactly once and a second tap (or the
    // same tap echoing) cannot also fire. The guard stamps the
    // generation start; stopGenerating ignores a stop inside the
    // grace window after it (device proof 2026-12-16: one send tap
    // registered Stop+send together and cancelled instantly).
    if (!_sendStopGuard.trySend(DateTime.now(),
        busy: isLoading.value || isStreaming.value)) {
      return;
    }
    isLoading.value = true;

    // Deterministic memory save, before routing: when the user
    // explicitly asks to remember something ("Remember …", "تذكر …"),
    // save the fact directly via AgentMemoryService, independent of
    // the model and the brain. The model often answers such a request
    // in prose without ever calling the `remember` tool, so nothing
    // was ever saved. Awaiting here means the fact is stored before
    // the run starts, so this run's own context already includes it.
    // A save failure never breaks sending.
    if (!isOpencodeDirect) {
      await _saveExplicitRememberRequest(text);
    }

    final fileName = selectedFileName.value;
    final fileContent = selectedFileContent.value;
    final filePath = selectedFilePath.value;
    final fileType = selectedFileType.value;
    final fileSize = selectedFileSize.value;
    final imagePath = selectedImagePath.value;
    final imageBase64 = selectedImageBase64.value;
    final visibleText =
        text.isEmpty ? _defaultAttachmentPrompt(fileType) : text;
    var effectiveText = (fileContent != null && fileContent.trim().isNotEmpty)
        ? '$visibleText\n\nAttached file: $fileName\n```text\n$fileContent\n```'
        : visibleText;

    // Phase 5 — saved routines: a bare routine name (or شغّل/روتين
    // <name>, run <name>) expands to its saved task and runs
    // through the same agent loop and brakes as typing it —
    // prepareMessage approval included. Save/list/delete are
    // deterministic and answered below without the model. Never
    // with an attachment, never in direct opencode mode.
    final routineIntent = (hasAttachment || isOpencodeDirect)
        ? null
        : PhoneRoutines.parse(text, _hive.getRoutines());
    if (routineIntent is RunRoutineIntent) {
      effectiveText = PhoneRoutines.expansionFor(routineIntent.routine);
    }

    // Busy was already marked synchronously at send acceptance.

    // Encode image to base64 if it's not already pre-encoded, so the message
    // saved in history contains the image bytes and is 100% stable.
    String? imgBase64 = imageBase64;
    if (imgBase64 == null && imagePath != null && !kIsWeb) {
      try {
        imgBase64 = base64Encode(await File(imagePath).readAsBytes());
      } catch (_) {}
    }

    // Add user message
    final userMsg = ChatMessage(
      id: _uuid.v4(),
      chatId: currentSessionId.value,
      role: 'user',
      content: effectiveText,
      imageBase64: imgBase64, // Always save the encoded base64 string
      imagePath: imagePath,
      fileName: fileName,
      fileContent: fileContent,
      filePath: filePath,
      fileType: fileType,
      fileSize: fileSize > 0 ? fileSize : null,
    );
    messages.add(userMsg);
    _hive.saveMessage(userMsg.id, userMsg.toMap());

    // Clear input preview UI state — but KEEP the physical file on disk
    // because the native inference engine needs to read it during generation.
    textController.clear();
    inputText.value = '';
    clearImage(deleteFile: false); // Reset visual fields, do NOT delete file!
    clearFile();
    _scrollToBottom(force: true);

    // Update session title (use first message as title)
    if (messages.where((m) => m.role == 'user').length == 1) {
      final title = visibleText.length > 40
          ? '${visibleText.substring(0, 40)}...'
          : visibleText;
      final session =
          sessions.firstWhere((s) => s.id == currentSessionId.value);
      final updated = session.copyWith(title: title, lastMessage: visibleText);
      _hive.saveSession(updated.id, updated.toMap());
      final idx = sessions.indexWhere((s) => s.id == updated.id);
      if (idx >= 0) sessions[idx] = updated;
    }

    // Direct opencode: the message goes straight to opencode in
    // the guest. No local model is loaded or invoked, no plan or
    // tool layer runs — the reply is opencode's own words.
    if (isOpencodeDirect) {
      await _sendOpencodeDirect(
        task: effectiveText,
        hasImage: imagePath != null || imgBase64 != null,
      );
      return;
    }

    // Safety net: local may be used but no model is loaded yet — try the
    // last model before generating. Returns immediately when there is no
    // last model, so cloud still works.
    if (_localMayBeUsed && Get.isRegistered<ModelController>()) {
      await Get.find<ModelController>()
          .autoLoadLastModel(localMayBeUsed: true);
    }

    // Bots slice 4 — a pending destructive approval: the user's
    // next message answers it. An exact approval word runs the
    // stored command and its output IS the reply; anything else
    // cancels it and the message proceeds normally. Runs before
    // the refusal check: answering the pending question wins over
    // a cloud refusal for this turn (the command is local).
    if (Get.isRegistered<AgentService>()) {
      final agent = Get.find<AgentService>();
      if (agent.hasPendingDestructive) {
        if (PhoneBotSafety.isApproval(text)) {
          final output = await agent.runPendingDestructive() ??
              'Nothing to run.';
          _saveAssistantMessage(content: output);
          isLoading.value = false;
          isStreaming.value = false;
          streamingAttachmentType.value = null;
          _scrollToBottom(force: true);
          return;
        }
        agent.clearPendingDestructive();
      }
    }

    // Phase 5: routine save/list/delete — deterministic, no model
    // call, answered in Arabic first. Deleting a routine deletes
    // only that saved task, nothing on the phone.
    if (routineIntent is SaveRoutineIntent ||
        routineIntent is ListRoutinesIntent ||
        routineIntent is DeleteRoutineIntent) {
      final String reply;
      if (routineIntent is SaveRoutineIntent) {
        final saved = await _hive.saveRoutine(
            name: routineIntent.name, task: routineIntent.task);
        reply = saved == null
            ? 'لم أحفظ الروتين: الاسم يجب أن يكون كلمة واحدة '
                'والمهمة غير فارغة. / Routine not saved: the name '
                'must be one word and the task non-empty.'
            : 'حفظت الروتين «${saved.name}». قل «${saved.name}» '
                'لتشغيله. / Saved routine "${saved.name}" — say its '
                'name to run it.';
      } else if (routineIntent is DeleteRoutineIntent) {
        final removed =
            await _hive.deleteRoutineByName(routineIntent.routine.name);
        reply = removed
            ? 'حذفت الروتين «${routineIntent.routine.name}». / '
                'Deleted routine "${routineIntent.routine.name}".'
            : 'لم أجد روتيناً بهذا الاسم. / No routine with that name.';
      } else {
        reply = PhoneRoutines.listMessage(_hive.getRoutines());
      }
      _saveAssistantMessage(content: reply);
      isLoading.value = false;
      isStreaming.value = false;
      streamingAttachmentType.value = null;
      _scrollToBottom(force: true);
      return;
    }

    // Phase 4 slice 3 — the space policy runs before any model call:
    // a local-only space (Private) refuses a cloud run, or a local run
    // with no model loaded, with an honest message. Placed after the
    // auto-load above so a saved local model still gets its chance.
    // Never a silent cloud fallback — that would break the promise.
    final inferenceMode = _hive.getSetting(
          AppConstants.keyInferenceMode,
          defaultValue: 'local',
        ) ??
        'local';
    final localModelLoaded = Get.isRegistered<InferenceService>() &&
        Get.find<InferenceService>().isModelLoaded.value;
    final refusal = botCloudRefusal(
          inferenceMode: inferenceMode,
          localModelLoaded: localModelLoaded,
        ) ??
        spaceCloudRefusal(
          inferenceMode: inferenceMode,
          localModelLoaded: localModelLoaded,
        );
    if (refusal != null) {
      _saveAssistantMessage(content: refusal);
      isLoading.value = false;
      isStreaming.value = false;
      streamingAttachmentType.value = null;
      _scrollToBottom(force: true);
      return;
    }

    // Start generating
    final generationId = ++_generationSerial;
    isLoading.value = true;
    isStreaming.value = true;
    streamingAttachmentType.value =
        (imagePath != null || fileType == 'audio') ? fileType : null;
    streamingResponse.value = '';
    _followStreaming = true;
    _scrollToBottom(force: true);

    try {
      DateTime? thoughtStartedAt;
      int? thoughtDurationSeconds;

      void trackThoughtTiming() {
        final parts = splitThoughtTags(streamingResponse.value);
        if (parts.hasThought && parts.isThinking && thoughtStartedAt == null) {
          thoughtStartedAt = DateTime.now();
        }
        if (parts.hasThought &&
            !parts.isThinking &&
            thoughtStartedAt != null &&
            thoughtDurationSeconds == null) {
          thoughtDurationSeconds =
              DateTime.now().difference(thoughtStartedAt!).inSeconds;
        }
      }

      String rawResponse;
      // Source badge for the saved reply: who actually answered.
      String? sourceKind;
      String? sourceProvider;
      String? sourceModel;
      // Base image message saved BEFORE face refinement runs, so a
      // refine crash/failure can never lose the finished base
      // image. The refined result updates this same message.
      String? baseImageMessageId;
      var imageMessageAlreadySaved = false;

      // Build conversation history
      final history = messages
          .where((m) => m.role == 'user' || m.role == 'assistant')
          .map((m) => {
                'role': m.role,
                'content': m.role == 'assistant'
                    ? splitThoughtTags(m.content).answer
                    : m.content,
              })
          .toList();

      // Phase 1: the model sees the budgeted packet, not the full
      // session history. The saved messages and the loop's working
      // list are untouched — only what is sent is budgeted.
      //
      // Memory (original logic): ALL facts go into the system prompt
      // here too, exactly as the agent loop does — no ranking, no
      // selection. The loop injects for itself and never reads this
      // packet's system prompt, so nothing is injected twice. No-op
      // when memory is off or empty.
      var chatSystemPrompt = effectiveSystemPrompt;
      var chatSummary = '';
      if (Get.isRegistered<AgentMemoryService>()) {
        final memory = Get.find<AgentMemoryService>();
        // Phase 4 slice 3 — same memory policy as the agent loop:
        // Private reads no facts and no session summary. Slice 6: with
        // spaces off the policy is null, i.e. the old full-memory path.
        final spacePolicy = policySpace;
        chatSystemPrompt = AgentService.withMemory(
          chatSystemPrompt,
          memory,
          space: spacePolicy,
          bot: policyBot,
        );
        if (memory.enabled.value &&
            (spacePolicy?.memory.longTerm ?? true) &&
            currentSessionId.value.isNotEmpty) {
          chatSummary = memory.summaryTextFor(currentSessionId.value);
        }
      }
      final packet = ContextBuilder.build(
        systemPrompt: chatSystemPrompt,
        history: history,
        sessionSummary: chatSummary,
      );
      final budgetedHistory = packet.turns;

      // Phone tools: when enabled, and there is no image/audio attachment
      // and no local image generation, let the chat model drive the phone
      // (accessibility + wireless debugging) for up to 20 rounds. Each
      // tool use is saved as a visible 'used tool …' message.
      final toolsAvailable = Get.isRegistered<AgentService>() &&
          Get.find<AgentService>().toolsEnabled.value &&
          imagePath == null &&
          fileType != 'audio' &&
          !(inferenceMode == 'local' &&
              Get.isRegistered<LocalImageService>() &&
              Get.find<LocalImageService>().isModelLoaded.value);
      // Bots slice 3 — the Chat Bot never runs the tool loop: it has
      // no tools, so it answers directly in one turn. No plan probe,
      // no tool calls, and the "Plan reply did not parse" failure
      // class cannot occur — the fast path is genuinely faster.
      if (toolsAvailable && !policyBot.isChatBot) {
        final loop = await Get.find<AgentService>().runToolLoop(
          history: budgetedHistory,
          lastUserText: effectiveText,
          systemPrompt: effectiveSystemPrompt,
          // Phase 2/3: the session id lets the loop keep the live
          // session summary and track task runs for this chat.
          sessionId: currentSessionId.value.isEmpty
              ? null
              : currentSessionId.value,
          // Phase 4 slice 3 — the space filters the tools and the
          // memory of this run and, for Private, locks out the cloud.
          // Slice 6: null while spaces are off (the old behaviour).
          // Bots: the bot filters the same way, always — the bot's
          // allow-list intersects the space's, so a bot can never
          // widen what its space forbids.
          space: policySpace,
          bot: policyBot,
          onToolUse: (line) {
            if (generationId != _generationSerial) return;
            _saveAssistantMessage(content: line);
            _scrollToBottom();
          },
          shouldStop: () => generationId != _generationSerial,
        );
        rawResponse = loop.finalText ??
            (loop.stopped
                ? 'Stopped.'
                : 'The model stopped without a final answer.');
        final agent = Get.find<AgentService>();
        sourceKind = agent.lastBrainKind;
        sourceProvider = agent.lastBrainProvider == null
            ? null
            : cloudProviderLabel(agent.lastBrainProvider!);
        sourceModel = agent.lastBrainModel;
      } else if (inferenceMode == 'local') {
        final localImage = Get.find<LocalImageService>();

        if (localImage.isModelLoaded.value) {
          sourceKind = 'local';
          sourceModel = localImage.loadedModelName.value;
          // Local image generation
          final imageNotifications =
              Get.find<ImageGenerationNotificationService>();
          final generation = localImage.effectiveGenerationSettings();
          final steps = generation.steps;
          final sizeLabel = generation.sizeLabel;
          final backendLabel = localImage.currentBackend.value == Backend.cpu
              ? 'CPU'
              : localImage.currentBackend.value.displayName
                  .split(' ')
                  .first
                  .toUpperCase();
          imageGenStep.value = 0;
          imageGenTotal.value = steps;
          imageGenEstimatedSecs.value = 0;
          imageGenStartTime.value = DateTime.now();
          imageGenDecoding.value = false;
          await imageNotifications.start(
            modelName: localImage.loadedModelName.value,
            backend: backendLabel,
            steps: steps,
            sizeLabel: sizeLabel,
          );
          print('[ChatController] Starting image generation for: $text');
          final pngBytes = await localImage.generateImage(
            prompt: text,
            onProgress: (step, total) {
              if (generationId != _generationSerial) return;
              print(
                  '[ChatController] Progress callback: step=$step, total=$total');
              imageGenStep.value = step;
              imageGenTotal.value = total;
              if (step >= total && total > 0) {
                imageGenDecoding.value = true;
                print(
                    '[ChatController] Sampling complete, VAE decode in progress');
                imageNotifications.decoding();
              }
              if (step > 0 && total > 0 && step < total) {
                final start = imageGenStartTime.value;
                if (start != null) {
                  final elapsed =
                      DateTime.now().difference(start).inMilliseconds;
                  final avgMsPerStep = elapsed / step;
                  final remainingSteps = total - step;
                  imageGenEstimatedSecs.value =
                      (avgMsPerStep * remainingSteps / 1000).ceil();
                }
              }
              imageNotifications.update(
                step: step,
                total: total,
                etaSeconds: imageGenEstimatedSecs.value,
                elapsedSeconds: imageGenStartTime.value == null
                    ? 0
                    : DateTime.now()
                        .difference(imageGenStartTime.value!)
                        .inSeconds,
              );
              _scrollToBottom();
            },
            onBaseImage: (basePngBytes) async {
              if (generationId != _generationSerial) return;
              final baseMsg = ChatMessage(
                id: _uuid.v4(),
                chatId: currentSessionId.value,
                role: 'assistant',
                content: 'Here is your generated image:',
                imageBase64: await compute(base64Encode, basePngBytes),
                sourceKind: 'local',
                sourceModel: localImage.loadedModelName.value,
              );
              baseImageMessageId = baseMsg.id;
              messages.add(baseMsg);
              _hive.saveMessage(baseMsg.id, baseMsg.toMap());
              final session = sessions.firstWhereOrNull(
                  (s) => s.id == currentSessionId.value);
              if (session != null) {
                final updated =
                    session.copyWith(lastMessage: baseMsg.content);
                _hive.saveSession(updated.id, updated.toMap());
                final idx =
                    sessions.indexWhere((s) => s.id == updated.id);
                if (idx >= 0) sessions[idx] = updated;
              }
              print('[ChatController] Base image saved to chat '
                  'before face refinement');
              _scrollToBottom();
            },
          );
          // Calculate total generation time
          final genDurationMs = imageGenStartTime.value != null
              ? DateTime.now()
                  .difference(imageGenStartTime.value!)
                  .inMilliseconds
              : null;
          print(
              '[ChatController] generateImage returned, bytes=${pngBytes?.length}, duration=${genDurationMs}ms');

          // A stopped job must not post a completed/failed notification.
          if (generationId != _generationSerial) return;
          if (pngBytes != null) {
            await imageNotifications.complete(durationMs: genDurationMs ?? 0);
            if (baseImageMessageId != null) {
              // Update the already-saved base message with the
              // refined result; never add a duplicate.
              final idx =
                  messages.indexWhere((m) => m.id == baseImageMessageId);
              if (idx >= 0) {
                final updated = messages[idx].copyWith(
                  imageBase64: await compute(base64Encode, pngBytes),
                  imageGenDurationMs: genDurationMs,
                );
                messages[idx] = updated;
                _hive.saveMessage(updated.id, updated.toMap());
              }
              imageMessageAlreadySaved = true;
              rawResponse = 'Here is your generated image:';
            } else {
              rawResponse =
                  '[IMAGE_BASE64]${await compute(base64Encode, pngBytes)}';
            }
          } else if (baseImageMessageId != null) {
            // Refine/final step failed after the base image was
            // saved: the base image stays, no failure message.
            await imageNotifications.complete(durationMs: genDurationMs ?? 0);
            imageMessageAlreadySaved = true;
            rawResponse = 'Here is your generated image:';
          } else {
            await imageNotifications.failed();
            final reason = localImage.lastFailureReason;
            rawResponse = reason != null
                ? '⏳ $reason'
                : '❌ Local image generation failed.';
          }
        } else {
          final inference = Get.find<InferenceService>();
          sourceKind = 'local';
          sourceModel = inference.loadedModelName.value;

          // LiteRT models can consume image/audio attachments. GGUF currently
          // returns a clear unsupported message from the inference layer.

          rawResponse = await inference.generate(
            prompt: effectiveText,
            systemPrompt: packet.systemPrompt,
            conversationHistory: budgetedHistory,
            source: 'chat',
            imagePath: imagePath,
            audioPath: fileType == 'audio' ? filePath : null,
            stopSequences:
                Get.find<SettingsController>().stopSequences.toList(),
            onToken: (token) {
              // Ignore tokens from a generation the user already stopped.
              if (generationId != _generationSerial) return;
              streamingResponse.value += token;
              trackThoughtTiming();
              _scrollToBottom();
            },
          );
        }
      } else {
        final cloud = Get.find<CloudService>();
        final apiMessages = packet.messages;
        rawResponse = await cloud.sendMessage(
          messages: apiMessages,
          imageBase64: imgBase64, // already encoded before clearImage()
          onToken: (token) {
            if (generationId != _generationSerial) return;
            streamingResponse.value += token;
            trackThoughtTiming();
            _scrollToBottom();
          },
        );
      }

      if (inferenceMode != 'local' && sourceKind == null) {
        final cloud = Get.find<CloudService>();
        if (cloud.lastAnsweredProvider.value.isNotEmpty &&
            !rawResponse.startsWith('ERROR')) {
          sourceKind = 'cloud';
          sourceProvider =
              cloudProviderLabel(cloud.lastAnsweredProvider.value);
          sourceModel = cloud.lastAnsweredModel.value;
        }
      }

      // A JSON plan must never reach the user as raw text: in the
      // plain-chat path the model was never asked for a plan, so a
      // reply that parses as one is rendered readably instead. Tools
      // are NOT executed here — the plain path runs exactly when the
      // user turned tools off (or attached a file), and executing
      // tools would bypass that choice. The agent loop already
      // intercepts JSON plans itself; this is the plain-path net.
      final leakedPlan = AgentPlan.tryParseJson(rawResponse);
      if (leakedPlan != null) rawResponse = leakedPlan.planLine();

      if (thoughtStartedAt != null && thoughtDurationSeconds == null) {
        thoughtDurationSeconds =
            DateTime.now().difference(thoughtStartedAt!).inSeconds;
      }

      if (generationId != _generationSerial) return;

      // Stop streaming UI
      final tps = inferenceMode == 'local'
          ? Get.find<InferenceService>().tokensPerSecond.value
          : null;
      isStreaming.value = false;
      streamingAttachmentType.value = null;
      streamingResponse.value = '';
      imageGenStep.value = 0;
      imageGenTotal.value = 0;
      imageGenDecoding.value = false;

      String? outImageBase64;
      if (rawResponse.startsWith('[IMAGE_BASE64]')) {
        outImageBase64 = rawResponse.substring('[IMAGE_BASE64]'.length);
        rawResponse = 'Here is your generated image:';
      }

      // Calculate total generation time for image gen
      final genDurationMs = imageGenStartTime.value != null
          ? DateTime.now().difference(imageGenStartTime.value!).inMilliseconds
          : null;

      // Display response directly (no command processing), unless
      // the base image message was already saved before refinement.
      if (imageMessageAlreadySaved) {
        imageGenStartTime.value = null;
      } else {
      final aiMsg = ChatMessage(
        id: _uuid.v4(),
        chatId: currentSessionId.value,
        role: 'assistant',
        content: rawResponse,
        imageBase64: outImageBase64,
        tokensPerSec: tps,
        thoughtDurationSeconds: thoughtDurationSeconds,
        imageGenDurationMs: genDurationMs,
        sourceKind: sourceKind,
        sourceProvider: sourceProvider,
        sourceModel: sourceModel,
      );
      messages.add(aiMsg);
      _hive.saveMessage(aiMsg.id, aiMsg.toMap());
      imageGenStartTime.value = null;

      // Update session
      final session =
          sessions.firstWhereOrNull((s) => s.id == currentSessionId.value);
      if (session != null) {
        final updated = session.copyWith(lastMessage: aiMsg.content);
        _hive.saveSession(updated.id, updated.toMap());
        final idx = sessions.indexWhere((s) => s.id == updated.id);
        if (idx >= 0) sessions[idx] = updated;
      }
      }
    } catch (e) {
      if (generationId != _generationSerial) return;
      isStreaming.value = false;
      streamingAttachmentType.value = null;
      streamingResponse.value = '';
      imageGenStep.value = 0;
      imageGenTotal.value = 0;
      imageGenDecoding.value = false;
      if (imageGenStartTime.value != null) {
        await Get.find<ImageGenerationNotificationService>().failed();
      }
      imageGenStartTime.value = null;
      Get.find<AppLogService>().error('Chat response failed', details: e);
      final errorMsg = ChatMessage(
        id: _uuid.v4(),
        chatId: currentSessionId.value,
        role: 'assistant',
        content: '❌ Error: $e',
      );
      messages.add(errorMsg);
      _hive.saveMessage(errorMsg.id, errorMsg.toMap());
    }

    if (generationId == _generationSerial) {
      _sendStopGuard.generationEnded();
      isLoading.value = false;
      _scrollToBottom();
    }
  }

  /// One direct-opencode turn. Busy was already marked by
  /// sendMessage's guard; stopGenerating bumps the serial, and a
  /// reply that lands after a stop is discarded, never saved.
  Future<void> _sendOpencodeDirect({
    required String task,
    required bool hasImage,
  }) async {
    final generationId = ++_generationSerial;
    isStreaming.value = true;
    streamingResponse.value = '';
    _followStreaming = true;
    _scrollToBottom(force: true);
    try {
      if (hasImage) {
        _saveAssistantMessage(
          content: 'وضع opencode المباشر ما بيقدر يشوف الصور. '
              'ابعت طلبك كنص أو ملف كود.\n'
              'Direct opencode cannot view images — send text or '
              'a code file instead.',
        );
        return;
      }
      if (!Get.isRegistered<AgentService>()) {
        _saveAssistantMessage(
          content: 'opencode غير متاح هلق. افتح تبويب Terminal '
              'للتأكد إن بيئة اللينكس شغالة.\n'
              'opencode is not available right now — open the '
              'Terminal tab to check the Linux guest.',
        );
        return;
      }
      final session = _currentSession;
      final result = await Get.find<AgentService>().runOpencodeDirect(
        task: task,
        sessionId: session?.opencodeSessionId,
      );
      if (generationId != _generationSerial) return;
      if (session != null &&
          result.sessionId != null &&
          result.sessionId != session.opencodeSessionId) {
        final updated =
            session.copyWith(opencodeSessionId: result.sessionId);
        await _hive.saveSession(updated.id, updated.toMap());
        _replaceSession(updated);
      }
      _saveAssistantMessage(content: result.text, sourceKind: 'opencode');
    } catch (e) {
      if (generationId != _generationSerial) return;
      Get.find<AppLogService>()
          .error('Direct opencode failed', details: e);
      _saveAssistantMessage(
        content: 'فشل opencode: $e\nopencode failed: $e',
      );
    } finally {
      if (generationId == _generationSerial) {
        _sendStopGuard.generationEnded();
        isLoading.value = false;
        isStreaming.value = false;
        streamingResponse.value = '';
        _scrollToBottom();
      }
    }
  }

  void stopGenerating({bool force = false}) {
    if (Get.isRegistered<AppLogService>()) {
      Get.find<AppLogService>().info(
        'Stop tapped: isLoading=${isLoading.value} '
        'isStreaming=${isStreaming.value} '
        'imageStep=${imageGenStep.value}/${imageGenTotal.value}',
      );
    }
    if (!_sendStopGuard.tryStop(DateTime.now(),
        busy: isLoading.value || isStreaming.value, force: force)) {
      return;
    }
    _sendStopGuard.generationEnded();
    final partialResponse = streamingResponse.value.trim();
    if (partialResponse.isNotEmpty) {
      final tps = Get.find<InferenceService>().tokensPerSecond.value;
      _saveAssistantMessage(
        content: partialResponse,
        tokensPerSec: tps > 0 ? tps : null,
      );
    }
    _generationSerial++;
    isLoading.value = false;
    isStreaming.value = false;
    streamingAttachmentType.value = null;
    streamingResponse.value = '';
    Get.find<ImageGenerationNotificationService>().cancel();
    imageGenStep.value = 0;
    imageGenTotal.value = 0;
    imageGenEstimatedSecs.value = 0;
    imageGenStartTime.value = null;
    imageGenDecoding.value = false;
    _batchCancelled = true;
    unawaited(_voice.stop());
    unawaited(Get.find<InferenceService>().stopGeneration());
    Get.find<LocalImageService>().cancelGeneration();
    Get.find<CloudService>().cancel();
  }

  void _saveAssistantMessage({
    required String content,
    String? imageBase64,
    double? tokensPerSec,
    int? thoughtDurationSeconds,
    String? sourceKind,
    String? sourceProvider,
    String? sourceModel,
  }) {
    final aiMsg = ChatMessage(
      id: _uuid.v4(),
      chatId: currentSessionId.value,
      role: 'assistant',
      content: content,
      imageBase64: imageBase64,
      tokensPerSec: tokensPerSec,
      thoughtDurationSeconds: thoughtDurationSeconds,
      sourceKind: sourceKind,
      sourceProvider: sourceProvider,
      sourceModel: sourceModel,
    );
    messages.add(aiMsg);
    _hive.saveMessage(aiMsg.id, aiMsg.toMap());

    final session =
        sessions.firstWhereOrNull((s) => s.id == currentSessionId.value);
    if (session != null) {
      final updated = session.copyWith(lastMessage: aiMsg.content);
      _hive.saveSession(updated.id, updated.toMap());
      final idx = sessions.indexWhere((s) => s.id == updated.id);
      if (idx >= 0) sessions[idx] = updated;
    }
  }

  void _handleUserScroll() {
    if (!scrollController.hasClients) return;
    final position = scrollController.position;
    final distanceFromBottom = position.maxScrollExtent - position.pixels;
    if (!isStreaming.value) {
      _followStreaming = distanceFromBottom <= 180;
    } else if (distanceFromBottom <= 48) {
      _followStreaming = true;
    }
  }

  void pauseStreamingFollow() {
    if (isStreaming.value) {
      _followStreaming = false;
    }
  }

  void resumeStreamingFollowIfNearBottom() {
    if (!scrollController.hasClients) return;
    final position = scrollController.position;
    final distanceFromBottom = position.maxScrollExtent - position.pixels;
    if (distanceFromBottom <= 48) {
      _followStreaming = true;
    }
  }

  void _scrollToBottom({bool force = false}) {
    if (!force && isStreaming.value && !_followStreaming) return;
    if (_scrollTimer?.isActive == true) return;

    _scrollTimer = Timer(const Duration(milliseconds: 80), () {
      if (!scrollController.hasClients) return;
      if (!force && isStreaming.value && !_followStreaming) return;
      final target = scrollController.position.maxScrollExtent;
      if ((target - scrollController.position.pixels).abs() < 8) return;
      scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOutCubic,
      );
    });
  }

  /// The system prompt for the next reply: the active bot's short
  /// card first, then the active space's card, then the user's own
  /// prompt (global or per-model). Used by both the plain-chat path
  /// and the agent loop, so a bot applies to both. The bot card is
  /// always injected — bots are on by default. While spaces are off
  /// no space card is injected — the prompt is the user's own,
  /// exactly as before spaces existed.
  String get effectiveSystemPrompt {
    final settings = Get.find<SettingsController>();
    final inference = Get.find<InferenceService>();
    final modelName = settings.inferenceMode.value == 'local'
        ? inference.loadedModelName.value
        : settings.selectedCloudModelName;
    final base = settings.effectiveSystemPromptForModel(modelName);
    final spaceCard = policySpace?.promptCard;
    final cards = spaceCard == null
        ? policyBot.promptCard
        : '${policyBot.promptCard}\n\n$spaceCard';
    return base.trim().isEmpty ? cards : '$cards\n\n$base';
  }

  String _attachmentTypeForExtension(String extension) {
    const imageExtensions = {'png', 'jpg', 'jpeg', 'webp', 'gif', 'heic'};
    const audioExtensions = {'mp3', 'm4a', 'wav', 'aac', 'ogg', 'flac'};
    const textExtensions = {
      'txt',
      'md',
      'json',
      'csv',
      'log',
      'yaml',
      'yml',
      'xml',
      'dart',
      'kt',
      'java',
      'js',
      'ts',
      'py',
    };
    if (imageExtensions.contains(extension)) return 'image';
    if (audioExtensions.contains(extension)) return 'audio';
    if (extension == 'pdf') return 'pdf';
    if (extension == 'docx') return 'docx';
    if (textExtensions.contains(extension)) return 'text';
    return 'file';
  }

  String _defaultAttachmentPrompt(String? fileType) {
    switch (fileType) {
      case 'image':
        return 'Describe this image.';
      case 'pdf':
        return 'Summarize this PDF.';
      case 'docx':
        return 'Summarize this document.';
      case 'audio':
        return 'Transcribe or analyze this audio.';
      case 'text':
        return 'Review this file.';
      default:
        return 'Review this attachment.';
    }
  }
}
