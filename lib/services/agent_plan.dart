import 'dart:convert';

import 'tool_registry.dart';

/// A short plan the agent writes before acting on a multi-step request.
///
/// Lightweight planner layer on top of the existing tool loop: the model
/// writes at most [AgentPlan.maxSteps] steps, the loop works through them
/// one at a time, and each finished step is reduced to a one-line summary
/// so the loop's message context never accumulates raw tool output.
/// Pure Dart — no Flutter, no GetX — so it is unit-testable on its own.
enum AgentPlanStepStatus { pending, doing, done, failed }

/// One step of a plan: a short goal in plain words plus its state.
/// [doneWhen] (from a JSON plan) says how to know the step worked;
/// [toolHint] suggests which tool to use. Both are optional hints —
/// the loop never fails a step for lacking them.
class AgentPlanStep {
  /// The step's goal, e.g. 'Create notes.md with the shopping list'.
  /// Mutable in place, like [status] and [summary]: the loop's
  /// mechanical edit enforcement rewrites a write step's target file
  /// when the user asked to edit a named file.
  String text;

  AgentPlanStepStatus status;

  /// True once the step has had its one corrective retry.
  bool retried;

  /// One-line summary of the step's result, once finished.
  String? summary;

  /// How to know this step worked (JSON plans only).
  final String? doneWhen;

  /// Suggested tool for this step (JSON plans only).
  final String? toolHint;

  AgentPlanStep(
    this.text, {
    this.status = AgentPlanStepStatus.pending,
    this.retried = false,
    this.summary,
    this.doneWhen,
    this.toolHint,
  });
}

class AgentPlan {
  /// Hard cap: a plan never has more than 5 steps.
  static const maxSteps = 5;

  /// Longest step text kept from the model's reply.
  static const maxStepChars = 200;

  /// Longest one-line summary kept for a finished step.
  static const maxSummaryChars = 200;

  /// The plan's overall goal (JSON plans only).
  final String? goal;

  final List<AgentPlanStep> steps;

  AgentPlan(this.steps, {this.goal});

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
  /// Plain text, no emoji: this line is stored and re-enters the
  /// model's context on later turns, and the model imitates emoji it
  /// sees in its history (live proof 2026-12-03: a 🤖 token leaked
  /// into generated prose after emoji tool lines).
  String planLine() {
    final buffer = StringBuffer(
        'Plan (${steps.length} ${steps.length == 1 ? 'step' : 'steps'}):');
    for (var i = 0; i < steps.length; i++) {
      buffer.writeln();
      buffer.write('${i + 1}. ${steps[i].text}');
    }
    return buffer.toString();
  }

  /// Visible line for a finished step, e.g. 'Step 2 done: ...'.
  /// Plain text, like [planLine]: stored lines feed the model's
  /// context, so no emoji here either.
  String doneLine(int index) => 'Step ${index + 1} done: ${steps[index].text}';

  /// Visible line for a step that failed after its one retry.
  /// Plain text, like [planLine].
  String failedLine(int index) =>
      'Step ${index + 1} failed: ${steps[index].text}';

  /// Tool names this plan names that do not exist in
  /// [ToolRegistry], from two places: a JSON plan's `toolHint`, and
  /// a step that names its tool in quotes — "Use the 'Word' tool to
  /// open …" is how a hallucinated tool reaches a text plan (live
  /// proof 2026-12-03: four steps in a row called a 'Word' tool).
  ///
  /// Only a Capitalized quoted word counts as a tool name: a
  /// lowercase word is descriptive ('the "file" tool'), a capitalized
  /// one is a product name the model invented ('Word', 'Excel').
  /// A quoted name that IS a registry tool ('guestRead') is never
  /// reported. Pure — the adoption site calls this before adopting.
  List<String> unknownToolNames() {
    final found = <String>{};
    for (final step in steps) {
      final hint = step.toolHint;
      if (hint != null &&
          hint.trim().isNotEmpty &&
          ToolRegistry.byName(hint.trim()) == null) {
        found.add(hint.trim());
      }
      final quoted =
          RegExp(r'''['"]([A-Z][A-Za-z0-9_]*)['"]\s+tool\b''')
              .allMatches(step.text);
      for (final match in quoted) {
        final name = match.group(1)!;
        if (ToolRegistry.byName(name) == null) found.add(name);
      }
    }
    return found.toList();
  }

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

