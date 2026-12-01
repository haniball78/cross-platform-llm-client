import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';

import '../models/task_run.dart';
import '../services/agent_events.dart';
import '../services/agent_plan.dart';
import '../services/agent_service.dart';

/// Agent Inspector (Phase 0): the hidden-by-default panel that shows
/// what the agent actually did in the current run — plan, tool calls,
/// results, verification, errors — without putting raw tool output in
/// the chat bubbles.
///
/// The chat itself is unchanged; this sheet only opens from the small
/// "Agent" button in the chat AppBar. It reads
/// [AgentService.agentEvents], the run's event log.

void showAgentInspector(BuildContext context) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: isDark ? const Color(0xFF1C1C1E) : Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => const AgentInspectorSheet(),
  );
}

class AgentInspectorSheet extends StatelessWidget {
  const AgentInspectorSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final agent = Get.isRegistered<AgentService>()
        ? Get.find<AgentService>()
        : null;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: Theme.of(context).hintColor.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(
                child: Text(
                  'Agent activity',
                  style: GoogleFonts.inter(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.3,
                    color: isDark ? Colors.white : Colors.black,
                  ),
                ),
              ),
              if (agent != null)
                TextButton(
                  onPressed: agent.clearAgentEvents,
                  child: const Text('Clear'),
                ),
            ]),
            const SizedBox(height: 4),
            if (agent == null)
              _emptyLine(context, 'Agent service is not available.')
            else
              Obx(() {
                final events = agent.agentEvents.toList();
                if (events.isEmpty) {
                  return _emptyLine(context,
                      'No agent activity yet — send a message with phone tools on.');
                }
                return Flexible(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Phase 5: the current plan (goal + per-step
                      // status), above the task run and the timeline.
                      _planSection(context, agent),
                      // Phase 3: the active task run and its step
                      // traces, above the event timeline.
                      _taskRunSection(context, agent),
                      _summaryRow(context, agent, events),
                      // Phase 5: failures only, and only when there
                      // are any.
                      _errorsSection(context, events),
                      // Phase 6: on-demand cloud check of the last
                      // run's final answer — only when a cloud key
                      // exists and the run produced an answer.
                      _cloudCheckSection(context, agent),
                      const SizedBox(height: 10),
                      Flexible(
                        child: ListView.builder(
                          shrinkWrap: true,
                          reverse: true,
                          itemCount: events.length,
                          itemBuilder: (_, i) {
                            // Newest first: the list is oldest-first.
                            final event =
                                events[events.length - 1 - i];
                            final row = _eventRow(context, event, isDark);
                            // Phase 5: a verification outcome belongs
                            // to its tool call — indent it under the
                            // tool row so the outcome reads per step.
                            if (event.kind == AgentEventKind.verify) {
                              return Padding(
                                padding:
                                    const EdgeInsets.only(left: 24),
                                child: row,
                              );
                            }
                            return row;
                          },
                        ),
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }

  Widget _emptyLine(BuildContext context, String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Text(
          text,
          style: GoogleFonts.inter(
            fontSize: 13.5,
            color: Theme.of(context).hintColor,
          ),
        ),
      );

  /// Phase 5: the plan the loop is currently working through — goal
  /// plus one row per step with its status and, where available, the
  /// step's result summary or verification reason. Empty when no plan
  /// is active (plain chat, or the run is over).
  Widget _planSection(BuildContext context, AgentService agent) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Obx(() {
      // Steps mutate in place; the version counter is the refresh
      // signal for those changes.
      agent.activePlanVersion.value;
      final plan = agent.activePlan.value;
      if (plan == null) return const SizedBox.shrink();
      final events = agent.agentEvents.toList();
      final done =
          plan.steps.where((s) => s.status == AgentPlanStepStatus.done).length;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.list_alt_rounded,
                size: 16, color: Color(0xFFAF52DE)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                plan.goal ?? 'Current plan',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: dark ? Colors.white : Colors.black,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$done/${plan.steps.length} done',
              style: GoogleFonts.inter(
                fontSize: 11.5,
                color: Theme.of(context).hintColor,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ]),
          const SizedBox(height: 6),
          for (var i = 0; i < plan.steps.length; i++)
            _planStepRow(context, plan.steps[i], i, events),
          const SizedBox(height: 10),
        ],
      );
    });
  }

  Widget _planStepRow(BuildContext context, AgentPlanStep step, int index,
      List<AgentEvent> events) {
    final (icon, color) = switch (step.status) {
      AgentPlanStepStatus.done => (
          Icons.check_circle_rounded,
          const Color(0xFF34C759),
        ),
      AgentPlanStepStatus.doing => (
          Icons.refresh_rounded,
          const Color(0xFF0A84FF),
        ),
      AgentPlanStepStatus.failed => (
          Icons.cancel_rounded,
          const Color(0xFFFF3B30),
        ),
      AgentPlanStepStatus.pending => (
          Icons.radio_button_unchecked_rounded,
          Theme.of(context).hintColor,
        ),
    };
    // The verification reason for this step, from its latest verify
    // event; the step's own result summary is the fallback.
    final verify = AgentEventLog.latestVerifyFor(events, index + 1);
    final reason = verify?.details?.isNotEmpty == true
        ? verify!.details
        : step.summary;
    return Padding(
      padding: const EdgeInsets.only(left: 24, top: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(icon, size: 14, color: color),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${index + 1}. ${step.text}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(
                    fontSize: 12.5,
                    color: darkText(context),
                  ),
                ),
              ),
            ],
          ),
          if (reason != null && reason.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 20, top: 1),
              child: Text(
                reason,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(
                  fontSize: 11.5,
                  color: Theme.of(context).hintColor,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Color darkText(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? Colors.white
          : Colors.black;

  /// Phase 5: failures only — failed tool calls plus error-kind
  /// events, with their reasons. Hidden entirely when nothing failed.
  Widget _errorsSection(BuildContext context, List<AgentEvent> events) {
    final failures = AgentEventLog.failuresOf(events);
    if (failures.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 10),
        Text(
          'Errors (${failures.length})',
          style: GoogleFonts.inter(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: const Color(0xFFFF3B30),
          ),
        ),
        const SizedBox(height: 4),
        for (final failure in failures)
          Padding(
            padding: const EdgeInsets.only(left: 24, top: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  failure.text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(
                    fontSize: 12.5,
                    color: darkText(context),
                  ),
                ),
                if (failure.details != null && failure.details!.isNotEmpty)
                  Text(
                    failure.details!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                      fontSize: 11.5,
                      color: Theme.of(context).hintColor,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  /// Phase 6: on-demand cloud check of the last run's final answer.
  /// Shown only when a cloud provider key is saved AND the run
  /// produced a final answer. Never auto-runs; the result is a note
  /// here only, never appended to the chat.
  Widget _cloudCheckSection(BuildContext context, AgentService agent) {
    return Obx(() {
      final finalText = agent.lastRunFinalText.value;
      if (!agent.hasCloudProvider ||
          finalText == null ||
          finalText.isEmpty) {
        return const SizedBox.shrink();
      }
      final busy = agent.cloudCheckBusy.value;
      final result = agent.cloudCheckResult.value;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 10),
          Row(children: [
            TextButton.icon(
              onPressed:
                  busy ? null : () => agent.runCloudCheck('verify'),
              icon: const Icon(Icons.verified_outlined, size: 16),
              label: const Text('Verify with cloud'),
            ),
            const SizedBox(width: 8),
            TextButton.icon(
              onPressed:
                  busy ? null : () => agent.runCloudCheck('summarise'),
              icon: const Icon(Icons.summarize_outlined, size: 16),
              label: const Text('Summarise'),
            ),
            if (busy) ...[
              const SizedBox(width: 8),
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ],
          ]),
          if (result != null && result.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 12, top: 2),
              child: Text(
                result,
                maxLines: 6,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(
                  fontSize: 12.5,
                  color: darkText(context),
                ),
              ),
            ),
        ],
      );
    });
  }

  /// Phase 3: the active task run (goal, mode, status) and its step
  /// traces. Empty when this run is plain chat (no TaskRun).
  Widget _taskRunSection(BuildContext context, AgentService agent) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Obx(() {
      final run = agent.activeTaskRun.value;
      if (run == null) return const SizedBox.shrink();
      final steps = agent.taskRunSteps.toList();
      final statusColor = switch (run.status) {
        TaskRunStatus.done => const Color(0xFF34C759),
        TaskRunStatus.failed => const Color(0xFFFF3B30),
        TaskRunStatus.stopped => Theme.of(context).hintColor,
        TaskRunStatus.running => const Color(0xFF0A84FF),
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.task_alt_rounded, size: 16, color: statusColor),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                run.goal,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: dark ? Colors.white : Colors.black,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${run.mode.label} · ${run.status.label}',
              style: GoogleFonts.inter(
                fontSize: 11.5,
                color: statusColor,
              ),
            ),
          ]),
          if (steps.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (final step in steps)
              Padding(
                padding: const EdgeInsets.only(left: 24, top: 2),
                child: Text(
                  '${step.stepIndex + 1}. ${step.intent}'
                  '${step.tool.isNotEmpty ? ' — ${step.tool}' : ''}'
                  ' (${step.status.label}'
                  '${step.retryCount > 0 ? ', retried' : ''})',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    color: Theme.of(context).hintColor,
                  ),
                ),
              ),
          ],
          const SizedBox(height: 10),
        ],
      );
    });
  }

  /// Run summary: tool calls, failures, context estimate, total time.
  Widget _summaryRow(
    BuildContext context,
    AgentService agent,
    List<AgentEvent> events,
  ) {
    final calls = events
        .where((e) => e.kind == AgentEventKind.tool && e.failed == null)
        .length;
    final failures = events.where((e) => e.failed == true).length;
    final totalMs = events.fold<int>(0, (s, e) => s + (e.durationMs ?? 0));
    final totalSecs = (totalMs / 1000).toStringAsFixed(1);
    final tokens = agent.lastContextEstimateTokens.value;
    final turns = agent.lastContextTurns.value;
    final parts = <String>[
      '$calls tool call${calls == 1 ? '' : 's'}',
      if (failures > 0) '$failures failed',
      if (tokens > 0) '~$tokens tokens · $turns turns',
      '${totalSecs}s in tools',
    ];
    return Text(
      parts.join('  ·  '),
      style: GoogleFonts.inter(
        fontSize: 12.5,
        color: Theme.of(context).hintColor,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }

  Widget _eventRow(BuildContext context, AgentEvent event, bool isDark) {
    final icon = _kindIcon(event);
    final color = _kindColor(event, context);
    final time =
        '${event.timestamp.hour.toString().padLeft(2, '0')}:${event.timestamp.minute.toString().padLeft(2, '0')}:${event.timestamp.second.toString().padLeft(2, '0')}';
    final textColor = isDark ? Colors.white : Colors.black;
    final details = event.details;
    final title = Row(children: [
      Icon(icon, size: 16, color: color),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          event.text,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.inter(fontSize: 13.5, color: textColor),
        ),
      ),
      const SizedBox(width: 8),
      Text(
        time,
        style: GoogleFonts.inter(
          fontSize: 11.5,
          color: Theme.of(context).hintColor,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    ]);
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: details == null || details.isEmpty
          ? title
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                title,
                Padding(
                  padding: const EdgeInsets.only(left: 24, top: 2),
                  child: Text(
                    details,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                      fontSize: 12,
                      color: Theme.of(context).hintColor,
                    ),
                  ),
                ),
              ],
            ),
    );
    if (event.round != null) {
      return Tooltip(
        message: 'Round ${event.round}'
            '${event.tool != null ? ' · ${event.tool}' : ''}'
            '${event.durationMs != null ? ' · ${event.durationMs}ms' : ''}',
        child: row,
      );
    }
    return row;
  }

  IconData _kindIcon(AgentEvent event) {
    if (event.kind == AgentEventKind.tool && event.failed == true) {
      return Icons.close_rounded;
    }
    if (event.kind == AgentEventKind.tool && event.failed == false) {
      return Icons.check_rounded;
    }
    switch (event.kind) {
      case AgentEventKind.plan:
        return Icons.list_alt_rounded;
      case AgentEventKind.tool:
        return Icons.terminal_rounded;
      case AgentEventKind.verify:
        return Icons.verified_outlined;
      case AgentEventKind.error:
        return Icons.error_outline_rounded;
      case AgentEventKind.note:
        return Icons.info_outline_rounded;
    }
  }

  Color _kindColor(AgentEvent event, BuildContext context) {
    if (event.failed == true) return const Color(0xFFFF3B30);
    switch (event.kind) {
      case AgentEventKind.plan:
        return const Color(0xFFAF52DE);
      case AgentEventKind.tool:
        return event.failed == false
            ? const Color(0xFF34C759)
            : const Color(0xFF0A84FF);
      case AgentEventKind.verify:
        return const Color(0xFF34C759);
      case AgentEventKind.error:
        return const Color(0xFFFF3B30);
      case AgentEventKind.note:
        return Theme.of(context).hintColor;
    }
  }
}
