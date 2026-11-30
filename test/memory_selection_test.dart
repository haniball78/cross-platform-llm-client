import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/memory_facts.dart';

void main() {
  group('MemoryFactStore.migrate', () {
    test('legacy strings survive losslessly with defaults', () {
      final facts = MemoryFactStore.migrate(
          ['likes dark mode', 'prefers Arabic']);
      expect(facts.length, 2);
      expect(facts[0].text, 'likes dark mode');
      expect(facts[0].type, MemoryFactType.preference);
      expect(facts[0].scope, MemoryFactScope.global);
      expect(facts[0].importance, MemoryFactImportance.medium);
      expect(facts[1].text, 'prefers Arabic');
    });

    test('new map format round-trips with its fields', () {
      final stored = [
        {
          'id': 'mf_1',
          'text': 'never deploy on Friday',
          'type': 'constraint',
          'scope': 'global',
          'importance': 'high',
          'lastUsedAt': '2026-11-30T10:00:00.000',
        },
      ];
      final facts = MemoryFactStore.migrate(stored);
      expect(facts.length, 1);
      expect(facts[0].type, MemoryFactType.constraint);
      expect(facts[0].importance, MemoryFactImportance.high);
      expect(facts[0].lastUsedAt.year, 2026);
    });

    test('mixed lists, null, and empty input', () {
      expect(MemoryFactStore.migrate(null), isEmpty);
      expect(MemoryFactStore.migrate([]), isEmpty);
      expect(MemoryFactStore.migrate(['a', {'text': 'b'}]).length, 2);
      // Blank strings are skipped; real facts are never dropped.
      expect(MemoryFactStore.migrate(['', '  ', 'real']).length, 1);
    });

    test('toMap/fromMap round-trip preserves everything', () {
      final fact = MemoryFact(
        id: 'mf_9',
        text: 'test fact',
        type: MemoryFactType.project,
        scope: MemoryFactScope.global,
        importance: MemoryFactImportance.high,
        lastUsedAt: DateTime.utc(2026, 11, 30),
      );
      final back = MemoryFact.fromMap(fact.toMap());
      expect(back.id, fact.id);
      expect(back.text, fact.text);
      expect(back.type, fact.type);
      expect(back.importance, fact.importance);
      expect(back.lastUsedAt, fact.lastUsedAt);
    });
  });

  group('MemoryFactStore.addFact', () {
    test('dedupe is case-insensitive, cap is 50', () {
      var facts = MemoryFactStore.addFact([], 'Likes Tea');
      facts = MemoryFactStore.addFact(facts, 'likes tea');
      expect(facts.length, 1);
      for (var i = 0; i < 55; i++) {
        facts = MemoryFactStore.addFact(facts, 'fact $i');
      }
      expect(facts.length, 50);
      expect(facts.first.text, 'fact 5');
    });

    test('empty and too-long facts are rejected', () {
      expect(MemoryFactStore.addFact([], '   '), isEmpty);
      expect(MemoryFactStore.addFact([], 'x' * 201), isEmpty);
      expect(MemoryFactStore.addFact([], 'x' * 200).length, 1);
    });
  });

  group('MemoryFactStore.selectFacts', () {
    List<MemoryFact> sample() {
      final now = DateTime.now();
      return [
        MemoryFact(
          id: '1',
          text: 'the user prefers dark mode',
          importance: MemoryFactImportance.low,
          lastUsedAt: now.subtract(const Duration(days: 60)),
        ),
        MemoryFact(
          id: '2',
          text: 'the project uses Flutter and Dart',
          type: MemoryFactType.project,
          importance: MemoryFactImportance.high,
          lastUsedAt: now.subtract(const Duration(days: 1)),
        ),
        MemoryFact(
          id: '3',
          text: 'never deploy on Friday',
          type: MemoryFactType.constraint,
          importance: MemoryFactImportance.high,
          lastUsedAt: now.subtract(const Duration(days: 2)),
        ),
        MemoryFact(
          id: '4',
          text: 'the user likes Arabic',
          importance: MemoryFactImportance.medium,
          lastUsedAt: now.subtract(const Duration(days: 40)),
        ),
      ];
    }

    test('returns at most 7 facts', () {
      final many = List.generate(
        10,
        (i) => MemoryFact(id: '$i', text: 'fact $i'),
      );
      expect(MemoryFactStore.selectFacts(many, 'anything').length, 7);
    });

    test('keyword match outranks importance and recency', () {
      final selected =
          MemoryFactStore.selectFacts(sample(), 'deploy Friday');
      expect(selected.first.text, 'never deploy on Friday');
    });

    test('no keyword match still returns top facts by rank', () {
      final selected =
          MemoryFactStore.selectFacts(sample(), 'unrelated topic here');
      expect(selected, isNotEmpty);
      // The recent high-importance project fact leads.
      expect(selected.first.text, contains('Flutter'));
    });

    test('empty facts select nothing', () {
      expect(MemoryFactStore.selectFacts([], 'anything'), isEmpty);
    });

    test('scope filter keeps global facts, drops other scopes', () {
      final facts = [
        MemoryFact(id: 'g', text: 'global fact'),
        MemoryFact(
          id: 's',
          text: 'session fact about deploy',
          scope: MemoryFactScope.session,
        ),
      ];
      final selected = MemoryFactStore.selectFacts(
        facts,
        'deploy',
        scope: MemoryFactScope.global,
      );
      // The session fact is filtered out even though it matches.
      expect(selected.map((f) => f.id), ['g']);
    });

    test('touch refreshes lastUsedAt for the selected ids only', () {
      final facts = sample();
      final before = facts[0].lastUsedAt;
      final touched = MemoryFactStore.touch(facts, {'1'});
      expect(touched[0].lastUsedAt.isAfter(before), isTrue);
      expect(touched[1].lastUsedAt, facts[1].lastUsedAt);
      // The input list is untouched.
      expect(facts[0].lastUsedAt, before);
    });
  });

  group('SessionSummaryBuilder', () {
    test('short summary comes from the last turns, truncated', () {
      final turns = [
        {'role': 'user', 'content': 'Create notes.md with the list'},
        {'role': 'assistant', 'content': 'Done, created notes.md'},
        {'role': 'user', 'content': 'Now add milk to it'},
      ];
      final summary = SessionSummaryBuilder.update(
        null,
        sessionId: 's1',
        recentTurns: turns,
      );
      expect(summary.shortSummary, contains('Create notes.md'));
      expect(summary.shortSummary, contains('add milk'));
      expect(summary.shortSummary.length,
          lessThanOrEqualTo(SessionSummaryBuilder.maxSummaryChars + 1));
    });

    test('tool-result turns are skipped in the summary', () {
      final turns = [
        {'role': 'user', 'content': 'Tool guestShell result:\nexit=0\n...'},
        {'role': 'user', 'content': 'thanks'},
      ];
      final summary = SessionSummaryBuilder.update(
        null,
        sessionId: 's1',
        recentTurns: turns,
      );
      expect(summary.shortSummary, contains('thanks'));
      expect(summary.shortSummary, isNot(contains('exit=0')));
    });

    test('completed steps become decisions, failed steps open loops', () {
      final first = SessionSummaryBuilder.update(
        null,
        sessionId: 's1',
        recentTurns: const [],
        completedSteps: ['Create notes.md'],
        failedSteps: ['Install python3'],
      );
      expect(first.decisions, ['Create notes.md']);
      expect(first.openLoops, ['Install python3']);
      // A later completion closes its open loop.
      final second = SessionSummaryBuilder.update(
        first,
        sessionId: 's1',
        recentTurns: const [],
        completedSteps: ['Install python3'],
      );
      expect(second.openLoops, isEmpty);
      expect(second.decisions, contains('Install python3'));
    });

    test('decisions and loops are capped at 5', () {
      final summary = SessionSummaryBuilder.update(
        null,
        sessionId: 's1',
        recentTurns: const [],
        completedSteps: List.generate(8, (i) => 'step $i'),
      );
      expect(summary.decisions.length, 5);
      expect(summary.decisions.first, 'step 3');
    });

    test('render is empty when the summary is empty', () {
      expect(SessionSummary.empty('s1').render(), isEmpty);
      final summary = SessionSummaryBuilder.update(
        null,
        sessionId: 's1',
        recentTurns: [
          {'role': 'user', 'content': 'hello there'},
        ],
        completedSteps: ['Do the thing'],
      );
      expect(summary.render(), contains('hello there'));
      expect(summary.render(), contains('Decisions: Do the thing.'));
      expect(summary.tokenEstimate, greaterThan(0));
    });

    test('toMap/fromMap round-trip', () {
      final summary = SessionSummaryBuilder.update(
        null,
        sessionId: 's1',
        recentTurns: [
          {'role': 'user', 'content': 'Plan the trip to Istanbul'},
        ],
        completedSteps: ['Book the flight'],
      );
      final back = SessionSummary.fromMap(summary.toMap());
      expect(back.sessionId, 's1');
      expect(back.shortSummary, summary.shortSummary);
      expect(back.decisions, ['Book the flight']);
      expect(back.tokenEstimate, summary.tokenEstimate);
    });
  });
}
