import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/agent_plan.dart';

/// The 'Word' hallucination (live proof 2026-12-03, fresh chat
/// 2fc4d973 on 1dfe2fa): the plan framed the whole edit around a
/// tool called "Word" that does not exist. All 4 steps emitted
/// valid-JSON calls to "Word", got back `Unknown tool "Word". …`,
/// and were STILL marked "done" — so the model believed the
/// document was open and the content inserted. Nothing was written.
void main() {
  group('AgentPlan.looksFailed on unknown tools', () {
    test('an unknown-tool result is a failed step', () {
      expect(
        AgentPlan.looksFailed(
          'Unknown tool "Word". Available tools: listTools, '
          'wirelessStatus, guestShell, guestWrite, guestRead, '
          'guestList, guestShare, guestWriteDocx, remember, '
          'guestDownload, guestSearch.',
        ),
        isTrue,
      );
    });

    test('a normal tool result is not failed by the new keyword', () {
      expect(AgentPlan.looksFailed('Random Document\nSome text'), isFalse);
      expect(AgentPlan.looksFailed('tapped (120, 300)'), isFalse);
      expect(AgentPlan.looksFailed('exit=0'), isFalse);
    });

    test('the word unknown on a later line does not fail the step', () {
      // looksFailed checks the first line only: a document or a
      // screen dump mentioning an unknown tool is not a failure.
      expect(
        AgentPlan.looksFailed(
            'Read done\nthe unknown tool was mentioned'),
        isFalse,
      );
    });
  });

  group('AgentPlan.isUnknownToolResult / unknownToolName', () {
    test('detects the unknown-tool error and names the tool', () {
      const result =
          'Unknown tool "Word". Available tools: listTools, guestRead.';
      expect(AgentPlan.isUnknownToolResult(result), isTrue);
      expect(AgentPlan.unknownToolName(result), 'Word');
    });

    test('other failures are not unknown-tool results', () {
      expect(AgentPlan.isUnknownToolResult('tap failed'), isFalse);
      expect(AgentPlan.unknownToolName('tap failed'), isNull);
      expect(
        AgentPlan.isUnknownToolResult(
            'Read done\nthe unknown tool was mentioned'),
        isFalse,
      );
    });
  });

  group('AgentPlan.unknownToolNames', () {
    test('a JSON plan hint naming a hallucinated tool is reported', () {
      final plan = AgentPlan.tryParseJson(
        '{"goal": "Edit the file", "steps": ['
        '{"title": "Open the file", "toolHint": "Word"}, '
        '{"title": "Write the report", "toolHint": "guestWriteDocx"}]}',
      );
      expect(plan, isNotNull);
      expect(plan!.unknownToolNames(), ['Word']);
    });

    test('a JSON plan hinting only real tools reports nothing', () {
      final plan = AgentPlan.tryParseJson(
        '{"goal": "Edit the file", "steps": ['
        '{"title": "Read the file", "toolHint": "guestRead"}, '
        '{"title": "Write the report", "toolHint": "guestWriteDocx"}]}',
      );
      expect(plan, isNotNull);
      expect(plan!.unknownToolNames(), isEmpty);
    });

    test('a text plan step naming a Capitalized tool in quotes is reported',
        () {
      final plan = AgentPlan.parse(
        'PLAN:\n1. Use the \'Word\' tool to open random_info.docx\n'
        '2. Write the report into the file',
      );
      expect(plan, isNotNull);
      expect(plan!.unknownToolNames(), ['Word']);
    });

    test('a lowercase quoted word is descriptive, not a tool name', () {
      final plan = AgentPlan.parse(
        'PLAN:\n1. Use the \'file\' tool to open random_info.docx\n'
        '2. Write the report into the file',
      );
      expect(plan, isNotNull);
      expect(plan!.unknownToolNames(), isEmpty);
    });

    test('a quoted real tool name is not reported', () {
      final plan = AgentPlan.parse(
        'PLAN:\n1. Use the \'guestRead\' tool to read random_info.docx\n'
        '2. Write the report into the file',
      );
      expect(plan, isNotNull);
      expect(plan!.unknownToolNames(), isEmpty);
    });

    test('a plan naming no tool reports nothing', () {
      final plan = AgentPlan.parse(
        'PLAN:\n1. Read random_info.docx\n2. Write the report',
      );
      expect(plan, isNotNull);
      expect(plan!.unknownToolNames(), isEmpty);
    });
  });

  group('AgentPlan visible lines carry no emoji', () {
    test('plan, done and failed lines are plain text', () {
      final plan =
          AgentPlan([AgentPlanStep('Do this'), AgentPlanStep('Then that')]);
      final lines = [
        plan.planLine(),
        plan.doneLine(0),
        plan.failedLine(1),
      ];
      for (final line in lines) {
        expect(line, isNot(contains('📋')));
        expect(line, isNot(contains('✓')));
        expect(line, isNot(contains('✗')));
        expect(line, isNot(contains('🔧')));
        expect(line, isNot(contains('🤖')));
        expect(line, isNot(contains('↻')));
        expect(line, isNot(contains('⚠️')));
      }
      expect(plan.planLine(), startsWith('Plan (2 steps):'));
      expect(plan.doneLine(0), 'Step 1 done: Do this');
      expect(plan.failedLine(1), 'Step 2 failed: Then that');
    });
  });
}