  /// Parses a strict JSON plan, or null when the reply holds no usable
  /// one. Accepted shape:
  ///
  ///   {"goal": "what to achieve",
  ///    "steps": [{"id": 1, "title": "first action",
  ///               "doneWhen": "how to know it worked",
  ///               "toolHint": "guestShell"}]}
  ///
  /// Validation is strict: a missing/empty goal, a missing or
  /// non-list `steps`, no steps at all, or any step without a
  /// non-empty title rejects the whole plan (the caller falls back to
  /// [parse], the text path). A one-step plan is accepted: a single
  /// action the model framed as a plan must run as a plan, never be
  /// shown to the user as raw JSON. Extra steps past [maxSteps] are
  /// dropped, like the text path. `id`, `doneWhen` and `toolHint` are
  /// optional. Never throws.
  static AgentPlan? tryParseJson(String reply) {
    try {
      var text = reply.trim();
      if (text.startsWith('```')) {
        final end = text.indexOf('```', 3);
        if (end > 3) text = text.substring(3, end).trim();
        if (text.startsWith('json')) text = text.substring(4).trim();
      }
      final start = text.indexOf('{');
      if (start < 0) return null;
      final end = text.lastIndexOf('}');
      if (end <= start) return null;
      final decoded = jsonDecode(text.substring(start, end + 1));
      if (decoded is! Map<String, dynamic>) return null;
      final goal = decoded['goal'];
      if (goal is! String || goal.trim().isEmpty) return null;
      final rawSteps = decoded['steps'];
      if (rawSteps is! List || rawSteps.isEmpty) return null;
      final steps = <AgentPlanStep>[];
      for (final raw in rawSteps) {
        if (steps.length >= maxSteps) break;
        if (raw is! Map) return null;
        final title = raw['title'];
        if (title is! String || title.trim().isEmpty) return null;
        var stepText = title.trim();
        if (stepText.length > maxStepChars) {
          stepText = '${stepText.substring(0, maxStepChars)}…';
        }
        final doneWhen = raw['doneWhen'];
        final toolHint = raw['toolHint'];
        steps.add(AgentPlanStep(
          stepText,
          doneWhen: doneWhen is String && doneWhen.trim().isNotEmpty
              ? doneWhen.trim()
              : null,
          toolHint: toolHint is String && toolHint.trim().isNotEmpty
              ? toolHint.trim()
              : null,
        ));
      }
      if (steps.isEmpty) return null;
      return AgentPlan(steps, goal: goal.trim());
    } catch (_) {
      return null;
    }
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
    // Guest / wireless shell results start with "exit=<code>": a
    // non-zero exit is a failure even when the output carries no
    // failure keyword (e.g. `grep` with no match exits 1 silently).
    // exit=0 is success and falls through to the keyword checks.
    final exitMatch = RegExp(r'^exit=\s*(\d+)').firstMatch(first);
    if (exitMatch != null) {
      return int.tryParse(exitMatch.group(1)!) != 0;
    }
    return first.contains('failed') ||
        first.contains('could not') ||
        first.contains('cannot') ||
        first.contains('not found') ||
        first.contains('nothing matching') ||
        first.contains('timed out') ||
        first.contains('no output') ||
        // A tool whose permission is off reports "… is not enabled"
        // (accessibility) or "… is not available" (unpaired, guest
        // not set up, memory off) — that is a failed step, not a done
        // one: before this the loop marked a tap with the service off
        // as "Step 1 done" (video proof 2026-12-01).
        first.contains('is not enabled') ||
        first.contains('not available') ||
        // A hallucinated tool name reports 'Unknown tool "X".
        // Available tools: …' — that is a failed step, not a done
        // one: live proof 2026-12-03, four steps in a row called a
        // 'Word' tool that does not exist and were all marked done,
        // so the model believed the document was open.
        first.contains('unknown tool');
  }

  /// True when [result] is executeTool's unknown-tool error
  /// ('Unknown tool "X". Available tools: …'). The precise detector
  /// for the forced listTools re-probe: [looksFailed] decides the
  /// verdict, this decides the trigger. First line only, like
  /// [looksFailed] — a later line may legitimately mention it.
  static bool isUnknownToolResult(String result) {
    final first = result.split('\n').first.trim().toLowerCase();
    return first.contains('unknown tool');
  }

