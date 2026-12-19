/// Pure command unit (Joyride-style, phase 4), extracted from
/// agent_service.dart's execution path.
///
/// Every tool act becomes an [AgentCommand]: numbered, stamped with
/// the screen generation it was decided on, bounded by a timeout,
/// and carrying an idempotency key. A pure [CommandValidator]
/// decides allow / forbid / approval before anything runs; a single
/// serial [CommandExecutor] runs commands one at a time (never in
/// parallel), applies the strict per-failure retry policy, and
/// leaves a receipt for every attempt. [RecoveryLog] records what
/// started and what finished so a restart can resume honestly —
/// dangerous acts are never repeated.
library;

import 'dart:async';
import 'dart:convert';

import 'agent_protocol.dart';
import 'phone_bot_safety.dart';

/// One numbered act. Immutable; [args] is a defensive copy.
class AgentCommand {
  final int number;
  final String tool;
  final Map<String, dynamic> args;

  /// Screen generation the decision was based on (null when the act
  /// does not read the screen).
  final int? generation;
  final Duration timeout;
  final String idempotencyKey;

  /// Dangerous = send/pay/buy/delete class or destructive shell.
  /// Dangerous commands are never retried and never replayed after
  /// a restart, whatever the failure kind.
  final bool dangerous;

  const AgentCommand({
    required this.number,
    required this.tool,
    required this.args,
    required this.generation,
    required this.timeout,
    required this.idempotencyKey,
    required this.dangerous,
  });

  Map<String, dynamic> toCall() => {'tool': tool, ...args};

  @override
  String toString() => 'cmd#$number $tool key=$idempotencyKey';
}

/// Tools whose repeat with identical args on the same screen
/// generation is the same act, not a new one — these dedupe by
/// idempotency key. Everything else (shell, reads of files, search)
/// may legitimately repeat, so its key includes the number.
const idempotentActTools = <String>{
  'tap',
  'clickText',
  'findAndTap',
  'typeText',
  'swipe',
  'scroll',
  'back',
  'home',
  'recents',
  'browserClick',
  'browserType',
  'prepareMessage',
};

/// Read-only tools a recovery resume may safely re-run.
const readOnlyTools = <String>{
  'dumpScreen',
  'visionScreen',
  'browserRead',
  'listTools',
  'now',
  'wirelessStatus',
  'guestRead',
  'guestList',
  'webSearch',
  'webFetch',
};

String _canonical(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((k) => '$k').toList()..sort();
    return '{${keys.map((k) => '$k:${_canonical(value[k])}').join(',')}}';
  }
  if (value is List) return '[${value.map(_canonical).join(',')}]';
  return '$value';
}

