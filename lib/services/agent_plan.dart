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
  /// Validation is strict: a missing or non-list `steps`, no steps
  /// at all, or any step without a non-empty title rejects the whole
  /// plan (the caller falls back to [parse], the text path). A
  /// one-step plan is accepted: a single action the model framed as
  /// a plan must run as a plan, never be shown to the user as raw
  /// JSON. Extra steps past [maxSteps] are dropped, like the text
  /// path. `id`, `doneWhen` and `toolHint` are optional. Never
  /// throws.
  ///
  /// A weak local model garbles plan syntax (live proof 2026-12-06:
  /// the Q2 uncensored model produced 'Plan reply did not parse' on
  /// a complete but malformed plan, and the cut-off retry never
  /// fired because the plan was not cut off). When the reply visibly
  /// tried to be a JSON plan, deterministic repair is attempted, in
  /// order, re-trying the decode after each step: (a) trailing
  /// commas, (b) single-quoted strings, (c) unquoted keys, (d)
  /// missing closing brackets, (e) steps as plain strings, (f) a
  /// missing or empty goal (accepted with a null goal, like the text
  /// path, which needs no goal — a goal is never invented). Repair
  /// only fixes syntax: it never invents steps, never invents or
  /// changes tool names, never alters a title, doneWhen or toolHint
  /// text. When repair still fails the result is null, exactly as
  /// before. Pure Dart, no prompt change, no extra model call.
  static AgentPlan? tryParseJson(String reply) {
    var text = reply.trim();
    if (text.startsWith('```')) {
      final end = text.indexOf('```', 3);
      if (end > 3) text = text.substring(3, end).trim();
      if (text.startsWith('json')) text = text.substring(4).trim();
    }
    final start = text.indexOf('{');
    if (start < 0) return null;
    final end = text.lastIndexOf('}');
    final candidate =
        end > start ? text.substring(start, end + 1) : text.substring(start);
    // The well-formed path first: strict, then the two relaxed
    // readings (plain-string steps, missing goal). A plan that
    // parses here never sees a repair.
    final plan = _decodeAny(candidate);
    if (plan != null) return plan;
    // Repair only runs on a visible JSON-plan attempt: a `steps`
    // key (double-quoted, single-quoted or bare). Anything else —
    // a tool call, plain text, garbage — returns null exactly as
    // before.
    if (!_looksLikeJsonPlan(candidate)) return null;
    var repaired = candidate;
    repaired = _fixCommaSlips(repaired);
    repaired = _removeTrailingCommas(repaired);
    final afterCommas = _decodeAny(repaired);
    if (afterCommas != null) return afterCommas;
    repaired = _singleToDoubleQuotes(repaired);
    final afterQuotes = _decodeAny(repaired);
    if (afterQuotes != null) return afterQuotes;
    repaired = _quoteUnquotedKeys(repaired);
    final afterKeys = _decodeAny(repaired);
    if (afterKeys != null) return afterKeys;
    // Missing closers need the full text, not the candidate cut at
    // the last `}`: cutting there can hide an incomplete step behind
    // a complete one. The balance scan refuses a step that is cut
    // off mid-object or mid-string, so only a complete steps array
    // gains its closers.
    final full = _singleToDoubleQuotes(
        _quoteUnquotedKeys(_removeTrailingCommas(text.substring(start))));
    final balanced = _balanceBrackets(full);
    if (balanced != null) {
      final afterBalance = _decodeAny(balanced);
      if (afterBalance != null) return afterBalance;
    }
    return null;
  }

  /// Decodes [jsonText] into a plan, or null when it is not a usable
  /// plan. [relaxed] allows the two repair readings: steps as plain
  /// strings (each string is a step title) and a missing or empty
  /// goal (the plan keeps a null goal, like the text path, which
  /// needs no goal). Strict mode keeps the original rules: a goal is
  /// required and every step must be a map with a title. Both modes
  /// reject a step map without a title, a non-string step other than
  /// a plain string, and an empty steps list. Never throws.
  static AgentPlan? _decodePlan(String jsonText, {bool relaxed = false}) {
    try {
      final decoded = jsonDecode(jsonText);
      if (decoded is! Map<String, dynamic>) return null;
      // Wrapped plan: {"plan": {...}} — unwrap one level.
      final wrapped = decoded['plan'];
      if (wrapped is Map<String, dynamic> &&
          !decoded.containsKey('steps')) {
        return _decodePlan(jsonEncode(wrapped), relaxed: relaxed);
      }
      // A tool call is never a plan: a top-level "tool" key means
      // the model called a tool, even when the call carries a
      // "steps" array of strings (a confused model echoing plan
      // fields into the call). Without this, the relaxed
      // plain-string-steps reading would adopt such a call as a plan
      // and the call would never execute.
      if (decoded.containsKey('tool')) return null;
      String? goal;
      final rawGoal =
          decoded['goal'] ?? decoded['objective'] ?? decoded['task'];
      if (rawGoal is String && rawGoal.trim().isNotEmpty) {
        goal = rawGoal.trim();
      } else if (!relaxed) {
        return null;
      }
      var rawSteps = decoded['steps'] ?? decoded['plan_steps'];
      // Steps as an object: {"1": "...", "2": {...}} — order by key.
      if (rawSteps is Map) {
        final keys = rawSteps.keys.map((k) => '$k').toList()
          ..sort((a, b) =>
              (int.tryParse(a) ?? 0).compareTo(int.tryParse(b) ?? 0));
        rawSteps = [for (final k in keys) rawSteps[k]];
      }
      if (rawSteps is! List || rawSteps.isEmpty) return null;
      final steps = <AgentPlanStep>[];
      for (final raw in rawSteps) {
        if (steps.length >= maxSteps) break;
        if (raw is String) {
          if (!relaxed) return null;
          if (raw.trim().isEmpty) return null;
          var stepText = raw.trim();
          if (stepText.length > maxStepChars) {
            stepText = '${stepText.substring(0, maxStepChars)}…';
          }
          steps.add(AgentPlanStep(stepText));
          continue;
        }
        if (raw is! Map) return null;
        final title = raw['title'] ??
            raw['step'] ??
            raw['action'] ??
            raw['description'] ??
            raw['text'] ??
            raw['name'];
        if (title is! String || title.trim().isEmpty) return null;
        var stepText = title.trim();
        if (stepText.length > maxStepChars) {
          stepText = '${stepText.substring(0, maxStepChars)}…';
        }
        final doneWhen = raw['doneWhen'] ?? raw['done_when'];
        final toolHint = raw['toolHint'] ?? raw['tool'] ?? raw['tool_hint'];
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
      return AgentPlan(steps, goal: goal);
    } catch (_) {
      return null;
    }
  }

  /// Strict decode first, then the relaxed readings. A plan that
  /// parses strictly is never re-read loosely.
  static AgentPlan? _decodeAny(String jsonText) =>
      _decodePlan(jsonText) ?? _decodePlan(jsonText, relaxed: true);

  /// True when [text] visibly tried to be a JSON plan: it holds a
  /// `steps` key — double-quoted, single-quoted or bare. The repair
  /// path only runs on such text; a tool call or plain prose never
  /// gets repaired.
  static bool _looksLikeJsonPlan(String text) =>
      RegExp(r'''["']?steps["']?\s*:''').hasMatch(text);

  /// Splits [text] into string literals and the JSON structure
  /// between them, applying [onPart] to each part: string parts
  /// arrive with their quote (`"` or `'`), structure parts with a
  /// null quote. A single quote only opens a string after `{`, `[`,
  /// `:` or `,` (or at the start), so an apostrophe in prose or
  /// inside a double-quoted string never starts one. Backslash
  /// escapes stay with their string. An unterminated string is
  /// returned as a string part; the decode decides it.
  static String _mapJsonParts(
    String text,
    String Function(String part, bool isString, String? quote) onPart,
  ) {
    final out = StringBuffer();
    final buf = StringBuffer();
    String? quote;
    var i = 0;
    void flush(bool isString) {
      if (buf.isEmpty) return;
      out.write(onPart(buf.toString(), isString, isString ? quote : null));
      buf.clear();
    }

    while (i < text.length) {
      final c = text[i];
      if (quote == null) {
        if (c == '"') {
          flush(false);
          quote = '"';
          buf.write(c);
          i++;
        } else if (c == "'" && _singleQuoteOpens(text, i)) {
          flush(false);
          quote = "'";
          buf.write(c);
          i++;
        } else {
          buf.write(c);
          i++;
        }
      } else {
        buf.write(c);
        if (c == '\\' && i + 1 < text.length) {
          buf.write(text[i + 1]);
          i += 2;
        } else if (c == quote) {
          i++;
          flush(true);
          quote = null;
        } else {
          i++;
        }
      }
    }
    flush(quote != null);
    return out.toString();
  }

  /// True when the `'` at [index] opens a single-quoted string:
  /// the previous non-whitespace character is `{`, `[`, `:` or
  /// `,`, or there is none (start of text). A `'` between letters
  /// is a contraction, not a delimiter.
  static bool _singleQuoteOpens(String text, int index) {
    for (var j = index - 1; j >= 0; j--) {
      final c = text[j];
      if (c == ' ' || c == '\n' || c == '\r' || c == '\t') continue;
      return c == '{' || c == '[' || c == ':' || c == ',';
    }
    return true;
  }

  /// Repair (a): drops commas directly before `}` or `]` — the
  /// trailing-comma slip. String-aware: a comma inside a title is
  /// never touched.
  static String _removeTrailingCommas(String text) => _mapJsonParts(
        text,
        (part, isString, _) => isString
            ? part
            : part.replaceAllMapped(
                RegExp(r',\s*([}\]])'), (m) => m[1]!),
      );

  /// Repair (a2): comma slips weak models make — doubled commas,
  /// a comma right after `[` or `{`, and a missing comma between
  /// two step objects (`}{`). String-aware via [_mapJsonParts]:
  /// commas inside a title are never touched.
  static String _fixCommaSlips(String text) => _mapJsonParts(
        text,
        (part, isString, _) => isString
            ? part
            : part
                .replaceAll(RegExp(r',\s*,'), ',')
                .replaceAllMapped(
                    RegExp(r'([\[{])\s*,'), (m) => m[1]!)
                .replaceAll(RegExp(r'}\s*{'), '},{'),
      );

  /// Repair (b): converts single-quoted strings to double-quoted
  /// ones. A `"` inside becomes `\"`, an escaped apostrophe `\'`
  /// becomes a plain `'`, and raw control characters are escaped —
  /// so the converted string is valid JSON. Double-quoted strings
  /// and structure pass through untouched, so an apostrophe inside
  /// an already double-quoted title is never touched. An
  /// unterminated single-quoted string is left alone; the decode
  /// rejects it.
  static String _singleToDoubleQuotes(String text) => _mapJsonParts(
        text,
        (part, isString, quote) {
          if (!isString || quote != "'") return part;
          if (part.length < 2 || !part.endsWith("'")) return part;
          final inner = part.substring(1, part.length - 1);
          final out = StringBuffer()..write('"');
          var i = 0;
          while (i < inner.length) {
            final c = inner[i];
            if (c == '\\' && i + 1 < inner.length) {
              final next = inner[i + 1];
              if (next == "'") {
                out.write("'");
              } else if (next == '"') {
                out.write('\\"');
              } else {
                out.write(c);
                out.write(next);
              }
              i += 2;
            } else if (c == '"') {
              out.write('\\"');
              i++;
            } else if (c == '\n') {
              out.write(r'\n');
              i++;
            } else if (c == '\r') {
              out.write(r'\r');
              i++;
            } else if (c == '\t') {
              out.write(r'\t');
              i++;
            } else {
              out.write(c);
              i++;
            }
          }
          out.write('"');
          return out.toString();
        },
      );

  /// Repair (c): quotes bare object keys (`{goal: "g"}` →
  /// `{"goal": "g"}`). String-aware: a `{word:` inside a title is
  /// never touched.
  static String _quoteUnquotedKeys(String text) => _mapJsonParts(
        text,
        (part, isString, _) => isString
            ? part
            : part.replaceAllMapped(
                RegExp(r'([\{,]\s*)([A-Za-z_][A-Za-z0-9_]*)\s*:'),
                (m) => '${m[1]}"${m[2]}":',
              ),
      );

  /// Repair (d): appends the closers needed to balance the JSON —
  /// a missing final `}` or `]}`. Only when the steps array itself
  /// is complete: the scan must end with just the root object open
  /// (its steps array already closed — trailing prose after the
  /// array is dropped) or with the root plus the steps array open
  /// and every step object closed. A step cut off mid-object or
  /// mid-string, a stray or mismatched closer, or an already
  /// balanced text returns null: that is a cut-off plan, and the
  /// caller's cut-off retry owns it.
  static String? _balanceBrackets(String text) {
    final stack = <String>[];
    var inString = false;
    var lastJsonEnd = 0;
    var stepsCloseEnd = 0;
    for (var i = 0; i < text.length; i++) {
      final c = text[i];
      if (inString) {
        if (c == '\\') {
          i++;
          continue;
        }
        if (c == '"') {
          inString = false;
          lastJsonEnd = i + 1;
        }
        continue;
      }
      if (c == '"') {
        inString = true;
        continue;
      }
      if (c == '{' || c == '[') {
        stack.add(c);
        lastJsonEnd = i + 1;
      } else if (c == '}' || c == ']') {
        if (stack.isEmpty) return null;
        final open = stack.removeLast();
        if ((c == '}' && open != '{') || (c == ']' && open != '[')) {
          return null;
        }
        if (c == ']' && stack.length == 1 && stack[0] == '{') {
          stepsCloseEnd = i + 1;
        }
        lastJsonEnd = i + 1;
      } else if (c == ',' || c == ':') {
        lastJsonEnd = i + 1;
      }
    }
    if (inString) return null;
    if (stack.isEmpty) return null;
    if (stack.length == 1 && stack[0] == '{') {
      if (stepsCloseEnd == 0) return null;
      return '${text.substring(0, stepsCloseEnd)}}';
    }
    if (stack.length == 2 && stack[0] == '{' && stack[1] == '[') {
      return '${text.substring(0, lastJsonEnd)}]}';
    }
    return null;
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
    // Never surface a raw JSON line (session/part ids from CLI tools,
    // JSON from a shell command) in the visible summary: prefer the
    // first plain line, else the human text inside the JSON.
    var first = lines.firstWhere(
      (l) => !l.startsWith('{') && !l.startsWith('['),
      orElse: () => '',
    );
    if (first.isEmpty) {
      for (final line in lines) {
        try {
          final decoded = jsonDecode(line);
          if (decoded is Map) {
            for (final key in ['result', 'text', 'message', 'content']) {
              final value = decoded[key];
              if (value is String && value.trim().isNotEmpty) {
                first = value.trim();
                break;
              }
            }
            final part = decoded['part'];
            if (first.isEmpty && part is Map && part['text'] is String) {
              first = (part['text'] as String).trim();
            }
          }
        } catch (_) {
          // Not JSON after all; fall through to the raw first line.
        }
        if (first.isNotEmpty) break;
      }
    }
    if (first.isEmpty) {
      first = lines.isEmpty ? result.trim() : 'Tool finished.';
    }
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
