/// Task runs (Phase 3): one tracked unit of agent work.
///
/// A TaskRun is created only for task / background intents — plain
/// chat never creates one. Each plan step the loop works through gets
/// a StepTrace, so the Inspector can show the run's goal, its steps,
/// and what each step did, without re-reading the event log.
///
/// Pure Dart — no Flutter, no GetX, no Hive — so it is unit-testable
/// on its own, like agent_plan.dart. Persistence is plain maps in
/// HiveService (key `task_run_<id>` in the settings box).
library;

/// How the run started: the Intent Router's verdict. 'agent' is the
/// plan's generic mode, kept for runs the loop itself promotes to a
/// task (e.g. a plan emerging mid-run); the router produces
/// chat / task / tool / background.
enum TaskRunMode { chat, task, tool, background, agent }

extension TaskRunModeLabel on TaskRunMode {
  String get label => name;

  static TaskRunMode fromName(String? name) {
    for (final v in TaskRunMode.values) {
      if (v.name == name) return v;
    }
    return TaskRunMode.task;
  }
}

enum TaskRunStatus { running, done, failed, stopped }

extension TaskRunStatusLabel on TaskRunStatus {
  String get label => name;

  static TaskRunStatus fromName(String? name) {
    for (final v in TaskRunStatus.values) {
      if (v.name == name) return v;
    }
    return TaskRunStatus.running;
  }
}

/// One tracked agent run.
class TaskRun {
  final String id;
  final String sessionId;

  /// The user's request, truncated to one line.
  final String goal;

  final TaskRunStatus status;
  final TaskRunMode mode;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// Step traces, in plan order.
  final List<StepTrace> steps;

  TaskRun({
    required this.id,
    required this.sessionId,
    required this.goal,
    this.status = TaskRunStatus.running,
    this.mode = TaskRunMode.task,
    DateTime? createdAt,
    DateTime? updatedAt,
    this.steps = const [],
  })  : createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  TaskRun copyWith({
    String? goal,
    TaskRunStatus? status,
    TaskRunMode? mode,
    DateTime? updatedAt,
    List<StepTrace>? steps,
  }) =>
      TaskRun(
        id: id,
        sessionId: sessionId,
        goal: goal ?? this.goal,
        status: status ?? this.status,
        mode: mode ?? this.mode,
        createdAt: createdAt,
        updatedAt: updatedAt ?? DateTime.now(),
        steps: steps ?? this.steps,
      );

  Map<String, dynamic> toMap() => {
        'id': id,
        'sessionId': sessionId,
        'goal': goal,
        'status': status.name,
        'mode': mode.name,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'steps': steps.map((s) => s.toMap()).toList(),
      };

  factory TaskRun.fromMap(Map<dynamic, dynamic> map) {
    return TaskRun(
      id: '${map['id'] ?? ''}',
      sessionId: '${map['sessionId'] ?? ''}',
      goal: '${map['goal'] ?? ''}',
      status: TaskRunStatusLabel.fromName(map['status'] as String?),
      mode: TaskRunModeLabel.fromName(map['mode'] as String?),
      createdAt:
          DateTime.tryParse('${map['createdAt'] ?? ''}') ?? DateTime.now(),
      updatedAt:
          DateTime.tryParse('${map['updatedAt'] ?? ''}') ?? DateTime.now(),
      steps: (map['steps'] as List?)
              ?.whereType<Map>()
              .map(StepTrace.fromMap)
              .toList() ??
          const [],
    );
  }
}

enum StepTraceStatus { pending, doing, done, failed }

extension StepTraceStatusLabel on StepTraceStatus {
  String get label => name;

  static StepTraceStatus fromName(String? name) {
    for (final v in StepTraceStatus.values) {
      if (v.name == name) return v;
    }
    return StepTraceStatus.pending;
  }
}

/// One plan step's trace: what was tried, with what, and how it ended.
class StepTrace {
  final String taskRunId;

  /// 0-based index in the plan.
  final int stepIndex;

  /// The step's goal in plain words.
  final String intent;

  /// The tool that ran for this step ('' before the first attempt).
  final String tool;

  /// One-line description of the call's arguments.
  final String argsSummary;

  /// One-line summary of the result.
  final String resultSummary;

  final StepTraceStatus status;

  /// How long the tool call took, in milliseconds.
  final int durationMs;

  /// Corrective retries used for this step (0 or 1).
  final int retryCount;

  const StepTrace({
    required this.taskRunId,
    required this.stepIndex,
    required this.intent,
    this.tool = '',
    this.argsSummary = '',
    this.resultSummary = '',
    this.status = StepTraceStatus.pending,
    this.durationMs = 0,
    this.retryCount = 0,
  });

  StepTrace copyWith({
    String? tool,
    String? argsSummary,
    String? resultSummary,
    StepTraceStatus? status,
    int? durationMs,
    int? retryCount,
  }) =>
      StepTrace(
        taskRunId: taskRunId,
        stepIndex: stepIndex,
        intent: intent,
        tool: tool ?? this.tool,
        argsSummary: argsSummary ?? this.argsSummary,
        resultSummary: resultSummary ?? this.resultSummary,
        status: status ?? this.status,
        durationMs: durationMs ?? this.durationMs,
        retryCount: retryCount ?? this.retryCount,
      );

  Map<String, dynamic> toMap() => {
        'taskRunId': taskRunId,
        'stepIndex': stepIndex,
        'intent': intent,
        'tool': tool,
        'argsSummary': argsSummary,
        'resultSummary': resultSummary,
        'status': status.name,
        'durationMs': durationMs,
        'retryCount': retryCount,
      };

  factory StepTrace.fromMap(Map<dynamic, dynamic> map) {
    return StepTrace(
      taskRunId: '${map['taskRunId'] ?? ''}',
      stepIndex: (map['stepIndex'] as num?)?.toInt() ?? 0,
      intent: '${map['intent'] ?? ''}',
      tool: '${map['tool'] ?? ''}',
      argsSummary: '${map['argsSummary'] ?? ''}',
      resultSummary: '${map['resultSummary'] ?? ''}',
      status: StepTraceStatusLabel.fromName(map['status'] as String?),
      durationMs: (map['durationMs'] as num?)?.toInt() ?? 0,
      retryCount: (map['retryCount'] as num?)?.toInt() ?? 0,
    );
  }
}
