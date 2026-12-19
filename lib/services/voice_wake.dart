/// Voice wake mode state machine for the floating bubble.
///
/// When the bubble is enabled (and this mode is toggled on), the
/// first [activeWindow] (160 s) listens directly for voice commands,
/// Skydive-style. After that idle window it drops to low-power
/// wake-only listening: nothing is treated as a command until the
/// wake phrase «hey loca» (or هي لوكا variants) is heard, which
/// opens a fresh active window. Audio is never recorded or
/// uploaded — recognition runs on-device only, and the gem shows a
/// visible listening state the whole time.
enum VoiceWakePhase { off, active, wakeOnly }

class VoiceWakeMachine {
  static const activeWindow = Duration(seconds: 160);

  VoiceWakePhase phase = VoiceWakePhase.off;
  DateTime? _activeUntil;

  bool get listening => phase != VoiceWakePhase.off;

  /// Bubble turned on: open the direct-command window.
  void start(DateTime now) {
    phase = VoiceWakePhase.active;
    _activeUntil = now.add(activeWindow);
  }

  void stop() {
    phase = VoiceWakePhase.off;
    _activeUntil = null;
  }

  /// Time check; returns true when the phase changed.
  bool tick(DateTime now) {
    if (phase == VoiceWakePhase.active &&
        _activeUntil != null &&
        !now.isBefore(_activeUntil!)) {
      phase = VoiceWakePhase.wakeOnly;
      _activeUntil = null;
      return true;
    }
    return false;
  }

  /// Feed one final recognised utterance. Returns the command to run
  /// (wake phrase stripped), or null when it must be ignored.
  /// In wake-only phase only a wake phrase counts, and hearing it
  /// reopens the active window even with no command after it.
  String? onUtterance(String words, DateTime now) {
    tick(now);
    final cleaned = words.trim();
    if (cleaned.isEmpty || phase == VoiceWakePhase.off) return null;
    final rest = stripWakePhrase(cleaned);
    if (phase == VoiceWakePhase.wakeOnly) {
      if (rest == null) return null; // no wake phrase: ignore
      start(now); // fresh 160 s window
      return rest.isEmpty ? null : rest;
    }
    // Active window: direct command, wake phrase optional.
    _activeUntil = now.add(activeWindow); // activity extends window
    final command = (rest ?? cleaned).trim();
    return command.isEmpty ? null : command;
  }

  static final _wakePattern = RegExp(
    r'^((hey|hi|hay)\s+(loca|loka|local)|(هي|هاي|يا)\s*(لوكا|لوكة)|(loca|لوكا))(?=[\s,،.!؟?]|$)[\s,،.!؟?]*',
    caseSensitive: false,
  );

  /// Returns the text after the wake phrase, '' when only the wake
  /// phrase was said, or null when there is no wake phrase.
  static String? stripWakePhrase(String words) {
    final match = _wakePattern.firstMatch(words.trim());
    if (match == null) return null;
    // A bare "local"/"لوكا" with no hey/هي still counts: the word
    // itself is the distinctive part.
    return words.trim().substring(match.end).trim();
  }
}

/// True when an STT error means the on-device language pack for
/// the requested locale is missing/unsupported (Android
/// ERROR_LANGUAGE_UNAVAILABLE=12 / NOT_SUPPORTED=13, surfaced by
/// speech_to_text as error_language_unavailable /
/// error_language_not_supported), or the listen session died with
/// no callback at all ('dead_session', our watchdog). In both
/// cases the wake loop must fall back to the system recogniser
/// announced, never retry the same deaf on-device session
/// (2026-12-19: ar-AE pack missing, every listen died instantly,
/// error swallowed, 60 s silent retry while showing «عم اسمعك»).
bool sttNeedsSystemFallback(String error) {
  final e = error.toLowerCase();
  return e == 'dead_session' ||
      e.contains('language') ||
      e.contains('not_available') ||
      e.contains('unavailable');
}
