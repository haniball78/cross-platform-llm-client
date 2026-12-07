import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/agent_plan.dart';

void main() {
  group('AgentPlan.parse', () {
    test('parses the PLAN: format', () {
      const reply = 'PLAN:\n1. Create notes.md\n2. List the files';
      final plan = AgentPlan.parse(reply);
      expect(plan, isNotNull);
      expect(plan!.steps.length, 2);
      expect(plan.steps[0].text, 'Create notes.md');
      expect(plan.steps[1].text, 'List the files');
    });

    test('accepts a reply that is only numbered lines', () {
      const reply = '1. Dump the screen\n2. Tap Settings';
      final plan = AgentPlan.parse(reply);
      expect(plan, isNotNull);
      expect(plan!.steps.length, 2);
    });

    test('unwraps a fenced plan', () {
      const reply = '```\nPLAN:\n1. One thing\n2. Another thing\n```';
      expect(AgentPlan.parse(reply), isNotNull);
    });

    test('caps at 5 steps', () {
      const reply = 'PLAN:\n1. a\n2. b\n3. c\n4. d\n5. e\n6. f\n7. g';
      final plan = AgentPlan.parse(reply);
      expect(plan, isNotNull);
      expect(plan!.steps.length, AgentPlan.maxSteps);
      expect(plan.steps.last.text, 'e');
    });

    test('a single step is not a plan', () {
      expect(AgentPlan.parse('PLAN:\n1. Just one thing'), isNull);
    });

    test('plain text and tool calls are not plans', () {
      expect(AgentPlan.parse('Sure, I will do that.'), isNull);
      expect(
          AgentPlan.parse('{"tool":"guestList","path":"/home/agent"}'),
          isNull);
      expect(AgentPlan.parse(''), isNull);
    });

    test('long step text is truncated', () {
      final reply = 'PLAN:\n1. ${'x' * 300}\n2. short';
      final plan = AgentPlan.parse(reply);
      expect(plan, isNotNull);
      expect(plan!.steps[0].text.length, AgentPlan.maxStepChars + 1);
      expect(plan.steps[0].text.endsWith('…'), isTrue);
    });

    test('stops at non-numbered text after the steps', () {
      const reply = 'PLAN:\n1. First\n2. Second\nAnd then done.';
      final plan = AgentPlan.parse(reply);
      expect(plan, isNotNull);
      expect(plan!.steps.length, 2);
    });
  });

  group('AgentPlan step state', () {
    AgentPlan twoStepPlan() => AgentPlan([
          AgentPlanStep('First step'),
          AgentPlanStep('Second step'),
        ]);

    test('current starts at step 1, advances as steps finish', () {
      final plan = twoStepPlan();
      expect(plan.currentIndex, 0);
      expect(plan.current!.text, 'First step');
      expect(plan.isComplete, isFalse);
      plan.steps[0].status = AgentPlanStepStatus.done;
      expect(plan.currentIndex, 1);
      plan.steps[1].status = AgentPlanStepStatus.failed;
      expect(plan.isComplete, isTrue);
      expect(plan.current, isNull);
      expect(plan.allDone, isFalse);
    });

    test('allDone is true only when every step is done', () {
      final plan = twoStepPlan();
      plan.steps[0].status = AgentPlanStepStatus.done;
      expect(plan.allDone, isFalse);
      plan.steps[1].status = AgentPlanStepStatus.done;
      expect(plan.allDone, isTrue);
    });

    test('a doing step is still current (retry keeps it)', () {
      final plan = twoStepPlan();
      plan.steps[0].status = AgentPlanStepStatus.doing;
      plan.steps[0].retried = true;
      expect(plan.currentIndex, 0);
      expect(plan.isComplete, isFalse);
    });
  });

  group('AgentPlan visible lines', () {
    test('planLine lists every step', () {
      final plan = AgentPlan(
          [AgentPlanStep('Do this'), AgentPlanStep('Then that')]);
      expect(plan.planLine(), startsWith('Plan (2 steps):'));
      expect(plan.planLine(), contains('1. Do this'));
      expect(plan.planLine(), contains('2. Then that'));
    });

    test('doneLine and failedLine name the step', () {
      final plan = AgentPlan(
          [AgentPlanStep('Do this'), AgentPlanStep('Then that')]);
      expect(plan.doneLine(0), 'Step 1 done: Do this');
      expect(plan.failedLine(1), 'Step 2 failed: Then that');
    });
  });

  group('AgentPlan.looksFailed', () {
    test('tool failure strings count as failed', () {
      expect(AgentPlan.looksFailed('tap failed'), isTrue);
      expect(AgentPlan.looksFailed('guestWrite failed: path is required'),
          isTrue);
      expect(AgentPlan.looksFailed('ERROR: No local model loaded.'), isTrue);
      expect(
          AgentPlan.looksFailed(
              'Screen is empty or the accessibility service cannot read it.'),
          isTrue);
      expect(AgentPlan.looksFailed('nothing matching "Settings" found'),
          isTrue);
      expect(AgentPlan.looksFailed('guestShell failed: no output'), isTrue);
      // The missing-required-arguments failure (2026-12-04 flat-form
      // bug): its first line contains 'failed', so the step is
      // marked failed, not done. No new heuristic needed.
      expect(
          AgentPlan.looksFailed('guestShell failed: missing required '
              'arguments: command (the shell command to run)'),
          isTrue);
    });

    test('native error: results count as failed', () {
      // GuestSession reports dead/timed-out guests with this prefix.
      expect(AgentPlan.looksFailed('error: guest session died (exit=255)'),
          isTrue);
      expect(
          AgentPlan.looksFailed('error: Linux guest is not set up yet'),
          isTrue);
      expect(AgentPlan.looksFailed('error: command timed out after 300s — session restarted'),
          isTrue);
    });

    test('not-enabled / not-available results count as failed', () {
      // A tap with the accessibility service off used to be marked
      // "✓ Step 1 done" (video proof 2026-12-01): the failure text
      // carries neither 'failed' nor 'error:', so it slipped past.
      expect(
          AgentPlan.looksFailed(
              'Accessibility service is not enabled. Enable PrivateLM in Settings → Accessibility first.'),
          isTrue);
      expect(
          AgentPlan.looksFailed(
              'wirelessShell is not available — the phone is not paired.'),
          isTrue);
      expect(
          AgentPlan.looksFailed(
              'guestShare is not available — the Linux guest is not set up yet.'),
          isTrue);
      expect(
          AgentPlan.looksFailed('Command execution is not available.'),
          isTrue);
    });

    test('success strings do not count as failed', () {
      expect(AgentPlan.looksFailed('tapped (120, 300)'), isFalse);
      expect(AgentPlan.looksFailed('clicked "Settings"'), isFalse);
      expect(AgentPlan.looksFailed('Background job started (id: abc).'),
          isFalse);
      expect(AgentPlan.looksFailed('Remembered: likes tea'), isFalse);
    });

    test('a non-zero exit code counts as failed, exit=0 does not', () {
      // C6: a guest command that fails silently (e.g. `grep` with no
      // match exits 1) must fail the step, not be marked done.
      expect(AgentPlan.looksFailed('exit=1\n'), isTrue);
      expect(AgentPlan.looksFailed('exit=127\ncommand not found'),
          isTrue);
      expect(AgentPlan.looksFailed('exit=2\nls: cannot access'), isTrue);
      expect(AgentPlan.looksFailed('exit=0\nWrote notes.md'), isFalse);
      expect(AgentPlan.looksFailed('exit=0'), isFalse);
    });

    test('only the first line is checked', () {
      // A screen dump may show the word 'failed' on screen; the dump
      // itself succeeded, so it must not count as a failed step.
      expect(
          AgentPlan.looksFailed(
              'Screen:\nDownload failed\nSettings'),
          isFalse);
      expect(
          AgentPlan.looksFailed(
              'guestShell failed: command not found\nmore output'),
          isTrue);
      // Same rule for the new keywords: a later line mentioning an
      // unavailable thing does not fail a successful first line.
      expect(
          AgentPlan.looksFailed(
              'Screen:\nBluetooth is not available'),
          isFalse);
    });
  });

  group('AgentPlan.summarizeResult', () {
    test('keeps the first non-empty line', () {
      expect(AgentPlan.summarizeResult('first line\nsecond line'),
          'first line');
      expect(AgentPlan.summarizeResult('\n\n  spaced  line  \nmore'),
          'spaced line');
    });

    test('truncates long results', () {
      final summary = AgentPlan.summarizeResult('x' * 500);
      expect(summary.length, AgentPlan.maxSummaryChars + 1);
      expect(summary.endsWith('…'), isTrue);
    });

    test('collapses whitespace', () {
      expect(AgentPlan.summarizeResult('a   b\t\tc'), 'a b c');
    });

    test('empty result gives an empty summary', () {
      expect(AgentPlan.summarizeResult('   \n  '), '');
    });
  });

  group('AgentPlan.tryParseJson', () {
    test('parses a valid JSON plan with goal and hints', () {
      const reply = '{"goal": "Set up notes", "steps": ['
          '{"id": 1, "title": "Create notes.md", '
          '"doneWhen": "notes.md exists", "toolHint": "guestWrite"}, '
          '{"id": 2, "title": "List the files", "toolHint": "guestList"}]}';
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.goal, 'Set up notes');
      expect(plan.steps.length, 2);
      expect(plan.steps[0].text, 'Create notes.md');
      expect(plan.steps[0].doneWhen, 'notes.md exists');
      expect(plan.steps[0].toolHint, 'guestWrite');
      expect(plan.steps[1].toolHint, 'guestList');
    });

    test('unwraps a fenced json block', () {
      const reply = '```json\n{"goal": "g", "steps": ['
          '{"title": "one"}, {"title": "two"}]}\n```';
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.steps.length, 2);
    });

    test('missing or empty goal is accepted with a null goal', () {
      // Repair (f): a goal-less plan with valid steps is a plan with
      // no goal, like the text path — a goal is never invented.
      final noGoal = AgentPlan.tryParseJson(
          '{"steps": [{"title": "a"}, {"title": "b"}]}');
      expect(noGoal, isNotNull);
      expect(noGoal!.goal, isNull);
      expect(noGoal.steps.length, 2);
      final emptyGoal = AgentPlan.tryParseJson(
          '{"goal": "  ", "steps": [{"title": "a"}, {"title": "b"}]}');
      expect(emptyGoal, isNotNull);
      expect(emptyGoal!.goal, isNull);
    });

    test('a one-step JSON plan is accepted (never shown raw)', () {
      // FIX 1: a model reply that is a JSON plan with a single step
      // used to be rejected here, then displayed as raw JSON in the
      // chat. One step is a plan now.
      final plan = AgentPlan.tryParseJson(
          '{"goal": "g", "steps": [{"title": "only"}]}');
      expect(plan, isNotNull);
      expect(plan!.steps.length, 1);
      expect(plan.planLine(), startsWith('Plan (1 step):'));
    });

    test('zero steps still rejects the plan', () {
      expect(
          AgentPlan.tryParseJson('{"goal": "g", "steps": []}'),
          isNull);
    });

    test('a JSON plan embedded in prose is extracted', () {
      const reply = 'Here is my plan for you:\n'
          '{"goal": "List files", "steps": ['
          '{"title": "List the guest directory", "toolHint": "guestList"}]}'
          '\nLet me know if that works.';
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.goal, 'List files');
      expect(plan.steps.length, 1);
      expect(plan.steps[0].toolHint, 'guestList');
    });

    test('a step without a title rejects the whole plan', () {
      expect(
          AgentPlan.tryParseJson('{"goal": "g", "steps": ['
              '{"title": "ok"}, {"doneWhen": "nothing"}]}'),
          isNull);
    });

    test('malformed JSON and non-JSON text return null, never throw',
        () {
      expect(AgentPlan.tryParseJson('{"goal": "g", "steps": ['),
          isNull);
      expect(AgentPlan.tryParseJson('just some words'), isNull);
      expect(AgentPlan.tryParseJson(''), isNull);
      expect(AgentPlan.tryParseJson('PLAN:\n1. One\n2. Two'), isNull);
    });

    test('caps at 5 steps like the text path', () {
      final steps = List.generate(
          7, (i) => '{"title": "step $i"}').join(',');
      final plan =
          AgentPlan.tryParseJson('{"goal": "g", "steps": [$steps]}');
      expect(plan, isNotNull);
      expect(plan!.steps.length, AgentPlan.maxSteps);
    });

    test('steps default doneWhen and toolHint to null', () {
      final plan = AgentPlan.tryParseJson(
          '{"goal": "g", "steps": [{"title": "a"}, {"title": "b"}]}');
      expect(plan!.steps[0].doneWhen, isNull);
      expect(plan.steps[0].toolHint, isNull);
      expect(plan.goal, 'g');
    });
  });

  group('AgentPlan.tryParseJson repair', () {
    test('(a) trailing commas before } and ] are repaired', () {
      const reply = '{"goal": "Set up notes", "steps": ['
          '{"title": "Create notes.md",}, '
          '{"title": "List the files",},],}';
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.goal, 'Set up notes');
      expect(plan.steps.length, 2);
      expect(plan.steps[0].text, 'Create notes.md');
      expect(plan.steps[1].text, 'List the files');
    });

    test('(a) a comma inside a title is never touched', () {
      const reply = '{"goal": "g", "steps": ['
          '{"title": "Pick a, b, or c"}, {"title": "Done"}]}';
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.steps[0].text, 'Pick a, b, or c');
    });

    test('(b) single-quoted strings become double-quoted', () {
      const reply = "{'goal': 'Set up notes', 'steps': ["
          "{'title': 'Create notes.md', 'doneWhen': 'notes.md exists', "
          "'toolHint': 'guestWrite'}, {'title': 'List the files'}]}";
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.goal, 'Set up notes');
      expect(plan.steps.length, 2);
      expect(plan.steps[0].text, 'Create notes.md');
      expect(plan.steps[0].doneWhen, 'notes.md exists');
      expect(plan.steps[0].toolHint, 'guestWrite');
    });

    test('(b) an apostrophe inside a double-quoted title is kept', () {
      const reply = '{"goal": "g", "steps": ['
          '{"title": "Check it\'s done"}, {"title": "Done"}]}';
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.steps[0].text, "Check it's done");
    });

    test('(b) an escaped apostrophe inside single quotes is kept', () {
      const reply = "{'goal': 'g', 'steps': ["
          "{'title': 'Check it\\'s done'}, {'title': 'Done'}]}";
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.steps[0].text, "Check it's done");
    });

    test('(c) unquoted keys are quoted', () {
      const reply = '{goal: "Set up notes", steps: ['
          '{title: "Create notes.md", toolHint: "guestWrite"}, '
          '{title: "List the files"}]}';
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.goal, 'Set up notes');
      expect(plan.steps[0].text, 'Create notes.md');
      expect(plan.steps[0].toolHint, 'guestWrite');
    });

    test('(c) a {word: inside a title is never touched', () {
      const reply = '{"goal": "g", "steps": ['
          '{"title": "Use {a: b} syntax"}, {"title": "Done"}]}';
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.steps[0].text, 'Use {a: b} syntax');
    });

    test('(d) a missing final } is appended', () {
      const reply = '{"goal": "g", "steps": ['
          '{"title": "Create notes.md"}, {"title": "List the files"}]';
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.steps.length, 2);
    });

    test('(d) missing ]} are appended, trailing prose dropped', () {
      const reply = '{"goal": "g", "steps": ['
          '{"title": "Create notes.md"}, {"title": "List the files"}'
          '\nLet me know if that works.';
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.steps.length, 2);
    });

    test('(d) cut off mid-step returns null, never a partial plan', () {
      expect(
          AgentPlan.tryParseJson('{"goal": "g", "steps": ['
              '{"title": "Create notes.md"}, {"title": "List the fi'),
          isNull);
    });

    test('(d) cut off mid-string returns null', () {
      expect(
          AgentPlan.tryParseJson('{"goal": "g", "steps": ['
              '{"title": "Create notes.md"}, {"title": "List the '),
          isNull);
    });

    test('(e) steps as plain strings become step titles', () {
      const reply = '{"goal": "Set up notes", "steps": ['
          '"Create notes.md", "List the files"]}';
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.goal, 'Set up notes');
      expect(plan.steps.length, 2);
      expect(plan.steps[0].text, 'Create notes.md');
      expect(plan.steps[1].text, 'List the files');
      expect(plan.steps[0].doneWhen, isNull);
      expect(plan.steps[0].toolHint, isNull);
    });

    test('(e) a non-string, non-map step still rejects the plan', () {
      expect(
          AgentPlan.tryParseJson('{"goal": "g", "steps": ['
              '"Create notes.md", 42]}'),
          isNull);
    });

    test('(f) a missing goal is accepted with a null goal', () {
      final plan = AgentPlan.tryParseJson(
          '{"steps": [{"title": "a"}, {"title": "b"}]}');
      expect(plan, isNotNull);
      expect(plan!.goal, isNull);
      expect(plan.steps.length, 2);
    });

    test('a step map without a title still rejects the plan', () {
      expect(
          AgentPlan.tryParseJson('{"goal": "g", "steps": ['
              '"ok", {"doneWhen": "nothing"}]}'),
          isNull);
    });

    test('a tool call carrying a "steps" array is never a plan', () {
      // A confused model echoing plan fields into a tool call must
      // still execute as a call: the relaxed plain-string-steps
      // reading must not adopt it as a plan.
      expect(
          AgentPlan.tryParseJson('{"tool":"guestWriteDocx",'
              '"path":"notes.docx","title":"T",'
              '"paragraphs":["Short report."],'
              '"steps":["Read the file","Write the report"]}'),
          isNull);
    });

    test('garbage text with no steps still returns null', () {
      expect(AgentPlan.tryParseJson('just some words { and }'), isNull);
      expect(AgentPlan.tryParseJson('{"tool":"guestList"}'), isNull);
      expect(
          AgentPlan.tryParseJson(
              '{"goal": "g", "steps": "not a list"}'),
          isNull);
    });

    test('combined garble: single quotes + trailing comma + '
        'missing closer', () {
      const reply = "{'goal': 'Set up notes', 'steps': ["
          "{'title': 'Create notes.md',}, {'title': 'List the files',},]";
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.goal, 'Set up notes');
      expect(plan.steps.length, 2);
      expect(plan.steps[0].text, 'Create notes.md');
    });

    test('a repaired plan keeps its tool hints exactly', () {
      const reply = '{"goal": "Edit the file", "steps": ['
          '{"title": "Open the file", "toolHint": "guestRead",}, '
          '{"title": "Write the report", "toolHint": "guestWriteDocx",},],}';
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.steps[0].toolHint, 'guestRead');
      expect(plan.steps[1].toolHint, 'guestWriteDocx');
      expect(plan.unknownToolNames(), isEmpty);
    });

    test('a repaired plan still flags an invented tool hint', () {
      const reply = '{"goal": "Edit the file", "steps": ['
          '{"title": "Open the file", "toolHint": "Word",}, '
          '{"title": "Write the report", "toolHint": "guestWriteDocx",},],}';
      final plan = AgentPlan.tryParseJson(reply);
      expect(plan, isNotNull);
      expect(plan!.unknownToolNames(), ['Word']);
    });
  });

  group('AgentPlanStep', () {
    test('doneWhen and toolHint default to null', () {
      final step = AgentPlanStep('Do the thing');
      expect(step.doneWhen, isNull);
      expect(step.toolHint, isNull);
      expect(step.status, AgentPlanStepStatus.pending);
    });
  });

  group('IntentRouter.classify', () {
    test('questions and greetings are chat', () {
      expect(IntentRouter.classify('What is proot?'),
          AgentIntent.chat);
      expect(IntentRouter.classify('Hello, how are you?'),
          AgentIntent.chat);
      expect(IntentRouter.classify('Explain how apt works'),
          AgentIntent.chat);
      expect(IntentRouter.classify(''), AgentIntent.chat);
    });

    test('multi-step requests are tasks', () {
      expect(
          IntentRouter.classify(
              'Create notes.md and then list the files'),
          AgentIntent.task);
      expect(
          IntentRouter.classify(
              'First install python3, then run the script'),
          AgentIntent.task);
      expect(
          IntentRouter.classify(
              'Do this:\n1. Open Settings\n2. Tap About'),
          AgentIntent.task);
    });

    test('single clear actions are tools', () {
      expect(IntentRouter.classify('Tap the Settings button'),
          AgentIntent.tool);
      expect(IntentRouter.classify('Run ls in the guest'),
          AgentIntent.tool);
      expect(IntentRouter.classify('Take a screenshot'),
          AgentIntent.tool);
    });

    test('long work is background', () {
      expect(
          IntentRouter.classify(
              'Run apt-get update in the background'),
          AgentIntent.background);
      expect(
          IntentRouter.classify(
              'Download the big file and keep running'),
          AgentIntent.background);
    });
  });

  group('StepVerifier.verify', () {
    test('a failed tool result is not verified, with a reason', () {
      final v = StepVerifier.verify(
          toolResult: 'guestShell failed: no output');
      expect(v.verified, isFalse);
      expect(v.reason, contains('tool failed'));
    });

    test('exit ok verifies, with an exit reason', () {
      final v =
          StepVerifier.verify(toolResult: 'exit=0\nWrote notes.md');
      expect(v.verified, isTrue);
      expect(v.reason, 'exit ok');
    });

    test('a met doneWhen is reported as met', () {
      final v = StepVerifier.verify(
        toolResult: 'exit=0\nWrote notes.md (123 bytes)',
        doneWhen: 'notes.md exists',
      );
      expect(v.verified, isTrue);
      expect(v.reason, contains('doneWhen met'));
    });

    test('an unconfirmed doneWhen never fails a good exit', () {
      final v = StepVerifier.verify(
        toolResult: 'exit=0',
        doneWhen: 'notes.md exists',
      );
      expect(v.verified, isTrue);
      expect(v.reason, contains('not directly confirmed'));
    });

    test('a non-zero exit never verifies, even silently', () {
      final v = StepVerifier.verify(toolResult: 'exit=2\n');
      expect(v.verified, isFalse);
      expect(v.reason, contains('tool failed'));
    });

    test('a failed tool never verifies even with a doneWhen', () {
      final v = StepVerifier.verify(
        toolResult: 'error: guest session died',
        doneWhen: 'notes.md exists',
      );
      expect(v.verified, isFalse);
    });
  });
}