/// FNV-1a 32-bit, hex. Deterministic across runs — the same act
/// always gets the same key, which is the whole point.
String fnvKey(String input) {
  var hash = 0x811c9dc5;
  for (final byte in utf8.encode(input)) {
    hash ^= byte;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

/// Numbers commands monotonically for one run and stamps them.
class CommandSequencer {
  int _next = 1;
  int get issued => _next - 1;

  AgentCommand next(
    Map<String, dynamic> call, {
    int? generation,
    required Duration timeout,
    bool dangerous = false,
  }) {
    final tool = '${call['tool'] ?? call['action'] ?? ''}';
    final args = Map<String, dynamic>.from(call)
      ..remove('tool')
      ..remove('action');
    final number = _next++;
    final base = '$tool|${_canonical(args)}|gen=${generation ?? '-'}';
    final key = idempotentActTools.contains(tool)
        ? fnvKey(base)
        : fnvKey('$base|#$number');
    return AgentCommand(
      number: number,
      tool: tool,
      args: Map.unmodifiable(args),
      generation: generation,
      timeout: timeout,
      idempotencyKey: key,
      dangerous: dangerous,
    );
  }
}

enum VerdictKind { allow, forbid, approval }

class CommandVerdict {
  final VerdictKind kind;
  final String reason;
  const CommandVerdict(this.kind, this.reason);
  bool get allowed => kind == VerdictKind.allow;
}

/// Context the pure validator judges against. The engine gathers
/// it (foreground window, retained dump); the validator itself
/// touches no channel, no clock, no state.
class ValidationContext {
  final String? foregroundPackage;
  final String? foregroundClass;
  final String retainedDump;
  final bool sessionStopped;
  final bool approvedDestructive;

  const ValidationContext({
    this.foregroundPackage,
    this.foregroundClass,
    this.retainedDump = '',
    this.sessionStopped = false,
    this.approvedDestructive = false,
  });
}

/// Pure allow / forbid / approval decision, mirroring the gates
/// executeTool enforces (which stay authoritative). Forbidden
/// windows, password typing, and a user-stopped session forbid;
/// dangerous labels and destructive shell wait for approval.
class CommandValidator {
  const CommandValidator();

  CommandVerdict validate(AgentCommand cmd, ValidationContext ctx) {
    if (ctx.sessionStopped) {
      return const CommandVerdict(
          VerdictKind.forbid, 'user stopped the control session');
    }
    if (PhoneBotSafety.tapTools.contains(cmd.tool) &&
        isForbiddenWindow(
          packageName: ctx.foregroundPackage,
          className: ctx.foregroundClass,
        )) {
      return CommandVerdict(
          VerdictKind.forbid, 'forbidden window (${ctx.foregroundPackage})');
    }
    if (cmd.tool == 'typeText' && focusedFieldIsPassword(ctx.retainedDump)) {
      return const CommandVerdict(
          VerdictKind.forbid, 'focused field is a password field');
    }
    if (!ctx.approvedDestructive && isDangerous(cmd)) {
      return const CommandVerdict(
          VerdictKind.approval, 'dangerous act waits for the user yes');
    }
    return const CommandVerdict(VerdictKind.allow, 'allowed');
  }

  /// Send/pay/buy/delete class, from the command alone.
  static bool isDangerous(AgentCommand cmd) =>
      dangerousCall(cmd.tool, cmd.args);

  static bool dangerousCall(String tool, Map<String, dynamic> args) {
    if (tool == 'wirelessShell') {
      return PhoneBotSafety.isDestructiveShellCommand(
          '${args['command'] ?? ''}');
    }
    if (tool == 'clickText' || tool == 'findAndTap' || tool == 'browserClick') {
      return PhoneBotSafety.isDangerousClickLabel('${args['text'] ?? ''}');
    }
    if (tool == 'browserType' && args['submit'] == true) {
      return PhoneBotSafety.isDangerousClickLabel('${args['field'] ?? ''}');
    }
    if (tool == 'tap' && args['_dangerousLabel'] != null) return true;
    return false;
  }
}

enum FailureKind {
  none,
  timeout,
  stale,
  forbidden,
  approval,
  userStopped,
  serviceDeath,
  transient,
  permanent,
}

/// Classifies a tool result string. Order matters: the specific
/// safety outcomes first, generic failure last.
FailureKind classifyFailure(String result) {
  final r = result.toLowerCase();
  if (r.contains('receipt: succeeded')) return FailureKind.none;
  if (r.contains('user stopped the control session')) {
    return FailureKind.userStopped;
  }
  if (r.contains('forbidden window')) return FailureKind.forbidden;
  if (r.contains('stale screen')) return FailureKind.stale;
  if (r.contains('accessibility service died') ||
      r.contains('accessibility service is not running')) {
    return FailureKind.serviceDeath;
  }
  if (r.contains(PhoneBotSafety.pendingConfirmationPrefix.toLowerCase())) {
    return FailureKind.approval;
  }
  if (r.contains('timed out')) return FailureKind.timeout;
  final failed = r.contains('failed') ||
      r.contains('error') ||
      r.contains('receipt: failed') ||
      r.contains('receipt: skipped');
  if (!failed) return FailureKind.none;
  // Transient: the world hiccuped, a bounded retry may land.
  if (r.contains('gesture refused') ||
      r.contains('not found') ||
      r.contains('no field') ||
      r.contains('connection') ||
      r.contains('temporarily')) {
    return FailureKind.transient;
  }
  return FailureKind.permanent;
}

/// Strict retry limits per failure kind. Safety outcomes never
/// retry; dangerous commands never retry at all; transient gets
/// exactly one extra attempt, timeout none (the act may have
/// landed unseen — re-read instead of re-acting).
class RetryPolicy {
  const RetryPolicy();

  int maxAttempts(FailureKind kind, {required bool dangerous}) {
    if (dangerous) return 1;
    return switch (kind) {
      FailureKind.transient => 2,
      _ => 1,
    };
  }

  bool mayRetry(FailureKind kind,
          {required bool dangerous, required int attemptsSoFar}) =>
      attemptsSoFar < maxAttempts(kind, dangerous: dangerous);
}

class CommandReceipt {
  final int number;
  final String tool;
  final String idempotencyKey;
  final int attempt;
  final ReceiptStatus status;
  final FailureKind failure;
  final String result;

  const CommandReceipt({
    required this.number,
    required this.tool,
    required this.idempotencyKey,
    required this.attempt,
    required this.status,
    required this.failure,
    required this.result,
  });

  String get line => 'cmd#$number $tool attempt $attempt: ${status.name}'
      '${failure == FailureKind.none ? '' : ' (${failure.name})'}';
}

/// The single executor: commands run serially through one queue —
/// two acts never race the same screen. Idempotent acts replay
/// their cached receipt instead of acting twice. Every attempt
/// leaves a receipt; retries follow [RetryPolicy] only.
class CommandExecutor {
  final RetryPolicy retryPolicy;
  final List<CommandReceipt> receipts = [];
  final Map<String, CommandReceipt> _byKey = {};
  Future<void> _queue = Future.value();

  CommandExecutor({this.retryPolicy = const RetryPolicy()});

  Future<CommandReceipt> run(
    AgentCommand cmd,
    Future<String> Function(AgentCommand cmd) execute,
  ) {
    final completer = Completer<CommandReceipt>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await _runNow(cmd, execute));
      } catch (e) {
        completer.completeError(e);
      }
    });
    return completer.future;
  }

  Future<CommandReceipt> _runNow(
    AgentCommand cmd,
    Future<String> Function(AgentCommand cmd) execute,
  ) async {
    final cached = _byKey[cmd.idempotencyKey];
    if (cached != null && idempotentActTools.contains(cmd.tool)) {
      final replay = CommandReceipt(
        number: cmd.number,
        tool: cmd.tool,
        idempotencyKey: cmd.idempotencyKey,
        attempt: 0,
        status: ReceiptStatus.skipped,
        failure: FailureKind.none,
        result: 'receipt: skipped — duplicate act '
            '(idempotency key ${cmd.idempotencyKey} already ran as '
            'cmd#${cached.number}); not repeated',
      );
      receipts.add(replay);
      return replay;
    }
    var attempt = 0;
    while (true) {
      attempt++;
      String result;
      try {
        result = await execute(cmd).timeout(cmd.timeout);
      } on TimeoutException {
        result = 'error: ${cmd.tool} timed out after '
            '${cmd.timeout.inSeconds}s — the phone did not answer';
      }
      final failure = classifyFailure(result);
      final status = failure == FailureKind.none
          ? ReceiptStatus.succeeded
          : (failure == FailureKind.forbidden ||
                  failure == FailureKind.stale ||
                  failure == FailureKind.userStopped ||
                  failure == FailureKind.approval)
              ? ReceiptStatus.skipped
              : ReceiptStatus.failed;
      final receipt = CommandReceipt(
        number: cmd.number,
        tool: cmd.tool,
        idempotencyKey: cmd.idempotencyKey,
        attempt: attempt,
        status: status,
        failure: failure,
        result: result,
      );
      receipts.add(receipt);
      if (failure == FailureKind.none ||
          !retryPolicy.mayRetry(failure,
              dangerous: cmd.dangerous, attemptsSoFar: attempt)) {
        if (status == ReceiptStatus.succeeded) {
          _byKey[cmd.idempotencyKey] = receipt;
        }
        return receipt;
      }
      // Transient retry: loop once more, receipt already recorded.
    }
  }
}

