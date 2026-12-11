import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../models/task_run.dart';

/// Compact in-chat card for the current task run (Phase 5).
///
/// Shows the goal, each step's status, and progress (done/total).
/// When the run is no longer running it collapses to a single summary
/// line so the chat stays readable.
class TaskRunCard extends StatelessWidget {
  final TaskRun run;
  final List<StepTrace> steps;

  const TaskRunCard({
    super.key,
    required this.run,
    required this.steps,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isRunning = run.status == TaskRunStatus.running;
    if (!isRunning) {
      return _collapsed(context, isDark);
    }
    return _expanded(context, isDark);
  }

  Widget _collapsed(BuildContext context, bool isDark) {
    final (icon, color, label) = _statusStyle(context, run.status);
    final total = steps.length;
    final done = steps.where((s) => s.status == StepTraceStatus.done).length;
    final progress = total > 0 ? ' · $done/$total' : '';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : Colors.black.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.10)
                : Colors.black.withValues(alpha: 0.08),
          ),
        ),
        child: Row(
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${run.goal} — $label$progress',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.70)
                      : Colors.black.withValues(alpha: 0.65),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _expanded(BuildContext context, bool isDark) {
    final total = steps.length;
    final done = steps.where((s) => s.status == StepTraceStatus.done).length;
    const statusColor = Color(0xFF3FA37A);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : Colors.black.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: statusColor.withValues(alpha: 0.35),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor:
                        AlwaysStoppedAnimation<Color>(Color(0xFF3FA37A)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    run.goal,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: isDark ? Colors.white : Colors.black,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '$done/$total',
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: statusColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            if (steps.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (int i = 0; i < steps.length; i++)
                _stepRow(context, isDark, steps[i], i),
            ],
          ],
        ),
      ),
    );
  }

  Widget _stepRow(
      BuildContext context, bool isDark, StepTrace step, int index) {
    final (icon, color) = switch (step.status) {
      StepTraceStatus.done => (
          Icons.check_circle_rounded,
          const Color(0xFF34C759),
        ),
      StepTraceStatus.doing => (
          Icons.radio_button_checked_rounded,
          const Color(0xFF3FA37A),
        ),
      StepTraceStatus.failed => (
          Icons.error_rounded,
          const Color(0xFFFF3B30),
        ),
      StepTraceStatus.pending => (
          Icons.radio_button_unchecked_rounded,
          Theme.of(context).hintColor,
        ),
    };
    final label = step.intent.isNotEmpty ? step.intent : 'Step ${index + 1}';
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 14, color: color),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.inter(
                fontSize: 12,
                color: step.status == StepTraceStatus.pending
                    ? Theme.of(context).hintColor
                    : (isDark
                        ? Colors.white.withValues(alpha: 0.85)
                        : Colors.black.withValues(alpha: 0.80)),
                fontWeight: step.status == StepTraceStatus.doing
                    ? FontWeight.w600
                    : FontWeight.w400,
              ),
            ),
          ),
        ],
      ),
    );
  }

  static (IconData, Color, String) _statusStyle(
      BuildContext context, TaskRunStatus status) {
    return switch (status) {
      TaskRunStatus.done => (
          Icons.check_circle_rounded,
          const Color(0xFF34C759),
          'Done',
        ),
      TaskRunStatus.failed => (
          Icons.error_rounded,
          const Color(0xFFFF3B30),
          'Failed',
        ),
      TaskRunStatus.stopped => (
          Icons.stop_circle_rounded,
          Theme.of(context).hintColor,
          'Stopped',
        ),
      TaskRunStatus.running => (
          Icons.radio_button_checked_rounded,
          const Color(0xFF3FA37A),
          'Running',
        ),
    };
  }
}