  /// The invented name from an unknown-tool result, or null when the
  /// result is not one. Used to name the hallucination in the
  /// re-probe prompt ('The tool "Word" does not exist…').
  static String? unknownToolName(String result) {
    final match =
        RegExp(r'''Unknown tool "([^"]+)"''').firstMatch(result);
    return match?.group(1);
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

/// What kind of work a user message asks for (Phase 3).
/// The router's verdict feeds TaskRun.mode: only task / background
/// intents create a TaskRun; plain chat never does.
enum AgentIntent { chat, task, tool, background }

/// Rule-based intent router (Phase 3). No model call — keywords and
/// shape only. It is deliberately conservative: anything it cannot
/// classify as work falls through to chat, and the loop's own plan
/// probe still runs, so a misclassification never loses planning.
class IntentRouter {
  static const _backgroundSignals = [
    'background',
    'in the background',
    'keep running',
    'long-running',
    'long running',
    'run in background',
  ];

  static const _taskSignals = [
    'and then',
    'after that',
    'first ',
    'multi-step',
    'multiple steps',
    'several steps',
    'step 1',
    'step by step',
  ];

  static const _actionVerbs = [
    'create',
    'write',
    'read',
    'run',
    'install',
    'download',
    'open',
    'check',
    'list',
    'search',
    'move',
    'copy',
    'delete',
    'build',
    'test',
    'send',
    'save',
    'find',
    'show',
    'set up',
    'setup',
  ];

  static const _singleActionStarts = [
    'tap',
    'click',
    'swipe',
    'scroll',
    'press',
    'back',
    'home',
    'open',
    'go to',
    'take a screenshot',
    'dump the screen',
    'screenshot',
  ];

  static AgentIntent classify(String message) {
    final text = message.trim().toLowerCase();
    if (text.isEmpty) return AgentIntent.chat;

    // Long work first: it outranks everything else.
    for (final signal in _backgroundSignals) {
      if (text.contains(signal)) return AgentIntent.background;
    }

    // The message itself lists steps.
    if (RegExp(r'(^|\n)\s*\d+[.)]\s+\w').hasMatch(text)) {
      return AgentIntent.task;
    }
    for (final signal in _taskSignals) {
      if (text.contains(signal)) return AgentIntent.task;
    }
    // Two action verbs joined by "and" = more than one action.
    if (text.contains(' and ')) {
      var verbs = 0;
      for (final verb in _actionVerbs) {
        if (text.contains(verb)) verbs++;
        if (verbs >= 2) return AgentIntent.task;
      }
    }

    // One clear action, phrased as a command.
    var first = text;
    if (first.startsWith('please ')) first = first.substring(7);
    for (final start in _singleActionStarts) {
      if (first.startsWith(start)) return AgentIntent.tool;
    }
    // A short imperative with exactly one action verb.
    if (!text.contains('?') && text.length < 120) {
      var verbs = 0;
      for (final verb in _actionVerbs) {
        if (text.contains(verb)) verbs++;
      }
      if (verbs == 1) return AgentIntent.tool;
    }

    return AgentIntent.chat;
  }
}

/// The verdict of one step's deterministic check (Phase 3).
class StepVerification {
  /// True when the step's tool call verifiably worked.
  final bool verified;

  /// One-line human reason, kept in the StepTrace and the event log.
  final String reason;

  const StepVerification(this.verified, this.reason);
}

/// Deterministic step verifier (Phase 3). The exit code is the check:
/// [AgentPlan.looksFailed] decides failure, exactly like the loop
/// already did — so wrapping a step in the verifier never changes
/// the loop's outcome. A `doneWhen` from a JSON plan only adds
/// confidence when the result visibly meets it; it never fails a step
/// whose tool call succeeded, because a tool result need not echo the
/// doneWhen text (e.g. `exit=0` after `touch notes.md`).
///
/// The deeper checks the plan names (file exists via guestRead, grep
/// via guestSearch, screen text via dumpScreen) happen when the model
/// itself chooses those tools — the prompt already tells it to verify
/// — and their results flow through this same verifier.
class StepVerifier {
  static StepVerification verify({
    required String toolResult,
    String? doneWhen,
    String? toolHint,
  }) {
    if (AgentPlan.looksFailed(toolResult)) {
      return StepVerification(
        false,
        'tool failed: ${AgentPlan.summarizeResult(toolResult)}',
      );
    }
    final done = doneWhen?.trim() ?? '';
    if (done.isNotEmpty) {
      final keywords = _doneWhenKeywords(done);
      final lower = toolResult.toLowerCase();
      if (keywords.any((k) => lower.contains(k))) {
        return StepVerification(true, 'doneWhen met: $done');
      }
      return StepVerification(
        true,
        'exit ok — doneWhen not directly confirmed: $done',
      );
    }
    return const StepVerification(true, 'exit ok');
  }

  /// Checkable tokens from a doneWhen: quoted strings, file-like
  /// tokens (with / or a dot), and words of length ≥ 4 — minus
  /// common stopwords that would match almost any output.
  static List<String> _doneWhenKeywords(String doneWhen) {
    final out = <String>{};
    final quoted = RegExp(r'"([^"]+)"').allMatches(doneWhen);
    for (final m in quoted) {
      final q = m.group(1)!.trim().toLowerCase();
      if (q.length >= 3) out.add(q);
    }
    const stopwords = {
      'the', 'that', 'with', 'from', 'when', 'file', 'exists',
      'should', 'shows', 'show', 'have', 'been', 'then', 'work',
      'works', 'done', 'true', 'open', 'this',
    };
    for (final word in doneWhen.toLowerCase().split(RegExp(r'\s+'))) {
      final clean = word.replaceAll(RegExp(r'[^a-z0-9./_-]'), '');
      if (clean.length < 4 || stopwords.contains(clean)) continue;
      out.add(clean);
    }
    return out.toList();
  }
}
