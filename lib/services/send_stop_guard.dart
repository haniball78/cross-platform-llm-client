/// Send/stop tap guard for the unified chat button.
///
/// The same physical button is Send while idle and Stop while
/// generating. Device proof 2026-12-16: one send tap registered as
/// both, cancelling the generation it had just started. The guard
/// makes that impossible: a send is accepted only while idle, and a
/// stop is accepted only for a generation that started before the
/// tap — a stop arriving within [stopGrace] of the send that started
/// the current generation is the same tap echoing, not a new intent.
///
/// Pure Dart with injected time, so it is unit-testable.
class SendStopGuard {
  SendStopGuard({this.stopGrace = const Duration(milliseconds: 700)});

  /// Window after a send during which a stop tap is ignored.
  final Duration stopGrace;

  DateTime? _generationStartedAt;

  /// When the current generation was started by an accepted send.
  DateTime? get generationStartedAt => _generationStartedAt;

  /// Whether a send may proceed at [now]. [busy] is the caller's
  /// loading/streaming state. An accepted send stamps the generation
  /// start so a stop echoing the same tap can be recognised.
  bool trySend(DateTime now, {required bool busy}) {
    if (busy) return false;
    _generationStartedAt = now;
    return true;
  }

  /// Whether a stop tap at [now] may cancel. [busy] is the caller's
  /// loading/streaming state; [force] is for internal stops (chat
  /// switch, new chat) that are not taps and must always act.
  bool tryStop(DateTime now, {required bool busy, bool force = false}) {
    if (!busy) return false;
    if (force) return true;
    final started = _generationStartedAt;
    if (started != null && now.difference(started) < stopGrace) {
      return false;
    }
    return true;
  }

  /// Marks the generation finished so a later stop cannot act on it.
  void generationEnded() => _generationStartedAt = null;
}
