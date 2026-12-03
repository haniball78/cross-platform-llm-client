import '../services/agent_plan.dart';

/// Phase 5 — task cards in the chat.
///
/// The agent loop saves plan/step progress as plain-text assistant
/// messages in deterministic formats ([AgentPlan.planLine],
/// [AgentPlan.doneLine]/[AgentPlan.failedLine], and the retry line).
/// This parser recognizes those whole messages and turns them into
/// card data, so [ChatBubble] can render them as cards instead of
/// raw text. Anything else returns null and renders exactly as
/// before — no new Hive fields, no model change.
///
/// Pure Dart — no Flutter — so it is unit-testable on its own, like
/// thought_parser.dart.
enum AgentCardKind { plan, stepDone, stepFailed, stepRetry }

class AgentCardData {
  final AgentCardKind kind;

  /// Plan card: the step texts in order.
  final List<String> steps;

  /// Step card: the 1-based step number and its text.
  final int? stepIndex;
  final String? stepText;

  const AgentCardData({
    required this.kind,
    this.steps = const [],
    this.stepIndex,
    this.stepText,
  });
}

/// Parses one whole assistant message into card data, or null when it
/// is not a plan/step line. Matching is strict — the whole trimmed
/// message must be the line(s), so a final answer that merely mentions
/// a step never becomes a card.
AgentCardData? parseAgentCard(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return null;

  final plan = _parsePlanCard(trimmed);
  if (plan != null) return plan;

  final done = RegExp(r'^(?:✓ )?Step (\d+) done: (.+)$').firstMatch(trimmed);
  if (done != null) {
    return AgentCardData(
      kind: AgentCardKind.stepDone,
      stepIndex: int.tryParse(done.group(1)!),
      stepText: done.group(2)!.trim(),
    );
  }
  final failed =
      RegExp(r'^(?:✗ )?Step (\d+) failed: (.+)$').firstMatch(trimmed);
  if (failed != null) {
    return AgentCardData(
      kind: AgentCardKind.stepFailed,
      stepIndex: int.tryParse(failed.group(1)!),
      stepText: failed.group(2)!.trim(),
    );
  }
  final retry =
      RegExp(r'^(?:↻ )?Step (\d+) failed — retrying once: (.+)$')
          .firstMatch(trimmed);
  if (retry != null) {
    return AgentCardData(
      kind: AgentCardKind.stepRetry,
      stepIndex: int.tryParse(retry.group(1)!),
      stepText: retry.group(2)!.trim(),
    );
  }
  return null;
}

AgentCardData? _parsePlanCard(String text) {
  // 'Plan (N step[s]):' then one numbered line per step — exactly
  // what AgentPlan.planLine() emits. The leading 📋 is optional:
  // older stored messages carry it, new ones are plain text (the
  // emoji was stripped because stored lines re-enter the model's
  // context — live proof 2026-12-03: a 🤖 token leaked into
  // generated prose after emoji tool lines).
  final lines = text.split('\n');
  final header = RegExp(r'^(?:📋 )?Plan \((\d+) steps?\)\s*:\s*$')
      .firstMatch(lines.first);
  if (header == null) return null;
  final count = int.tryParse(header.group(1)!);
  if (count == null || count < 1 || count > AgentPlan.maxSteps) return null;
  if (lines.length != count + 1) return null;
  final steps = <String>[];
  final numbered = RegExp(r'^\d+[.)]\s+(.+?)\s*$');
  for (var i = 1; i < lines.length; i++) {
    final match = numbered.firstMatch(lines[i]);
    if (match == null) return null;
    steps.add(match.group(1)!);
  }
  return AgentCardData(kind: AgentCardKind.plan, steps: steps);
}
