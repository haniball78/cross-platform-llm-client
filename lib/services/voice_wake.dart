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
      return rest.isEmpty ? null : normalizeDialectCommand(rest);
    }
    // Active window: direct command, wake phrase optional.
    _activeUntil = now.add(activeWindow); // activity extends window
    final command = normalizeDialectCommand((rest ?? cleaned).trim());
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

/// Levantine-dialect tolerance: map common spoken command forms
/// to the standard verbs the agent/skill triggers understand, so
/// «افتحلي الواتساب» and «سكّر هاد» work like «افتح»/«أغلق».
/// Only the leading verb phrase is rewritten; the rest of the
/// command (names, message text) is never touched.
String normalizeDialectCommand(String command) {
  var c = command.trim();
  const leading = <String, String>{
    'افتحلي': 'افتح',
    'افتح لي': 'افتح',
    'شغلي': 'شغل',
    'شغّللي': 'شغل',
    'سكر': 'أغلق',
    'سكّر': 'أغلق',
    'وديني على': 'افتح',
    'ودّيني على': 'افتح',
    'خدني على': 'افتح',
    'روح على': 'افتح',
    'ابعتلي': 'أرسل',
    'ابعثلي': 'أرسل',
    'دورلي على': 'ابحث في',
    'دوّرلي على': 'ابحث في',
  };
  for (final e in leading.entries) {
    if (c == e.key) return e.value;
    if (c.startsWith('${e.key} ')) {
      return '${e.value} ${c.substring(e.key.length + 1)}';
    }
  }
  return c;
}

/// Voice-activity gate: light sounds must NEVER count as speech
/// (user 2026-12-19 twice: every light sound triggered it).
/// Android RMS runs roughly -2..10. Clear speech near the phone
/// is loud AND sustained; handling noise, taps, distant sounds
/// are brief or quiet. Require all three: high peak, many loud
/// samples, and a long unbroken loud run — a transient blip or
/// scattered light sounds can never pass, and nothing visible
/// happens until this gate passes.
class VadGate {
  static const peakThreshold = 3.0;
  static const sustainThreshold = 1.8;
  static const sustainSamples = 10;
  static const runSamples = 5;

  double peak = -10;
  int _sustained = 0;
  int _run = 0;
  int _bestRun = 0;

  void addLevel(double level) {
    if (level > peak) peak = level;
    if (level >= sustainThreshold) {
      _sustained++;
      _run++;
      if (_run > _bestRun) _bestRun = _run;
    } else {
      _run = 0;
    }
  }

  bool get clearSpeech =>
      peak >= peakThreshold &&
      _sustained >= sustainSamples &&
      _bestRun >= runSamples;

  void reset() {
    peak = -10;
    _sustained = 0;
    _run = 0;
    _bestRun = 0;
  }
}

/// Arabic letter folding for matching only (never shown):
/// hamza/taa-marbuta/alef-maqsura variants and diacritics fold
/// so recogniser spelling variants still match known words.
String foldArabic(String s) => s
    .replaceAll(RegExp(r'[ً-ٰٟ]'), '')
    .replaceAll(RegExp(r'[إأآا]'), 'ا')
    .replaceAll('ة', 'ه')
    .replaceAll('ى', 'ي')
    .replaceAll('ؤ', 'و')
    .replaceAll('ئ', 'ي')
    .trim();

/// Known command verbs and their common recogniser mishearings
/// (folded forms) -> canonical verb the agent understands.
const _verbFixes = <String, String>{
  'افتح': 'افتح', 'افتحي': 'افتح', 'افتحلي': 'افتح', 'فتح': 'افتح',
  'شغل': 'شغل', 'شغلي': 'شغل', 'شغللي': 'شغل',
  'سكر': 'أغلق', 'اغلق': 'أغلق', 'اقفل': 'أغلق', 'طفي': 'أغلق',
  'ابحث': 'ابحث', 'دور': 'ابحث', 'دورلي': 'ابحث', 'ابحثلي': 'ابحث',
  'ارسل': 'أرسل', 'ابعت': 'أرسل', 'ابعتلي': 'أرسل', 'ابعث': 'أرسل',
  'اكتب': 'اكتب', 'اتصل': 'اتصل', 'كلم': 'اتصل', 'صور': 'صور',
  'شوف': 'ابحث', 'جيب': 'افتح', 'وديني': 'افتح', 'خدني': 'افتح',
  'روح': 'افتح', 'انزل': 'انزل', 'اطلع': 'اطلع', 'ارجع': 'ارجع',
  'وقف': 'أوقف', 'اوقف': 'أوقف', 'استنى': 'أوقف',
  'open': 'افتح', 'close': 'أغلق', 'search': 'ابحث', 'send': 'أرسل',
};

