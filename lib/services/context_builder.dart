import '../core/constants.dart';

/// Context budget (Phase 1): builds the prompt packet the model sees
/// with a fixed budget, instead of the full session history.
///
/// Pure Dart — no Flutter, no GetX — unit-testable on its own.
///
/// What the packet holds, in order:
///   1. the system prompt (memory facts already ride in it — see
///      AgentService.withMemory — plus the session summary when the
///      caller passes one),
///   2. optional extra memory facts passed as [selectedMemory]
///      (at most [AppConstants.contextMaxMemoryFacts]; the recall
///      path does not use this — facts go in through the system
///      prompt, so they are never capped here),
///   3. a one-paragraph session summary (passed in; empty when the
///      session has none yet),
///   4. the last N turns (default [AppConstants.contextRecentTurns]),
///   5. only the last tool result (older ones are dropped, counted).
///
/// Old raw tool messages beyond the last one are dropped; their
/// summaries are not re-injected — the loop already collapses finished
/// steps to one-line summaries in its own message list.
class ContextPacket {
  /// The system prompt, with memory + summary appended when provided.
  final String systemPrompt;

  /// The budgeted turns (no system message).
  final List<Map<String, String>> turns;

  /// The full packet, ready to send: [system, ...turns].
  final List<Map<String, String>> messages;

  /// Approximate tokens in the packet (chars / 4, rounded up).
  final int estimatedTokens;

  /// Turns sent (including an appended last-tool-result, if any).
  final int turnsKept;

  /// Turns in the input history that were not sent.
  final int turnsDropped;

  /// Old tool-result turns folded away (only the last one is kept).
  final int toolResultsFolded;

  /// Memory facts actually included.
  final int memoryFactsUsed;

  const ContextPacket({
    required this.systemPrompt,
    required this.turns,
    required this.messages,
    required this.estimatedTokens,
    required this.turnsKept,
    required this.turnsDropped,
    required this.toolResultsFolded,
    required this.memoryFactsUsed,
  });
}

class ContextBuilder {
  /// Builds the budgeted packet for one model call.
  ///
  /// [history] is the full session/loop history (user + assistant
  /// turns, no system message). [selectedMemory] is an optional extra
  /// (capped at [maxMemoryFacts]); the recall path does not use it —
  /// all facts ride in [systemPrompt] already, uncapped.
  /// [sessionSummary] is appended when non-empty.
  static ContextPacket build({
    required String systemPrompt,
    required List<Map<String, String>> history,
    List<String> selectedMemory = const [],
    String sessionSummary = '',
    int recentTurns = AppConstants.contextRecentTurns,
    int maxMemoryFacts = AppConstants.contextMaxMemoryFacts,
    int maxToolResultChars = AppConstants.contextMaxToolResultChars,
    int? maxEstimatedTokens,
  }) {
    final memory = selectedMemory.take(maxMemoryFacts).toList();
    var system = systemPrompt;
    if (memory.isNotEmpty) {
      system = '$system\n\nWhat you remember:\n'
          '${memory.map((f) => '- $f').join('\n')}';
    }
    if (sessionSummary.trim().isNotEmpty) {
      system = '$system\n\nSession summary: ${sessionSummary.trim()}';
    }

    final budgeted = budgetTurns(
      history,
      recentTurns: recentTurns,
      maxToolResultChars: maxToolResultChars,
    );
    var turns = List<Map<String, String>>.from(budgeted.turns);
    // Hard fit: the packet must never exceed the model's window
    // minus the reply reserve the caller subtracted. Overflow is
    // not a soft failure on-device — LiteRT answered 4146>=4096
    // with a stream error and a later run SIGSEGV'd (2026-12-16).
    // Drop oldest turns first (the current turn is last and always
    // kept), then shrink the system prompt keeping head and tail
    // (the plan format rides at the tail and must survive).
    if (maxEstimatedTokens != null && maxEstimatedTokens > 0) {
      int est() {
        var chars = system.length;
        for (final t in turns) {
          chars += (t['content'] ?? '').length;
        }
        return (chars / AppConstants.contextCharsPerToken).ceil();
      }

      while (est() > maxEstimatedTokens && turns.length > 1) {
        turns.removeAt(0);
      }
      if (est() > maxEstimatedTokens) {
        final turnChars = turns.fold<int>(
            0, (a, t) => a + (t['content'] ?? '').length);
        final systemBudget =
            maxEstimatedTokens * AppConstants.contextCharsPerToken -
                turnChars;
        if (systemBudget >= 400 && system.length > systemBudget) {
          const marker = '\n…[trimmed to fit context]…\n';
          final head = systemBudget * 2 ~/ 3;
          final tail = systemBudget - head - marker.length;
          system = '${system.substring(0, head)}$marker'
              '${system.substring(system.length - tail)}';
        }
      }
    }

    final messages = <Map<String, String>>[
      {'role': 'system', 'content': system},
      ...turns,
    ];
    var chars = system.length;
    for (final turn in turns) {
      chars += (turn['content'] ?? '').length;
    }
    return ContextPacket(
      systemPrompt: system,
      turns: turns,
      messages: messages,
      estimatedTokens:
          (chars / AppConstants.contextCharsPerToken).ceil(),
      turnsKept: turns.length,
      turnsDropped:
          budgeted.turnsDropped + (budgeted.turns.length - turns.length),
      toolResultsFolded: budgeted.toolResultsFolded,
      memoryFactsUsed: memory.length,
    );
  }

