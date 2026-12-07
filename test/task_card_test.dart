import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:privatelm/models/task_run.dart';
import 'package:privatelm/widgets/task_card.dart';

Widget _host(TaskRun run, List<StepTrace> steps) {
  return MaterialApp(
    home: Scaffold(
      body: TaskRunCard(run: run, steps: steps),
    ),
  );
}

TaskRun _run({
  TaskRunStatus status = TaskRunStatus.running,
  String goal = 'Install the package',
}) {
  return TaskRun(
    id: 'tr_1',
    sessionId: 's1',
    goal: goal,
    status: status,
    mode: TaskRunMode.task,
  );
}

StepTrace _step(int index, StepTraceStatus status, {String intent = ''}) {
  return StepTrace(
    taskRunId: 'tr_1',
    stepIndex: index,
    intent: intent.isEmpty ? 'Step ${index + 1}' : intent,
    status: status,
  );
}

void main() {
  setUp(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  testWidgets('running task shows goal, progress counter, and step states',
      (tester) async {
    final run = _run(status: TaskRunStatus.running, goal: 'Set up the server');
    final steps = [
      _step(0, StepTraceStatus.done, intent: 'Check connection'),
      _step(1, StepTraceStatus.doing, intent: 'Install package'),
      _step(2, StepTraceStatus.pending, intent: 'Verify install'),
    ];

    await tester.pumpWidget(_host(run, steps));
    await tester.pump();

    expect(find.text('Set up the server'), findsOneWidget);
    // progress counter: 1 done out of 3
    expect(find.text('1/3'), findsOneWidget);
    // step labels
    expect(find.text('Check connection'), findsOneWidget);
    expect(find.text('Install package'), findsOneWidget);
    expect(find.text('Verify install'), findsOneWidget);
    // status icons present
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_checked_rounded), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_unchecked_rounded), findsOneWidget);
  });

  testWidgets('running task with no steps shows goal and 0/0', (tester) async {
    final run = _run(status: TaskRunStatus.running, goal: 'Do work');
    await tester.pumpWidget(_host(run, const []));
    await tester.pump();

    expect(find.text('Do work'), findsOneWidget);
    expect(find.text('0/0'), findsOneWidget);
  });

  testWidgets('done task collapses to a single summary line', (tester) async {
    final run = _run(status: TaskRunStatus.done, goal: 'Install the package');
    final steps = [
      _step(0, StepTraceStatus.done, intent: 'Check'),
      _step(1, StepTraceStatus.done, intent: 'Install'),
    ];

    await tester.pumpWidget(_host(run, steps));
    await tester.pump();

    // collapsed summary: goal + status + progress in one line
    expect(find.text('Install the package — Done · 2/2'), findsOneWidget);
    // step rows are not shown when collapsed
    expect(find.text('Check'), findsNothing);
    expect(find.text('Install'), findsNothing);
    // no progress counter widget (the expanded one)
    expect(find.text('2/2'), findsNothing);
  });

  testWidgets('failed task collapses to summary line', (tester) async {
    final run = _run(status: TaskRunStatus.failed, goal: 'Run backup');
    final steps = [
      _step(0, StepTraceStatus.done, intent: 'Connect'),
      _step(1, StepTraceStatus.failed, intent: 'Copy'),
    ];

    await tester.pumpWidget(_host(run, steps));
    await tester.pump();

    expect(find.text('Run backup — Failed · 1/2'), findsOneWidget);
    expect(find.text('Connect'), findsNothing);
    expect(find.text('Copy'), findsNothing);
  });

  testWidgets('stopped task collapses to summary line', (tester) async {
    final run = _run(status: TaskRunStatus.stopped, goal: 'Long job');
    final steps = [
      _step(0, StepTraceStatus.done, intent: 'First'),
      _step(1, StepTraceStatus.pending, intent: 'Second'),
    ];

    await tester.pumpWidget(_host(run, steps));
    await tester.pump();

    expect(find.text('Long job — Stopped · 1/2'), findsOneWidget);
    expect(find.text('First'), findsNothing);
  });
}
