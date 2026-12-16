import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/agent_plan.dart';
import 'package:privatelm/services/cli_tools.dart';
import 'package:privatelm/services/send_stop_guard.dart';

void main() {
  group('CliTools.cleanCliOutput', () {
    test('opencode JSON events keep text and tool names, drop ids', () {
      const raw = '{"type":"step_start","sessionID":"ses_abc123",'
          '"part":{"id":"prt_1","type":"step-start"}}\n'
          '{"type":"tool_use","sessionID":"ses_abc123",'
          '"part":{"id":"prt_2","tool":"bash","state":{"status":"completed"}}}\n'
          '{"type":"text","sessionID":"ses_abc123",'
          '"part":{"id":"prt_3","type":"text","text":"The answer is 4."}}\n'
          '{"type":"step_finish","sessionID":"ses_abc123",'
          '"part":{"id":"prt_4","tokens":{"total":42}}}';
      final clean = CliTools.cleanCliOutput(raw);
      expect(clean, contains('The answer is 4.'));
      expect(clean, contains('Used bash'));
      expect(clean, isNot(contains('ses_')));
      expect(clean, isNot(contains('prt_')));
      expect(clean, isNot(contains('{')));
    });

    test('claude JSON object yields its result text only', () {
      const raw = '{"type":"result","subtype":"success",'
          '"session_id":"xyz-789","result":"Done: created notes.md",'
          '"total_cost_usd":0.01}';
      expect(CliTools.cleanCliOutput(raw), 'Done: created notes.md');
    });

    test('plain lines pass through, error events surface message', () {
      const raw = 'hello world\n'
          '{"type":"error","sessionID":"ses_1",'
          '"error":{"message":"model overloaded"}}';
      final clean = CliTools.cleanCliOutput(raw);
      expect(clean, contains('hello world'));
      expect(clean, contains('model overloaded'));
      expect(clean, isNot(contains('ses_')));
    });

    test('formatResult success returns cleaned text', () {
      const raw = 'exit=0\n'
          '{"type":"text","sessionID":"ses_9",'
          '"part":{"id":"prt_9","text":"4"}}';
      final result = CliTools.formatResult(
          tool: 'opencodeRun', binary: 'opencode', raw: raw);
      expect(result, '4');
    });
  });

  group('AgentPlan.summarizeResult JSON safety', () {
    test('skips JSON lines for the first plain line', () {
      const result = '{"sessionID":"ses_1","part":{"id":"prt_1"}}\n'
          'Search results for flutter';
      expect(AgentPlan.summarizeResult(result),
          'Search results for flutter');
    });

    test('extracts human text from JSON-only results', () {
      const result =
          '{"type":"text","sessionID":"ses_1","part":{"text":"Answer 4"}}';
      expect(AgentPlan.summarizeResult(result), 'Answer 4');
    });

    test('id-only JSON never leaks', () {
      const result = '{"sessionID":"ses_1","part":{"id":"prt_1"}}';
      final summary = AgentPlan.summarizeResult(result);
      expect(summary, isNot(contains('ses_')));
      expect(summary, isNot(contains('{')));
    });
  });

  group('SendStopGuard', () {
    final t0 = DateTime(2026, 12, 16, 14, 0);

    test('send accepted only while idle', () {
      final guard = SendStopGuard();
      expect(guard.trySend(t0, busy: false), isTrue);
      expect(guard.trySend(t0, busy: true), isFalse);
    });

    test('stop echoing the send tap is ignored', () {
      final guard = SendStopGuard();
      expect(guard.trySend(t0, busy: false), isTrue);
      // Same tap registering as stop a moment later.
      expect(
          guard.tryStop(t0.add(const Duration(milliseconds: 50)),
              busy: true),
          isFalse);
      expect(
          guard.tryStop(t0.add(const Duration(milliseconds: 699)),
              busy: true),
          isFalse);
    });

    test('stop after the grace window cancels', () {
      final guard = SendStopGuard();
      guard.trySend(t0, busy: false);
      expect(
          guard.tryStop(t0.add(const Duration(seconds: 2)), busy: true),
          isTrue);
    });

    test('stop while idle does nothing, forced stop always acts', () {
      final guard = SendStopGuard();
      expect(guard.tryStop(t0, busy: false), isFalse);
      guard.trySend(t0, busy: false);
      expect(
          guard.tryStop(t0.add(const Duration(milliseconds: 10)),
              busy: true, force: true),
          isTrue);
    });

    test('after generation ends a stop cannot act on it', () {
      final guard = SendStopGuard();
      guard.trySend(t0, busy: false);
      guard.generationEnded();
      expect(
          guard.tryStop(t0.add(const Duration(seconds: 5)), busy: false),
          isFalse);
    });
  });
}
