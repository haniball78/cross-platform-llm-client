import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/agent_command.dart';
import 'package:privatelm/services/agent_protocol.dart';
import 'package:privatelm/services/session_controller.dart';

void main() {
  group('session machine (phase 3)', () {
    test('no listening outside a declared session', () {
      final m = SessionMachine();
      expect(m.beginListening(), isFalse);
      expect(m.isListening, isFalse);
      m.declare(SessionSource.bubble);
      expect(m.beginListening(), isTrue);
      expect(m.state, SessionState.listening);
    });

    test('one session covers voice under executing, approval, pause', () {
      final m = SessionMachine()..declare(SessionSource.voice);
      m.beginListening();
      m.beginExecuting(SessionSource.phone);
      expect(m.state, SessionState.executing);
      m.setAwaitingApproval(true);
      expect(m.state, SessionState.awaitingApproval);
      m.pause();
      expect(m.state, SessionState.paused);
      m.resume();
      m.setAwaitingApproval(false);
      m.endExecuting();
      // Voice window still open underneath: listening resurfaces.
      expect(m.state, SessionState.listening);
    });

    test('stop ends listening; only a fresh declaration restarts', () {
      final m = SessionMachine()..declare(SessionSource.qsTile);
      m.beginListening();
      m.stop();
      expect(m.state, SessionState.stopped);
      expect(m.beginListening(), isFalse);
      m.declare(SessionSource.widget);
      expect(m.beginListening(), isTrue);
    });

    test('browser and shortcut sources declare the same session', () {
      final m = SessionMachine();
      m.beginExecuting(SessionSource.browser);
      expect(m.declared, isTrue);
      expect(m.state, SessionState.executing);
      m.endExecuting();
      m.declare(SessionSource.shortcut);
      expect(m.state, SessionState.idle);
    });
  });

  group('command unit (phase 4)', () {
    test('numbered, generation-stamped, deterministic idempotency key', () {
      final seq = CommandSequencer();
      final a = seq.next({'tool': 'tap', 'x': 10, 'y': 20},
          generation: 7, timeout: const Duration(seconds: 5));
      final b = seq.next({'tool': 'tap', 'y': 20, 'x': 10},
          generation: 7, timeout: const Duration(seconds: 5));
      expect(a.number, 1);
      expect(b.number, 2);
      expect(a.generation, 7);
      // Same act, same generation: same key despite arg order.
      expect(a.idempotencyKey, b.idempotencyKey);
      // Shell may legitimately repeat: keys differ per number.
      final s1 = seq.next({'tool': 'guestShell', 'command': 'ls'},
          timeout: const Duration(seconds: 5));
      final s2 = seq.next({'tool': 'guestShell', 'command': 'ls'},
          timeout: const Duration(seconds: 5));
      expect(s1.idempotencyKey, isNot(s2.idempotencyKey));
    });

    test('validator: forbid / approval / allow', () {
      const v = CommandValidator();
      final seq = CommandSequencer();
      AgentCommand cmd(Map<String, dynamic> call) =>
          seq.next(call, timeout: const Duration(seconds: 5));
      expect(
          v
              .validate(cmd({'tool': 'tap', 'x': 1, 'y': 2}),
                  const ValidationContext(sessionStopped: true))
              .kind,
          VerdictKind.forbid);
      expect(
          v
              .validate(
                  cmd({'tool': 'clickText', 'text': 'Allow'}),
                  const ValidationContext(
                      foregroundPackage:
                          'com.google.android.permissioncontroller'))
              .kind,
          VerdictKind.forbid);
      expect(
          v
              .validate(
                  cmd({'tool': 'typeText', 'text': 'secret'}),
                  const ValidationContext(
                      retainedDump: '(password) [0,0,9,9] EditText '
                          'editable focused password'))
              .kind,
          VerdictKind.forbid);
      expect(
          v
              .validate(cmd({'tool': 'clickText', 'text': 'Send'}),
                  const ValidationContext())
              .kind,
          VerdictKind.approval);
      expect(
          v
              .validate(cmd({'tool': 'clickText', 'text': 'إرسال'}),
                  const ValidationContext())
              .kind,
          VerdictKind.approval);
      expect(
          v
              .validate(cmd({'tool': 'dumpScreen'}), const ValidationContext())
              .kind,
          VerdictKind.allow);
    });

    test('executor: serial, idempotent replay, receipts', () async {
      final seq = CommandSequencer();
      final exec = CommandExecutor();
      var runs = 0;
      var inFlight = 0;
      var maxInFlight = 0;
      Future<String> run(AgentCommand c) async {
        runs++;
        inFlight++;
        maxInFlight = inFlight > maxInFlight ? inFlight : maxInFlight;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        inFlight--;
        return 'ok\n${receipt(ReceiptStatus.succeeded, 'done')}';
      }

      final a = seq.next({'tool': 'tap', 'x': 1, 'y': 2},
          generation: 3, timeout: const Duration(seconds: 5));
      final dup = seq.next({'tool': 'tap', 'x': 1, 'y': 2},
          generation: 3, timeout: const Duration(seconds: 5));
      final other = seq.next({'tool': 'tap', 'x': 9, 'y': 9},
          generation: 3, timeout: const Duration(seconds: 5));
      final results = await Future.wait(
          [exec.run(a, run), exec.run(dup, run), exec.run(other, run)]);
      expect(maxInFlight, 1, reason: 'single executor: never parallel');
      expect(runs, 2, reason: 'duplicate act not repeated');
      expect(results[1].status, ReceiptStatus.skipped);
      expect(results[1].result, contains('duplicate act'));
      expect(exec.receipts.length, 3);
    });

    test('retry policy: transient once, safety/dangerous never', () async {
      const policy = RetryPolicy();
      expect(policy.maxAttempts(FailureKind.transient, dangerous: false), 2);
      expect(policy.maxAttempts(FailureKind.transient, dangerous: true), 1);
      expect(policy.maxAttempts(FailureKind.stale, dangerous: false), 1);
      expect(policy.maxAttempts(FailureKind.forbidden, dangerous: false), 1);
      expect(policy.maxAttempts(FailureKind.timeout, dangerous: false), 1);
      expect(policy.maxAttempts(FailureKind.serviceDeath, dangerous: false), 1);

      final seq = CommandSequencer();
      final exec = CommandExecutor();
      var attempts = 0;
      final cmd = seq.next({'tool': 'clickText', 'text': 'Clock'},
          generation: 1, timeout: const Duration(seconds: 5));
      final r = await exec.run(cmd, (c) async {
        attempts++;
        return attempts == 1
            ? 'clickText failed: gesture refused'
            : 'ok\n${receipt(ReceiptStatus.succeeded, 'clicked')}';
      });
      expect(attempts, 2);
      expect(r.attempt, 2);
      expect(exec.receipts.length, 2, reason: 'receipt per attempt');
    });

    test('executor timeout is a failed receipt, not a hang', () async {
      final seq = CommandSequencer();
      final exec = CommandExecutor();
      final cmd = seq.next({'tool': 'dumpScreen'},
          timeout: const Duration(milliseconds: 30));
      final r = await exec.run(cmd, (c) async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        return 'late';
      });
      expect(r.status, ReceiptStatus.failed);
      expect(r.failure, FailureKind.timeout);
    });

    test('recovery log: resume read-only, never repeat acts', () {
      final seq = CommandSequencer();
      final log = RecoveryLog();
      final read =
          seq.next({'tool': 'dumpScreen'}, timeout: const Duration(seconds: 5));
      final send = seq.next({'tool': 'clickText', 'text': 'Send'},
          generation: 2, timeout: const Duration(seconds: 5), dangerous: true);
      final tap = seq.next({'tool': 'tap', 'x': 1, 'y': 1},
          generation: 2, timeout: const Duration(seconds: 5));
      final done = seq
          .next({'tool': 'browserRead'}, timeout: const Duration(seconds: 5));
      log.record(read, RecoveryStatus.started);
      log.record(send, RecoveryStatus.started);
      log.record(tap, RecoveryStatus.started);
      log.record(done, RecoveryStatus.started);
      log.record(done, RecoveryStatus.succeeded);
      final plan = RecoveryLog.decode(log.encode()).resumePlan();
      expect(plan.resumable.map((e) => e.tool), ['dumpScreen']);
      expect(plan.neverRepeat.map((e) => e.tool),
          containsAll(['clickText', 'tap']));
      expect(plan.neverRepeat.length, 2);
    });

    test('failure classification', () {
      expect(classifyFailure('receipt: skipped — stale screen'),
          FailureKind.stale);
      expect(classifyFailure('receipt: skipped — forbidden window (x)'),
          FailureKind.forbidden);
      expect(
          classifyFailure(
              'tap failed: accessibility service died — not running'),
          FailureKind.serviceDeath);
      expect(classifyFailure('error: tap timed out after 5s'),
          FailureKind.timeout);
      expect(
          classifyFailure('ok receipt: succeeded — tapped'), FailureKind.none);
    });
  });
}
