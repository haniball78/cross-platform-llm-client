import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/services/context_builder.dart';

Map<String, String> turn(String role, String content) =>
    {'role': role, 'content': content};

List<Map<String, String>> numberedTurns(int count) => List.generate(
      count,
      (i) => turn(i.isEven ? 'user' : 'assistant', 'turn $i'),
    );

void main() {
  group('ContextBuilder.build', () {
    test('empty history gives just the system message', () {
      final packet = ContextBuilder.build(
        systemPrompt: 'Be helpful.',
        history: const [],
      );
      expect(packet.messages.length, 1);
      expect(packet.messages.first, {'role': 'system', 'content': 'Be helpful.'});
      expect(packet.turns, isEmpty);
      expect(packet.turnsKept, 0);
      expect(packet.turnsDropped, 0);
      expect(packet.toolResultsFolded, 0);
      expect(packet.memoryFactsUsed, 0);
    });

    test('short history is kept whole', () {
      final history = numberedTurns(5);
      final packet = ContextBuilder.build(
        systemPrompt: 'sys',
        history: history,
      );
      expect(packet.turnsKept, 5);
      expect(packet.turnsDropped, 0);
      expect(packet.turns, history);
      expect(packet.messages.length, 6); // system + 5 turns
    });

    test('long history is truncated to the last N turns', () {
      final history = numberedTurns(20);
      final packet = ContextBuilder.build(
        systemPrompt: 'sys',
        history: history,
      );
      expect(packet.turnsKept, AppConstants.contextRecentTurns);
      expect(packet.turnsDropped, 20 - AppConstants.contextRecentTurns);
      // The last turn is always kept.
      expect(packet.turns.last, history.last);
      // The first kept turn is the 13th of 20 (8 kept).
      expect(packet.turns.first, history[20 - AppConstants.contextRecentTurns]);
    });

    test('a system message in the history is not doubled', () {
      final history = [
        turn('system', 'old system'),
        ...numberedTurns(3),
      ];
      final packet = ContextBuilder.build(
        systemPrompt: 'new system',
        history: history,
      );
      expect(packet.turnsKept, 3);
      expect(packet.messages.first['content'], 'new system');
      expect(
        packet.messages.where((m) => m['role'] == 'system').length,
        1,
      );
    });

    test('selected memory is capped and injected as bullets', () {
      final facts = List.generate(10, (i) => 'fact $i');
      final packet = ContextBuilder.build(
        systemPrompt: 'sys',
        history: const [],
        selectedMemory: facts,
      );
      expect(packet.memoryFactsUsed, AppConstants.contextMaxMemoryFacts);
      expect(packet.systemPrompt, contains('What you remember:'));
      for (var i = 0; i < AppConstants.contextMaxMemoryFacts; i++) {
        expect(packet.systemPrompt, contains('- fact $i'));
      }
      expect(packet.systemPrompt, isNot(contains('fact 7')));
    });

    test('session summary is appended to the system prompt', () {
      final packet = ContextBuilder.build(
        systemPrompt: 'sys',
        history: const [],
        sessionSummary: 'User asked about backups.',
      );
      expect(
        packet.systemPrompt,
        contains('Session summary: User asked about backups.'),
      );
    });

    test('meter estimate is chars / 4, rounded up', () {
      // 'abcd' = 4 chars -> 1 token; no turns.
      final packet = ContextBuilder.build(
        systemPrompt: 'abcd',
        history: const [],
      );
      expect(packet.estimatedTokens, 1);
      // 5 chars -> 2 tokens.
      final packet2 = ContextBuilder.build(
        systemPrompt: 'abcde',
        history: const [],
      );
      expect(packet2.estimatedTokens, 2);
    });

    test('meter grows with turns, not just the system prompt', () {
      final short = ContextBuilder.build(
        systemPrompt: 'sys',
        history: [turn('user', 'hi')],
      );
      final long = ContextBuilder.build(
        systemPrompt: 'sys',
        history: [turn('user', 'x' * 400)],
      );
      expect(long.estimatedTokens, greaterThan(short.estimatedTokens));
    });
  });

  group('ContextBuilder tool-result folding', () {
    Map<String, String> toolResult(String name, String body) =>
        turn('user', 'Tool $name result:\n$body');

    test('only the last tool result survives', () {
      final history = [
        turn('user', 'do a thing'),
        toolResult('guestShell', 'first output'),
        turn('assistant', 'did it'),
        toolResult('guestShell', 'second output'),
        turn('user', 'and another'),
        toolResult('dumpScreen', 'third output'),
      ];
      final packet = ContextBuilder.build(
        systemPrompt: 'sys',
        history: history,
      );
      expect(packet.toolResultsFolded, 2);
      final results = packet.turns
          .where((t) => (t['content'] ?? '').startsWith('Tool '))
          .toList();
      expect(results.length, 1);
      expect(results.single['content'], contains('third output'));
      expect(packet.turns.last['content'], contains('third output'));
    });

    test('a huge kept tool result is truncated', () {
      final history = [
        turn('user', 'dump the screen'),
        toolResult('dumpScreen', 'y' * 6000),
      ];
      final packet = ContextBuilder.build(
        systemPrompt: 'sys',
        history: history,
      );
      final result = packet.turns.last;
      expect(
        result['content']!.length,
        lessThanOrEqualTo(AppConstants.contextMaxToolResultChars + 20),
      );
      expect(result['content'], contains('[truncated]'));
    });

    test('a non-result "Tool" message is not folded', () {
      // The loop's retry prompt mentions a tool but is not a result.
      final history = [
        turn('user', 'Tool guestShell failed, try again'),
        turn('user', 'do it'),
      ];
      final packet = ContextBuilder.build(
        systemPrompt: 'sys',
        history: history,
      );
      expect(packet.toolResultsFolded, 0);
      expect(packet.turnsKept, 2);
    });
  });

  group('ContextBuilder.budgetTurns', () {
    test('returns the same truncation as build', () {
      final history = numberedTurns(20);
      final budgeted = ContextBuilder.budgetTurns(history);
      expect(budgeted.turns.length, AppConstants.contextRecentTurns);
      expect(budgeted.turnsDropped, 12);
      expect(budgeted.toolResultsFolded, 0);
      expect(budgeted.turns.last, history.last);
    });
  });

  group('ContextBuilder.build, retry (slim) budget', () {
    // Ten turns ending in a long tool result: the shape the loop
    // sends when a step reply was cut off (live proof test #19
    // attempt 4 — the tap-step reply cut off twice).
    List<Map<String, String>> longHistory() => [
          ...numberedTurns(8),
          turn('user', 'Tool dumpScreen result:\n${'x' * 3000}'),
          turn('user', 'Edit notes.docx'),
        ];

    test('the slim packet keeps 2 turns and truncates the tool '
        'result harder', () {
      final history = longHistory();
      final full = ContextBuilder.build(
        systemPrompt: 'sys',
        history: history,
      );
      final slim = ContextBuilder.build(
        systemPrompt: 'sys',
        history: history,
        recentTurns: AppConstants.contextRetryRecentTurns,
        maxToolResultChars: AppConstants.contextRetryMaxToolResultChars,
      );
      expect(full.turnsKept, AppConstants.contextRecentTurns);
      expect(slim.turnsKept, AppConstants.contextRetryRecentTurns);
      expect(
        slim.estimatedTokens,
        lessThan(full.estimatedTokens),
      );
      // The kept tool result is truncated to the slim cap, not the
      // full one — 1500 chars still holds the target's dump line
      // plus its neighbours.
      final result = slim.turns.firstWhere(
          (t) => (t['content'] ?? '').startsWith('Tool '));
      expect(
        result['content']!.length,
        lessThanOrEqualTo(
            AppConstants.contextRetryMaxToolResultChars + 40),
      );
      expect(result['content'], contains('[truncated]'));
      // The last turn is always kept, in both packets.
      expect(slim.turns.last, history.last);
      expect(full.turns.last, history.last);
    });

    test('omitting the overrides keeps the full budget', () {
      final history = longHistory();
      final packet = ContextBuilder.build(
        systemPrompt: 'sys',
        history: history,
      );
      expect(packet.turnsKept, AppConstants.contextRecentTurns);
      // The 3000-char tool result fits the full 4000-char cap, so
      // it arrives whole.
      final result = packet.turns.firstWhere(
          (t) => (t['content'] ?? '').startsWith('Tool '));
      expect(result['content'], contains('x' * 3000));
      expect(result['content'], isNot(contains('[truncated]')));
    });
  });
}
