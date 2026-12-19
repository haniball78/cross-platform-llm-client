/// Arabic voice loop helpers + the native TextToSpeech wrapper.
///
/// Pure helpers (locale pick, spoken summary, approval question) are
/// static and unit-testable; [VoiceService] itself is a thin method
/// channel to Android's TextToSpeech (no new pub dependency). The
/// native side lazy-inits the engine, prefers an Arabic voice and
/// falls back to the device default when Arabic is unavailable.
library;

import 'package:flutter/services.dart';

import 'phone_bot_safety.dart';

/// Testable text rules for the voice loop.
class VoiceHelpers {
  /// Picks the speech-recognition locale: Arabic first (any `ar_*` /
  /// `ar-*` the device offers, preferring a regional variant over a
  /// bare `ar`), then `en_US`, then the first offered locale, and
  /// `en_US` when the device offers nothing.
  static String pickSttLocale(List<String> available) {
    final locales =
        available.map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    // Levantine variants first (user dialect), then any Arabic.
    for (final want in ['ar_lb', 'ar_jo', 'ar_sy', 'ar_ps', 'ar_eg', 'ar_sa']) {
      for (final locale in locales) {
        if (locale.toLowerCase().replaceAll('-', '_') == want) {
          return locale;
        }
      }
    }
    for (final locale in locales) {
      final lower = locale.toLowerCase().replaceAll('-', '_');
      if (lower.startsWith('ar_')) return locale;
    }
    for (final locale in locales) {
      if (locale.toLowerCase() == 'ar') return locale;
    }
    for (final locale in locales) {
      if (locale.toLowerCase().replaceAll('-', '_') == 'en_us') {
        return locale;
      }
    }
    return locales.isEmpty ? 'en_US' : locales.first;
  }

  /// A short spoken form of a chat reply: markdown/tool noise
  /// stripped, whitespace collapsed, capped at [maxChars] on a word
  /// boundary with an ellipsis. Empty in, empty out — the caller
  /// must not speak silence.
  static String spokenSummary(String text, {int maxChars = 280}) {
    var clean = text
        .replaceAll(RegExp(r'```[\s\S]*?```'), ' ')
        .replaceAll(RegExp(r'`([^`]*)`'), r'$1')
        .replaceAll(RegExp(r'[*_#>]'), '')
        .replaceAll(RegExp(r'\[FILE[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (clean.length <= maxChars) return clean;
    clean = clean.substring(0, maxChars);
    final lastSpace = clean.lastIndexOf(' ');
    if (lastSpace > maxChars ~/ 2) clean = clean.substring(0, lastSpace);
    return '${clean.trim()}…';
  }

  /// The exact Arabic confirmation question for a prepared message:
  /// app, recipient and the full text, then how to answer. The
  /// recipient and text are never truncated — approval must name
  /// exactly what will be sent, to whom.
  static String approvalQuestion({
    required String app,
    required String recipient,
    required String text,
  }) {
    final appName = app.trim().toLowerCase() == 'sms' ? 'رسالة نصية' : 'واتساب';
    return 'جهزت رسالة $appName إلى $recipient: «$text». '
        'أرسلها؟ قل نعم أو موافق للإرسال، أو اضغط إلغاء.';
  }

  /// The Arabic confirmation question for any pending destructive
  /// call, with its context when available: a prepared message
  /// names app/recipient/text exactly; a dangerous click (send /
  /// pay / buy / delete) names the label and the app it lives in;
  /// a raw tap names the dangerous label under the coordinates; a
  /// shell command is read as-is.
  static String approvalQuestionForPending(Map<String, dynamic> call) {
    final preparedApp = '${call['_preparedApp'] ?? ''}'.trim();
    if (preparedApp.isNotEmpty) {
      return approvalQuestion(
        app: preparedApp,
        recipient: '${call['_preparedRecipient'] ?? ''}',
        text: '${call['_preparedText'] ?? ''}',
      );
    }
    final tool = '${call['tool'] ?? ''}';
    final where = '${call['_foregroundPackage'] ?? ''}'.trim();
    final inApp = where.isEmpty ? '' : ' في تطبيق $where';
    if (tool == 'clickText' || tool == 'findAndTap') {
      return 'جهزت الضغط على «${call['text'] ?? ''}»$inApp. '
          'أنفذ؟ قل نعم أو موافق، أو اضغط إلغاء.';
    }
    if (tool == 'tap') {
      final label = '${call['_dangerousLabel'] ?? ''}'.trim();
      return 'جهزت الضغط على «$label»$inApp. '
          'أنفذ؟ قل نعم أو موافق، أو اضغط إلغاء.';
    }
    if (tool == 'wirelessShell') {
      return 'جهزت تنفيذ الأمر: ${call['command'] ?? ''}. '
          'أنفذ؟ قل نعم أو موافق، أو اضغط إلغاء.';
    }
    return 'في إجراء بانتظار موافقتك. قل نعم أو موافق للتنفيذ، '
        'أو اضغط إلغاء.';
  }

  /// True when [text] approves a pending action by voice — the same
  /// exact-word gate as typed approval, never a looser voice rule.
  static bool isVoiceApproval(String text) => PhoneBotSafety.isApproval(text);
}

/// Thin wrapper over the native Android TextToSpeech channel.
/// Every call is best-effort: a missing engine or channel error is
/// a silent no-op, never a chat failure.
class VoiceService {
  static const _channel = MethodChannel('com.orailnoor.privatelm/voice');

  const VoiceService();

  /// Speaks [text] (already summarised by the caller when it is a
  /// long reply; approval questions are spoken whole). Returns
  /// true when the native side accepted the utterance.
  Future<bool> speak(String text, {String locale = 'ar'}) async {
    final spoken = text.trim();
    if (spoken.isEmpty) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'speak',
            {'text': spoken, 'locale': locale},
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Device audio-effect availability (noise suppressor etc).
  /// SpeechRecognizer owns its capture, so effects cannot be
  /// attached from outside; this is for honest logging only.
  Future<Map<String, bool>> audioEffects() async {
    try {
      final r = await _channel.invokeMapMethod<String, bool>('audioEffects');
      return r ?? const {};
    } catch (_) {
      return const {};
    }
  }

  /// Opens system voice-input settings, where the on-device
  /// Arabic language pack can be downloaded for offline use.
  Future<bool> openVoiceSettings() async {
    try {
      return await _channel.invokeMethod<bool>('openVoiceSettings') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Stops any current utterance (the stop button owns this too).
  Future<void> stop() async {
    try {
      await _channel.invokeMethod<bool>('stop');
    } catch (_) {
      // Best-effort: nothing speaking is the desired end state.
    }
  }
}
