/// A short plan the agent writes before acting on a multi-step request.
///
/// Lightweight planner layer on top of the existing tool loop: the model
/// writes at most [AgentPlan.maxSteps] steps, the loop works through them
/// one at a time, and each finished step is reduced to a one-line summary
/// so the loop's message context never accumulates raw tool output.
/// Pure Dart — no Flutter, no GetX — so it is unit-testable on its own.
enum AgentPlanStepStatus { pending, doing, done, failed }

/// One step of a plan: a short goal in plain words plus its state.
class AgentPlanStep {
  /// The step's goal, e.g. 'Create notes.md with the shopping list'.
  final String text;

  AgentPlanStepStatus status;

  /// True once the step has had its one corrective retry.
  bool retried;

  /// One-line summary of the step's result, once finished.
  String? summary;

  AgentPlanStep(
    this.text, {
    this.status = AgentPlanStepStatus.pending,
    this.retried = false,
    this.summary,
  });
}

class AgentPlan {
  /// Hard cap: a plan never has more than 5 steps.
  static const maxSteps = 5;

  /// Longest step text kept from the model's reply.
  static const maxStepChars = 200;

  /// Longest one-line summary kept for a finished step.
  static const maxSummaryChars = 200;

  final List<AgentPlanStep> steps;

  AgentPlan(this.steps);

  /// Index of the first step still to do, or -1 when the plan is over.
  int get currentIndex => steps.indexWhere(
        (s) =>
            s.status == AgentPlanStepStatus.pending ||
            s.status == AgentPlanStepStatus.doing,
      );

  /// The step being worked on, or null when the plan is over.
  AgentPlanStep? get current =>
      currentIndex < 0 ? null : steps[currentIndex];

  /// True when every step is done or failed.
  bool get isComplete => currentIndex < 0;

  /// True when every step finished successfully.
  bool get allDone =>
      steps.isNotEmpty &&
      steps.every((s) => s.status == AgentPlanStepStatus.done);

  /// The visible line that shows the whole plan in the chat.
  String planLine() {
    final buffer = StringBuffer('📋 Plan (${steps.length} steps):');
    for (var i = 0; i < steps.length; i++) {
      buffer.writeln();
      buffer.write('${i + 1}. ${steps[i].text}');
    }
    return buffer.toString();
  }

  /// Visible line for a finished step, e.g. '✓ Step 2 done: ...'.
  String doneLine(int index) => '✓ Step ${index + 1} done: ${steps[index].text}';

  /// Visible line for a step that failed after its one retry.
  String failedLine(int index) =>
      '✗ Step ${index + 1} failed: ${steps[index].text}';

  /// Parses a plan from a model reply, or null when the reply holds no
  /// usable plan. Accepts the asked-for format:
  ///
  ///   PLAN:
  ///   1. First action
  ///   2. Second action
  ///
  /// and, as a fallback, a reply that is only numbered lines. A plan
  /// needs at least 2 steps — a single action is not a plan and goes
  /// straight to the free-form loop. Extra steps past [maxSteps] are
  /// dropped, and a fenced (```) reply is unwrapped first.
  static AgentPlan? parse(String reply) {
    var text = reply.trim();
    if (text.startsWith('```')) {
      final end = text.indexOf('```', 3);
      if (end > 3) text = text.substring(3, end).trim();
      if (text.startsWith('plan')) text = text.substring(4).trim();
    }
    final lines = text.split('\n');
    var start = 0;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].trim().toUpperCase().startsWith('PLAN:')) {
        start = i + 1;
        break;
      }
    }
    final numbered = RegExp(r'^\s*\d+[.)]\s+(.+?)\s*$');
    final steps = <AgentPlanStep>[];
    for (var i = start; i < lines.length && steps.length < maxSteps; i++) {
      final match = numbered.firstMatch(lines[i]);
      if (match == null) {
        // Blank lines are skipped; any other text ends the plan.
        if (steps.isNotEmpty && lines[i].trim().isNotEmpty) break;
        continue;
      }
      var stepText = match.group(1)!.trim();
      if (stepText.length > maxStepChars) {
        stepText = '${stepText.substring(0, maxStepChars)}…';
      }
      if (stepText.isNotEmpty) steps.add(AgentPlanStep(stepText));
    }
    if (steps.length < 2) return null;
    return AgentPlan(steps);
  }

  /// Deterministic check: did this tool result fail? Every tool in
  /// [AgentService.executeTool] reports failure with 'failed' (or
  /// 'ERROR') in the first line, so only the first line is checked —
  /// a later line may legitimately mention the word (e.g. a screen
  /// dump showing 'Download failed').
  static bool looksFailed(String result) {
    if (result.startsWith('ERROR')) return true;
    // Native failures come back as "error: …" (dead guest, timeout,
    // not set up). Without this the plan marks a dead guest as done.
    if (result.startsWith('error:')) return true;
    final first = result.split('\n').first.trim().toLowerCase();
    return first.contains('failed') ||
        first.contains('could not') ||
        first.contains('cannot') ||
        first.contains('not found') ||
        first.contains('nothing matching') ||
        first.contains('timed out') ||
        first.contains('no output');
  }

  /// One-line summary of a tool result: the first non-empty line,
  /// whitespace collapsed, capped at [maxChars]. This is what stays in
  /// the loop's message context once a step is finished; the raw
  /// output is dropped.
  static String summarizeResult(String result, {int maxChars = 200}) {
    final lines = result
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    var first = lines.isEmpty ? result.trim() : lines.first;
    first = first.replaceAll(RegExp(r'\s+'), ' ');
    if (first.length > maxChars) {
      first = '${first.substring(0, maxChars)}…';
    }
    return first;
  }
}