  /// Budgets a bare turn list (no system message): keeps only the last
  /// tool-result turn (truncated) and the last [recentTurns] turns.
  /// The current turn is always the last one, so it is always kept.
  /// Returns the kept turns plus drop counts.
  static ({
    List<Map<String, String>> turns,
    int turnsDropped,
    int toolResultsFolded,
  }) budgetTurns(
    List<Map<String, String>> history, {
    int recentTurns = AppConstants.contextRecentTurns,
    int maxToolResultChars = AppConstants.contextMaxToolResultChars,
  }) {
    // A system message never belongs in the turn list: build() adds
    // it back exactly once.
    final noSystem =
        history.where((m) => m['role'] != 'system').toList();

    // Fold old tool results: only the last one survives.
    var lastResultIndex = -1;
    for (var i = noSystem.length - 1; i >= 0; i--) {
      if (_isToolResultTurn(noSystem[i])) {
        lastResultIndex = i;
        break;
      }
    }
    var folded = 0;
    final kept = <Map<String, String>>[];
    for (var i = 0; i < noSystem.length; i++) {
      final turn = noSystem[i];
      if (_isToolResultTurn(turn)) {
        if (i == lastResultIndex) {
          kept.add(_truncateToolResult(turn, maxToolResultChars));
        } else {
          folded++;
        }
      } else {
        kept.add(turn);
      }
    }

    final windowed = kept.length > recentTurns
        ? kept.sublist(kept.length - recentTurns)
        : kept;
    return (
      turns: windowed,
      turnsDropped: history.length - windowed.length,
      toolResultsFolded: folded,
    );
  }

  /// A tool-result turn, as the agent loop writes it: a user message
  /// whose first line is 'Tool <name> result:'.
  static bool _isToolResultTurn(Map<String, String> turn) {
    if (turn['role'] != 'user') return false;
    final content = turn['content'] ?? '';
    if (!content.startsWith('Tool ')) return false;
    return content.split('\n').first.contains('result:');
  }

  static Map<String, String> _truncateToolResult(
    Map<String, String> turn,
    int maxChars,
  ) {
    final content = turn['content'] ?? '';
    if (content.length <= maxChars) return turn;
    return {
      'role': turn['role'] ?? 'user',
      'content': '${content.substring(0, maxChars)}…[truncated]',
    };
  }
}
