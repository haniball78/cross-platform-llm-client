import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/models/chat_message.dart';
import 'package:privatelm/services/agent_events.dart';
import 'package:privatelm/services/agent_plan.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/utils/agent_card_parser.dart';
import 'package:privatelm/utils/thought_parser.dart';
import 'package:privatelm/widgets/chat_bubble.dart';

void main() {
  group('parseAgentCard', () {
    test('plan line round-trips to a plan card with its steps', () {
      final plan = AgentPlan([
        AgentPlanStep('Create notes.md with the shopping list'),
        AgentPlanStep('Share notes.md with the user'),
      ], goal: 'Make and share the list');
      final card = parseAgentCard(plan.planLine());
      expect(card, isNotNull);
      expect(card!.kind, AgentCardKind.plan);
      expect(card.steps, [
        'Create notes.md with the shopping list',
        'Share notes.md with the user',
      ]);
    });

    test('done / failed lines round-trip to step cards', () {
      final plan = AgentPlan([
        AgentPlanStep('Create notes.md'),
        AgentPlanStep('Share notes.md'),
      ]);
      final done = parseAgentCard(plan.doneLine(0));
      expect(done!.kind, AgentCardKind.stepDone);
      expect(done.stepIndex, 1);
      expect(done.stepText, 'Create notes.md');
      final failed = parseAgentCard(plan.failedLine(1));
      expect(failed!.kind, AgentCardKind.stepFailed);
      expect(failed.stepIndex, 2);
      expect(failed.stepText, 'Share notes.md');
    });

    test('retry line parses as a step retry card', () {
      final card = parseAgentCard(
          '↻ Step 2 failed — retrying once: Share notes.md');
      expect(card!.kind, AgentCardKind.stepRetry);
      expect(card.stepIndex, 2);
      expect(card.stepText, 'Share notes.md');
    });

    test('plain text, tool lines and mentions are not cards', () {
      expect(parseAgentCard('Hello, how are you?'), isNull);
      expect(
          parseAgentCard(
              'Used tool [local]: guestShell "ls" → exit=0'),
          isNull);
      // A final answer that merely mentions a step is not a card:
      // the whole message must be the line.
      expect(parseAgentCard('Step 1 is done, now step 2: share it.'),
          isNull);
      expect(parseAgentCard('✓ Step 1 done: share it.\nAnything else?'),
          isNull);
    });

    test('malformed plan lines are not cards', () {
      // Header says 3 steps but only 2 follow.
      expect(
          parseAgentCard('📋 Plan (3 steps):\n1. One\n2. Two'), isNull);
      // A step line that is not numbered.
      expect(parseAgentCard('📋 Plan (2 steps):\n1. One\nTwo'), isNull);
      // No header at all.
      expect(parseAgentCard('1. One\n2. Two'), isNull);
    });
  });

  group('AgentService.visibleToolLine', () {
    test('carries the summary, never the raw result, on one line', () {
      const raw = 'exit=0\nnotes.md\nshopping list\n… 400 more lines …';
      final normalized = ResultNormalizer.normalize(raw);
      final line = AgentService.visibleToolLine(
        brain: 'local',
        toolDescription: 'guestShell "ls -la"',
        summary: normalized.summary,
      );
      expect(line.contains('exit=0'), isTrue);
      expect(line.contains('shopping list'), isFalse);
      expect(line.contains('400 more lines'), isFalse);
      expect(line.contains('\n'), isFalse);
    });

    test('a failed result shows its one-line failure summary', () {
      const raw = 'exit=1\nls: cannot access notes.md: No such file';
      final normalized = ResultNormalizer.normalize(raw);
      expect(normalized.ok, isFalse);
      final line = AgentService.visibleToolLine(
        brain: 'cloud',
        cloudLabel: 'Groq',
        toolDescription: 'guestRead "notes.md"',
        summary: normalized.summary,
      );
      expect(line, startsWith('Used tool [cloud/Groq]:'));
      // No emoji in the stored line: it enters the model-visible
      // history, and the model imitates emoji-prefixed tool lines
      // in its own prose (live proof 2026-12-03: 🤖 tokens).
      expect(line.contains('🔧'), isFalse);
      expect(line.contains('exit=1'), isTrue);
      expect(line.contains('cannot access'), isFalse);
      expect(line.contains('\n'), isFalse);
    });

    test('a long or multi-line tool description is capped to one line',
        () {
      final line = AgentService.visibleToolLine(
        brain: 'local',
        toolDescription: 'guestShell "python3\n${'x' * 200}"',
        summary: 'exit=0',
      );
      expect(line.contains('\n'), isFalse);
      expect(line.length, lessThan(340));
      expect(line.contains('exit=0'), isTrue);
    });
  });

  group('AgentEventLog inspector selections (Phase 5)', () {
    List<AgentEvent> sampleEvents() => [
          AgentEvent(kind: AgentEventKind.note, text: 'Agent run started'),
          AgentEvent(
              kind: AgentEventKind.tool,
              text: 'guestShell "ls"',
              tool: 'guestShell',
              round: 1),
          AgentEvent(
              kind: AgentEventKind.tool,
              text: 'guestShell: exit=0',
              tool: 'guestShell',
              round: 1,
              failed: false),
          AgentEvent(
              kind: AgentEventKind.verify,
              text: 'Step 1 done: List the files',
              details: 'exit ok'),
          AgentEvent(
              kind: AgentEventKind.tool,
              text: 'guestRead: exit=1',
              tool: 'guestRead',
              round: 2,
              failed: true),
          AgentEvent(
              kind: AgentEventKind.verify,
              text: 'Step 2 failed — retrying: Read notes.md',
              details: 'tool failed: exit=1'),
          AgentEvent(
              kind: AgentEventKind.error,
              text: 'Brain error',
              details: 'timeout'),
        ];

    test('failuresOf keeps only failed tool results and errors', () {
      final failures = AgentEventLog.failuresOf(sampleEvents());
      expect(failures.length, 2);
      expect(failures[0].text, 'guestRead: exit=1');
      expect(failures[1].text, 'Brain error');
      // A successful tool result and the call itself are not failures.
      expect(
          failures.any((e) => e.text.contains('exit=0')), isFalse);
    });

    test('failuresOf is empty when nothing failed', () {
      expect(
          AgentEventLog.failuresOf([
            AgentEvent(kind: AgentEventKind.note, text: 'Agent run started'),
            AgentEvent(
                kind: AgentEventKind.tool,
                text: 'guestShell: exit=0',
                failed: false),
          ]),
          isEmpty);
    });

    test('latestVerifyFor returns the newest verify event per step', () {
      final events = sampleEvents();
      final step2 = AgentEventLog.latestVerifyFor(events, 2);
      expect(step2, isNotNull);
      expect(step2!.details, 'tool failed: exit=1');
      final step1 = AgentEventLog.latestVerifyFor(events, 1);
      expect(step1!.details, 'exit ok');
      expect(AgentEventLog.latestVerifyFor(events, 3), isNull);
    });

    test('latestVerifyFor does not confuse step 1 with step 11', () {
      final events = [
        AgentEvent(
            kind: AgentEventKind.verify,
            text: 'Step 11 done: Eleventh step',
            details: 'exit ok'),
      ];
      expect(AgentEventLog.latestVerifyFor(events, 1), isNull);
      expect(AgentEventLog.latestVerifyFor(events, 11), isNotNull);
    });
  });

  group('thought separation (Phase 5)', () {
    test('plan / step / tool lines never land in the thought part', () {
      final plan = AgentPlan([
        AgentPlanStep('Create notes.md'),
        AgentPlanStep('Share notes.md'),
      ]);
      final lines = [
        plan.planLine(),
        plan.doneLine(0),
        plan.failedLine(1),
        '↻ Step 2 failed — retrying once: Share notes.md',
        'Used tool [local]: guestShell "ls" → exit=0',
      ];
      for (final line in lines) {
        final parts = splitThoughtTags(line);
        expect(parts.hasThought, isFalse, reason: line);
        expect(parts.answer, line);
      }
    });

    test('a reply with <think> keeps the plan line in the answer', () {
      final plan = AgentPlan([
        AgentPlanStep('Create notes.md'),
        AgentPlanStep('Share notes.md'),
      ]);
      final reply =
          '<think>I should make a plan first.</think>${plan.doneLine(0)}';
      final parts = splitThoughtTags(reply);
      expect(parts.thought, 'I should make a plan first.');
      expect(parts.answer, plan.doneLine(0));
      // The plan/step line is answer content (rendered as a card),
      // never thought content (rendered in ThoughtDisclosure).
      final card = parseAgentCard(parts.answer);
      expect(card!.kind, AgentCardKind.stepDone);
      expect(parseAgentCard(parts.thought), isNull);
    });
  });

  group('ChatBubble task cards (Phase 5 widget)', () {
    Future<void> pumpBubble(
      WidgetTester tester,
      String content,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ChatBubble(
                message: ChatMessage(
                  id: 'm1',
                  chatId: 'c1',
                  role: 'assistant',
                  content: content,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('a plan message renders as a card, not raw text',
        (tester) async {
      final plan = AgentPlan([
        AgentPlanStep('Create notes.md with the shopping list'),
        AgentPlanStep('Share notes.md with the user'),
      ]);
      await pumpBubble(tester, plan.planLine());
      expect(find.text('Plan'), findsOneWidget);
      expect(find.textContaining('Create notes.md with the shopping list'),
          findsOneWidget);
      expect(find.textContaining('Share notes.md with the user'),
          findsOneWidget);
      // The raw header line is gone — no '📋 Plan (2 steps):' text.
      expect(find.textContaining('📋 Plan (2 steps):'), findsNothing);
    });

    testWidgets('a step-done message renders as a status row',
        (tester) async {
      final plan = AgentPlan([AgentPlanStep('Create notes.md')]);
      await pumpBubble(tester, plan.doneLine(0));
      expect(find.textContaining('Step 1 done', findRichText: true),
          findsOneWidget);
      expect(find.textContaining('Create notes.md', findRichText: true),
          findsOneWidget);
    });

    testWidgets('plain text still renders exactly as before',
        (tester) async {
      await pumpBubble(tester, 'Here is your answer in plain text.');
      expect(find.textContaining('Here is your answer in plain text.'),
          findsOneWidget);
      expect(find.text('Plan'), findsNothing);
    });
  });
}