enum RecoveryStatus { started, succeeded, failed, skipped }

class RecoveryEntry {
  final int number;
  final String tool;
  final String idempotencyKey;
  final bool dangerous;
  final RecoveryStatus status;
  final int atMillis;

  const RecoveryEntry({
    required this.number,
    required this.tool,
    required this.idempotencyKey,
    required this.dangerous,
    required this.status,
    required this.atMillis,
  });

  Map<String, dynamic> toJson() => {
        'n': number,
        'tool': tool,
        'key': idempotencyKey,
        'dangerous': dangerous,
        'status': status.name,
        'at': atMillis,
      };

  static RecoveryEntry? fromJson(Map<String, dynamic> json) {
    final status = RecoveryStatus.values
        .where((s) => s.name == json['status'])
        .firstOrNull;
    if (status == null || json['tool'] is! String) return null;
    return RecoveryEntry(
      number: (json['n'] as num?)?.toInt() ?? 0,
      tool: json['tool'] as String,
      idempotencyKey: '${json['key'] ?? ''}',
      dangerous: json['dangerous'] == true,
      status: status,
      atMillis: (json['at'] as num?)?.toInt() ?? 0,
    );
  }
}

/// What a restart may do with an interrupted run.
class ResumePlan {
  /// Read-only commands that started but never finished: safe to
  /// re-run if the user asks to resume.
  final List<RecoveryEntry> resumable;