/// Known app names and recogniser variants (folded) -> canonical.
const _appFixes = <String, String>{
  'واتساب': 'واتساب', 'واتس اب': 'واتساب', 'الواتس اب': 'واتساب', 'وتساب': 'واتساب',
  'الواتساب': 'واتساب', 'whatsapp': 'واتساب',
  'يوتيوب': 'يوتيوب', 'يوتوب': 'يوتيوب', 'youtube': 'يوتيوب',
  'انستغرام': 'انستغرام', 'انستجرام': 'انستغرام', 'انستا': 'انستغرام',
  'فيسبوك': 'فيسبوك', 'فيس بوك': 'فيسبوك',
  'تيليغرام': 'تيليغرام', 'تليغرام': 'تيليغرام', 'تلغرام': 'تيليغرام',
  'الاعدادات': 'الإعدادات', 'اعدادات': 'الإعدادات',
  'الساعه': 'الساعة', 'المنبه': 'المنبه', 'منبه': 'المنبه',
  'الكاميرا': 'الكاميرا', 'كاميرا': 'الكاميرا',
  'الصور': 'الصور', 'المعرض': 'المعرض',
  'المتصفح': 'المتصفح', 'كروم': 'كروم', 'chrome': 'كروم',
  'الخرائط': 'الخرائط', 'خرائط': 'الخرائط',
  'الهاتف': 'الهاتف', 'الاتصال': 'الهاتف', 'المكالمات': 'الهاتف',
  'الرسائل': 'الرسائل', 'رسائل': 'الرسائل',
  'تيك توك': 'تيك توك', 'تيكتوك': 'تيك توك',
  'سناب شات': 'سناب شات', 'سناب': 'سناب شات',
  'تويتر': 'تويتر', 'اكس': 'تويتر',
  'جيميل': 'جيميل', 'البريد': 'البريد', 'الايميل': 'البريد',
  'الملفات': 'الملفات', 'ملفات': 'الملفات',
  'الحاسبه': 'الحاسبة', 'حاسبه': 'الحاسبة',
  'الطقس': 'الطقس', 'التقويم': 'التقويم',
  'سبوتيفاي': 'سبوتيفاي', 'نتفليكس': 'نتفليكس',
  'مايند لوكا': 'MindLoca', 'ميندلوكا': 'MindLoca',
};

/// Corrects one transcript: canonical leading verb + canonical
/// app name anywhere, other words untouched. Returns the fixed
/// text and a grammar score (verb found +2, app found +2) used
/// to choose among recogniser alternates.
({String text, int score}) correctVoiceTranscript(String raw) {
  var words = raw.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return (text: '', score: 0);
  var score = 0;
  // Two-word app names first (واتس اب / تيك توك / فيس بوك).
  for (var i = 0; i + 1 < words.length; i++) {
    final pair = '${foldArabic(words[i])} ${foldArabic(words[i + 1])}';
    final fix = _appFixes[pair];
    if (fix != null) {
      words = [...words.sublist(0, i), fix, ...words.sublist(i + 2)];
      score += 2;
      break;
    }
  }
  final first = _verbFixes[foldArabic(words.first).toLowerCase()];
  if (first != null) {
    words[0] = first;
    score += 2;
  }
  for (var i = 0; i < words.length; i++) {
    var folded = foldArabic(words[i]).toLowerCase();
    var fix = _appFixes[folded];
    if (fix == null && folded.startsWith('ال')) {
      fix = _appFixes[folded.substring(2)];
    }
    if (fix != null && words[i] != fix) {
      words[i] = fix;
      score += 2;
    } else if (fix != null) {
      score += 2;
    }
  }
  return (text: words.join(' '), score: score);
}

/// Picks the best transcript among recogniser alternates (the
/// plugin returns up to 10): grammar score first, then
/// confidence. A lower-ranked alternate that reads as a real
/// command («افتح واتساب») beats a confident mishearing.
/// Returns null when nothing looks like a command AND the best
/// confidence is known-low — caller asks to repeat instead of
/// executing a guess. Unknown confidence (-1) never blocks.
String? pickBestTranscript(
    List<({String words, double confidence})> alternates) {
  if (alternates.isEmpty) return null;
  ({String text, int score, double confidence})? best;
  for (final a in alternates) {
    if (a.words.trim().isEmpty) continue;
    final c = correctVoiceTranscript(a.words);
    final cand = (text: c.text, score: c.score, confidence: a.confidence);
    if (best == null ||
        cand.score > best.score ||
        (cand.score == best.score && cand.confidence > best.confidence)) {
      best = cand;
    }
  }
  if (best == null) return null;
  if (best.score == 0 &&
      best.confidence >= 0 &&
      best.confidence < 0.35) {
    return null;
  }
  return best.text;
}
