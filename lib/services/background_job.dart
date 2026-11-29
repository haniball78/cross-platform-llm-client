/// Background agent jobs: guest shell commands that keep running while
/// the app is backgrounded. Pure-Dart model (no Flutter imports) so
/// the state machine can be unit-tested.
library;

class BackgroundJob {
  /// Max output tail kept per job.
  static const int maxOutputChars = 4000;

  /// Max jobs kept in Hive; oldest finished jobs drop off first.
  static const int maxStoredJobs = 50;

  static const String queued = 'queued';
  static const String running = 'running';
  static const String done = 'done';
  static const String failed = 'failed';

  final String id;
  final String command;
  final String status;
  final int? exitCode;
  final String outputTail;
  final int? startedAtMs;
  final int? finishedAtMs;

  const BackgroundJob({
    required this.id,
    required this.command,
    required this.status,
    this.exitCode,
    this.outputTail = '',
    this.startedAtMs,
    this.finishedAtMs,
  });

  BackgroundJob copyWith({
    String? status,
    int? exitCode,
    String? outputTail,
    int? startedAtMs,
    int? finishedAtMs,
  }) {
    return BackgroundJob(
      id: id,
      command: command,
      status: status ?? this.status,
      exitCode: exitCode ?? this.exitCode,
      outputTail: outputTail ?? this.outputTail,
      startedAtMs: startedAtMs ?? this.startedAtMs,
      finishedAtMs: finishedAtMs ?? this.finishedAtMs,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'command': command,
        'status': status,
        'exitCode': exitCode,
        'outputTail': outputTail,
        'startedAtMs': startedAtMs,
        'finishedAtMs': finishedAtMs,
      };

  factory BackgroundJob.fromMap(Map<dynamic, dynamic> map) {
    return BackgroundJob(
      id: '${map['id'] ?? ''}',
      command: '${map['command'] ?? ''}',
      status: '${map['status'] ?? failed}',
      exitCode: (map['exitCode'] as num?)?.toInt(),
      outputTail: '${map['outputTail'] ?? ''}',
      startedAtMs: (map['startedAtMs'] as num?)?.toInt(),
      finishedAtMs: (map['finishedAtMs'] as num?)?.toInt(),
    );
  }

  bool get isQueued => status == queued;
  bool get isRunning => status == running;
  bool get isFinished => status == done || status == failed;

  String get statusLabel => switch (status) {
        queued => 'Queued',
        running => 'Running',
        done => 'Done',
        _ => 'Failed',
      };

  /// The only legal status moves. Cancel is queued/running → failed.
  static bool canTransition(String from, String to) {
    switch (from) {
      case queued:
        return to == running || to == failed;
      case running:
        return to == done || to == failed;
      default:
        return false;
    }
  }

  /// Keeps only the last [maxOutputChars] chars of command output.
  static String truncateTail(String text) {
    if (text.length <= maxOutputChars) return text;
    return text.substring(text.length - maxOutputChars);
  }

  /// Drops finished jobs past the cap, keeping queued/running ones.
  static List<BackgroundJob> prune(List<BackgroundJob> jobs) {
    if (jobs.length <= maxStoredJobs) return jobs;
    final keep = List<BackgroundJob>.from(jobs);
    var over = keep.length - maxStoredJobs;
    for (var i = 0; i < keep.length && over > 0; i++) {
      if (keep[i].isFinished) {
        keep.removeAt(i);
        i--;
        over--;
      }
    }
    while (keep.length > maxStoredJobs) {
      keep.removeAt(0);
    }
    return keep;
  }
}