  /// Dangerous or act-class commands that started but never
  /// finished: they may have landed — never repeat, report only.
  final List<RecoveryEntry> neverRepeat;

  const ResumePlan(this.resumable, this.neverRepeat);
  bool get isEmpty => resumable.isEmpty && neverRepeat.isEmpty;
}

/// Append-only recovery log (persisted by the engine as JSON).
/// Resume rule: a command with a finish entry is done; a started
/// command with no finish is interrupted — read-only may resume,
/// anything that acts (dangerous or not) is never repeated blind.
class RecoveryLog {
  final List<RecoveryEntry> entries;
  RecoveryLog([List<RecoveryEntry>? entries]) : entries = entries ?? [];

  void record(AgentCommand cmd, RecoveryStatus status, {DateTime? now}) {
    entries.add(RecoveryEntry(
      number: cmd.number,
      tool: cmd.tool,
      idempotencyKey: cmd.idempotencyKey,
      dangerous: cmd.dangerous,
      status: status,
      atMillis: (now ?? DateTime.now()).millisecondsSinceEpoch,
    ));
    // Bounded: the log is a crash trail, not an archive.
    if (entries.length > 200) {
      entries.removeRange(0, entries.length - 200);
    }
  }

  String encode() => jsonEncode(entries.map((e) => e.toJson()).toList());

  static RecoveryLog decode(String? raw) {
    if (raw == null || raw.isEmpty) return RecoveryLog();
    try {
      final list = jsonDecode(raw) as List;
      return RecoveryLog([
        for (final item in list)
          if (item is Map<String, dynamic>)
            if (RecoveryEntry.fromJson(item) case final entry?) entry,
      ]);
    } catch (_) {
      return RecoveryLog();
    }
  }

  ResumePlan resumePlan() {
    final finished = <String>{};
    final started = <String, RecoveryEntry>{};
    for (final e in entries) {
      if (e.status == RecoveryStatus.started) {
        started[e.idempotencyKey] = e;
      } else {
        finished.add(e.idempotencyKey);
      }
    }
    final resumable = <RecoveryEntry>[];
    final neverRepeat = <RecoveryEntry>[];
    for (final e in started.values) {
      if (finished.contains(e.idempotencyKey)) continue;
      if (!e.dangerous && readOnlyTools.contains(e.tool)) {
        resumable.add(e);
      } else {
        neverRepeat.add(e);
      }
    }
    return ResumePlan(resumable, neverRepeat);
  }
}
