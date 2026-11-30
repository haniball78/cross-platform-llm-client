import '../core/constants.dart';

/// Context budget (Phase 1): builds the prompt packet the model sees
/// with a fixed budget, instead of the full session history.
///
/// Pure Dart — no Flutter, no GetX — unit-testable on its own.
///
/// What the packet holds, in order:
///   1. the system prompt (short, fixed; memory + session summary are
///      appended only when the caller passes them),
///   2. selected memory facts (at most [AppConstants.contextMaxMemoryFacts]),
///   3. a one-paragraph session summary (passed in; empty until Phase 2),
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
  /// turns, no system message). [selectedMemory] and [sessionSummary]
  /// are empty until the memory work of Phase 2 lands; the caps are
  /// enforced whenever a caller passes them.
  static ContextPacket build({
    required String systemPrompt,
    required List<Map<String, String>> history,
    List<String> selectedMemory = const [],
    String sessionSummary = '',
    String? lastToolResult,
    int recentTurns = AppConstants.contextRecentTurns,
    int maxMemoryFacts = AppConstants.contextMaxMemoryFacts,
    int maxToolResultChars = AppConstants.contextMaxToolResultChars,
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
    final turns = List<Map<String, String>>.from(budgeted.turns);
    if (lastToolResult != null && lastToolResult.trim().isNotEmpty) {
      var result = lastToolResult.trim();
      if (result.length > maxToolResultChars) {
        result = '${result.substring(0, maxToolResultChars)}…[truncated]';
      }
      turns.add({'role': 'user', 'content': 'Tool result:\n$result'});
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
      turnsDropped: budgeted.turnsDropped,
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
