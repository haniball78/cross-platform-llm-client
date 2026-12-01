import '../core/constants.dart';
import 'agent_plan.dart';

/// Agent run observability (Phase 0): the internal event log, the
/// per-round metrics, and the unified tool-result normalizer.
///
/// Pure Dart — no Flutter, no GetX — so it is unit-testable on its own,
/// like agent_plan.dart. AgentService records into an [AgentEventLog]
/// and mirrors it to an RxList that the Inspector widget observes.
///
/// Events are separate from the app log (AppLogService): the app log is
/// the persisted error log (Settings → Logs); this log is the live
/// timeline of one agent run, shown only in the Inspector.

/// Kinds of agent activity. The Inspector renders each kind with its
/// own icon and colour.
enum AgentEventKind { plan, tool, verify, error, note }

/// One recorded moment of an agent run.
class AgentEvent {
  final DateTime timestamp;
  final AgentEventKind kind;

  /// Short one-line text, e.g. 'guestShell "ls -la"' or 'Step 2 done'.
  final String text;

  /// Longer detail, e.g. the full plan text or the tool-result evidence.
  final String? details;

  /// Per-round metrics, set on tool events: the loop round (1-based),
  /// the tool name, how long the call took, and whether it failed.
  /// A tool event with [failed] == null is the call itself (no outcome
  /// yet); a tool event with [failed] set is the call's result.
  final int? round;
  final String? tool;
  final int? durationMs;
  final bool? failed;

  AgentEvent({
    required this.kind,
    required this.text,
    this.details,
    DateTime? timestamp,
    this.round,
    this.tool,
    this.durationMs,
    this.failed,
  }) : timestamp = timestamp ?? DateTime.now();
}

/// Capped in-memory log of one agent run's events (oldest first).
/// AgentService keeps one and mirrors it to an RxList for the UI.
class AgentEventLog {
  final List<AgentEvent> _events = [];

  /// Events in recording order (oldest first).
  List<AgentEvent> get events => List.unmodifiable(_events);

  int get length => _events.length;

  bool get isEmpty => _events.isEmpty;

  void add(AgentEvent event) {
    _events.add(event);
    if (_events.length > AppConstants.agentEventMaxEvents) {
      _events.removeRange(
          0, _events.length - AppConstants.agentEventMaxEvents);
    }
  }

  void clear() => _events.clear();

  /// Tool calls recorded (kind == tool, no outcome yet).
  int get toolCallCount => _events
      .where((e) => e.kind == AgentEventKind.tool && e.failed == null)
      .length;

  /// Tool results recorded (kind == tool, with an outcome).
  int get toolResultCount => _events
      .where((e) => e.kind == AgentEventKind.tool && e.failed != null)
      .length;

  /// Tool results that failed.
  int get failureCount =>
      _events.where((e) => e.failed == true).length;

  /// Total time spent in tool calls, in milliseconds.
  int get totalDurationMs => _events.fold<int>(
      0, (sum, e) => sum + (e.durationMs ?? 0));

  /// The latest plan event, if the run has a plan.
  AgentEvent? get lastPlan {
    for (var i = _events.length - 1; i >= 0; i--) {
      if (_events[i].kind == AgentEventKind.plan) return _events[i];
    }
    return null;
  }

  /// Phase 5 — the Inspector's Errors section: failed tool results
  /// plus error-kind events, in recording order. A pure selection
  /// over a list, so the widget and the tests share the rule.
  static List<AgentEvent> failuresOf(List<AgentEvent> events) => events
      .where((e) =>
          (e.kind == AgentEventKind.tool && e.failed == true) ||
          e.kind == AgentEventKind.error)
      .toList();

  /// Phase 5 — the verification outcome for one plan step: the
  /// latest verify event for that 1-based step number, or null when
  /// the step has not been verified yet. The Inspector's plan section
  /// shows its details as the step's reason.
  static AgentEvent? latestVerifyFor(List<AgentEvent> events, int step) {
    for (var i = events.length - 1; i >= 0; i--) {
      final event = events[i];
      if (event.kind == AgentEventKind.verify &&
          event.text.startsWith('Step $step ')) {
        return event;
      }
    }
    return null;
  }
}

/// One tool result reduced to ok/fail + a short summary + evidence.
class NormalizedToolResult {
  final bool ok;

  /// One-line human summary (first line, capped).
  final String summary;

  /// Short machine-useful fact: the exit code when the result carries
  /// one, else the full first line.
  final String evidence;

  const NormalizedToolResult({
    required this.ok,
    required this.summary,
    required this.evidence,
  });
}

/// Unifies every tool result into ok/fail + summary + evidence, so the
/// Inspector, the plan loop and the metrics never disagree about
/// whether a call failed.
class ResultNormalizer {
  /// Same failure rule as the plan loop ([AgentPlan.looksFailed]) so
  /// the Inspector never disagrees with the loop's retry decisions.
  static NormalizedToolResult normalize(String rawResult) {
    final failed = AgentPlan.looksFailed(rawResult);
    return NormalizedToolResult(
      ok: !failed,
      summary: AgentPlan.summarizeResult(rawResult),
      evidence: _evidence(rawResult),
    );
  }

  static String _evidence(String raw) {
    final first = raw.split('\n').first.trim();
    if (first.startsWith('exit=')) return first;
    if (first.length > 500) return '${first.substring(0, 500)}…';
    return first;
  }
}
