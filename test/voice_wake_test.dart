import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/voice_wake.dart';

void main() {
  final t0 = DateTime(2026, 12, 18, 18, 31);

  test('active window 160s direct commands', () {
    final m = VoiceWakeMachine()..start(t0);
    expect(m.phase, VoiceWakePhase.active);
    expect(m.onUtterance('افتح الساعة', t0), 'افتح الساعة');
    expect(m.onUtterance('hey loca open clock', t0), 'open clock');
    expect(m.tick(t0.add(const Duration(seconds: 159))), isFalse);
  });

  test('after 160s idle wake-only, hey loca reopens', () {
    final m = VoiceWakeMachine()..start(t0);
    final later = t0.add(const Duration(seconds: 161));
    expect(m.tick(later), isTrue);
    expect(m.phase, VoiceWakePhase.wakeOnly);
    expect(m.onUtterance('افتح الساعة', later), isNull);
    expect(m.onUtterance('هي لوكا افتح الساعة', later), 'افتح الساعة');
    expect(m.phase, VoiceWakePhase.active);
  });

  test('wake variants and non-wake local', () {
    expect(VoiceWakeMachine.stripWakePhrase('Hey Loca, stop'), 'stop');
    expect(VoiceWakeMachine.stripWakePhrase('هي لوكا'), '');
    expect(VoiceWakeMachine.stripWakePhrase('local models'), isNull);
    expect(VoiceWakeMachine.stripWakePhrase('hello'), isNull);
  });

  test('language-pack and dead-session errors need system fallback', () {
    expect(sttNeedsSystemFallback('error_language_unavailable'), isTrue);
    expect(sttNeedsSystemFallback('error_language_not_supported'), isTrue);
    expect(sttNeedsSystemFallback('dead_session'), isTrue);
    expect(sttNeedsSystemFallback('error_no_match'), isFalse);
    expect(sttNeedsSystemFallback('error_speech_timeout'), isFalse);
  });

  test('dialect command forms normalize to standard verbs', () {
    expect(normalizeDialectCommand('افتحلي الواتساب'), 'افتح الواتساب');
    expect(normalizeDialectCommand('سكّر هاد التطبيق'), 'أغلق هاد التطبيق');
    expect(normalizeDialectCommand('وديني على الإعدادات'), 'افتح الإعدادات');
    expect(normalizeDialectCommand('افتح الساعة'), 'افتح الساعة');
    final m = VoiceWakeMachine()..start(t0);
    expect(m.onUtterance('افتحلي المنبه', t0), 'افتح المنبه');
  });

  test('VAD gate ignores small noises, accepts clear speech', () {
    final noise = VadGate();
    for (final l in [-1.0, 0.2, 0.8, 0.4, -0.5]) noise.addLevel(l);
    expect(noise.clearSpeech, isFalse);
    final blip = VadGate();
    for (final l in [0.0, 3.0, 0.0]) blip.addLevel(l);
    expect(blip.clearSpeech, isFalse);
    final speech = VadGate();
    for (final l in [0.5, 2.0, 3.5, 2.5, 1.2, 0.3]) speech.addLevel(l);
    expect(speech.clearSpeech, isTrue);
  });
}
