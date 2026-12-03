import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/models/task_run.dart';
import 'package:privatelm/services/agent_events.dart';
import 'package:privatelm/services/agent_memory_service.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/background_job.dart';
import 'package:privatelm/services/context_builder.dart';
import 'package:privatelm/services/guest_tools.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/memory_facts.dart';
import 'package:privatelm/services/tool_availability.dart';
import 'package:privatelm/services/tool_registry.dart';

void main() {
  group('AgentMemoryStore.addFact', () {
    test('stores a trimmed fact', () {
      final next = AgentMemoryStore.addFact([], '  likes dark mode  ');
      expect(next, ['likes dark mode']);
    });

    test('empty facts are rejected', () {
      expect(AgentMemoryStore.addFact([], '   '), isEmpty);
      expect(AgentMemoryStore.addFact(['a'], ''), ['a']);
    });

    test('facts over 200 chars are rejected', () {
      final long = 'x' * 201;
      expect(AgentMemoryStore.addFact([], long), isEmpty);
      expect(AgentMemoryStore.addFact([], 'x' * 200).length, 1);
    });

    test('duplicates are skipped case-insensitively', () {
      final once = AgentMemoryStore.addFact([], 'Likes Tea');
      final twice = AgentMemoryStore.addFact(once, 'likes tea');
      expect(twice, ['Likes Tea']);
    });

    test('cap is 50, oldest drops off', () {
      var facts = <String>[];
      for (var i = 0; i < 55; i++) {
        facts = AgentMemoryStore.addFact(facts, 'fact $i');
      }
      expect(facts.length, 50);
      expect(facts.first, 'fact 5');
      expect(facts.last, 'fact 54');
    });

    test('secrets are masked before storing', () {
      final next = AgentMemoryStore.addFact(
          [], 'my key is sk-abcdefgh12345678 done');
      expect(next.single, contains('sk-[REDACTED]'));
      expect(next.single, isNot(contains('abcdefgh')));
    });

    test('removeAt drops the right fact, ignores bad indexes', () {
      const facts = ['a', 'b', 'c'];
      expect(AgentMemoryStore.removeAt(facts, 1), ['a', 'c']);
      expect(AgentMemoryStore.removeAt(facts, 5), facts);
      expect(AgentMemoryStore.removeAt(facts, -1), facts);
    });
  });

  group('AgentMemoryStore.memorySection', () {
    test('empty facts give an empty section', () {
      expect(AgentMemoryStore.memorySection([]), '');
    });

    test('facts are listed as bullets', () {
      final section =
          AgentMemoryStore.memorySection(['likes tea', 'lives in Ankara']);
      expect(section, startsWith('What you remember:'));
      expect(section, contains('- likes tea'));
      expect(section, contains('- lives in Ankara'));
    });
  });

  group('shellQuote', () {
    test('wraps in single quotes', () {
      expect(shellQuote('abc'), "'abc'");
    });

    test('escapes embedded single quotes', () {
      expect(shellQuote("a'b"), "'a'\"'\"'b'");
    });
  });

  group('GuestDownloadArgs.validate', () {
    test('rejects empty and non-http(s) urls', () {
      expect(GuestDownloadArgs.validate('', '/home/agent/f.zip'),
          isNotNull);
      expect(GuestDownloadArgs.validate(
          'ftp://example.com/f.zip', '/home/agent/f.zip'), isNotNull);
      expect(GuestDownloadArgs.validate(
          'example.com/f.zip', '/home/agent/f.zip'), isNotNull);
    });

    test('rejects escaping and non-writable paths', () {
      expect(
          GuestDownloadArgs.validate(
              'https://example.com/f.zip', '/etc/passwd'),
          isNotNull);
      expect(
          GuestDownloadArgs.validate('https://example.com/f.zip',
              '/home/agent/../../etc/x'),
          isNotNull);
    });

    test('accepts https urls under writable roots', () {
      expect(
          GuestDownloadArgs.validate(
              'https://example.com/f.zip', 'f.zip'),
          isNull);
      expect(
          GuestDownloadArgs.validate('http://example.com/f.zip',
              '/shared/f.zip'),
          isNull);
    });
  });

  group('GuestDownloadArgs.buildCommand', () {
    test('uses curl with limits and prints sha + size', () {
      final cmd = GuestDownloadArgs.buildCommand(
          'https://example.com/f.zip', '/home/agent/f.zip');
      expect(cmd, contains('curl -L --fail --max-time 60'));
      expect(cmd, contains('--max-filesize 104857600'));
      expect(cmd, contains("'https://example.com/f.zip'"));
      expect(cmd, contains("'/home/agent/f.zip'"));
      expect(cmd, contains('sha256sum'));
      expect(cmd, contains('SIZE:'));
    });
  });

  group('GuestDownloadArgs.parseResult', () {
    const sha =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

    test('success returns size and sha prefix', () {
      final result = GuestDownloadArgs.parseResult(
        'exit=0\n$sha  /home/agent/f.zip\nSIZE:12345',
        '/home/agent/f.zip',
      );
      expect(result,
          'Downloaded /home/agent/f.zip (12345 bytes, sha256 0123456789abcdef…)');
    });

    test('over-limit is reported plainly', () {
      final result = GuestDownloadArgs.parseResult(
        'exit=3\nOVER_LIMIT',
        '/home/agent/f.zip',
      );
      expect(result, contains('over the 100 MB limit'));
    });

    test('curl failures name the exit code', () {
      final result = GuestDownloadArgs.parseResult(
        'exit=6\ncurl: (6) Could not resolve host',
        '/home/agent/f.zip',
      );
      expect(result, contains('exit 6'));
    });

    test('missing verification lines are an error', () {
      final result = GuestDownloadArgs.parseResult(
        'exit=0\n',
        '/home/agent/f.zip',
      );
      expect(result, contains('could not verify'));
    });
  });

  group('GuestSearchArgs', () {
    test('validate rejects empty and over-long queries', () {
      expect(GuestSearchArgs.validate('', '/home/agent'), isNotNull);
      expect(GuestSearchArgs.validate('x' * 201, '/home/agent'),
          isNotNull);
      expect(GuestSearchArgs.validate('TODO', '/home/agent'), isNull);
    });

    test('buildCommand greps case-insensitively with caps', () {
      final cmd =
          GuestSearchArgs.buildCommand('TODO', '/home/agent');
      expect(cmd, contains('grep -r -i -n'));
      expect(cmd, contains('--binary-files=without-match'));
      expect(cmd, contains("'TODO'"));
      expect(cmd, contains("'/home/agent'"));
      expect(cmd, contains('head -n 20'));
      expect(cmd, contains('cut -c1-200'));
    });

    test('formatResults caps lines and truncates long ones', () {
      final many = List.generate(25, (i) => '/home/agent/a.txt:$i: hit')
          .join('\n');
      final out =
          GuestSearchArgs.formatResults(many, '/home/agent').split('\n');
      expect(out.length, 20);
      final long = 'x' * 300;
      final one = GuestSearchArgs.formatResults(long, '/home/agent');
      expect(one.length, 200);
    });

    test('formatResults reports no matches', () {
      expect(GuestSearchArgs.formatResults('', '/home/agent'),
          contains('no matches'));
      expect(GuestSearchArgs.formatResults('\n\n', '/home/agent'),
          contains('no matches'));
    });
  });

  group('BackgroundJob', () {
    test('toMap/fromMap round-trips', () {
      const job = BackgroundJob(
        id: '1-1',
        command: 'sleep 5',
        status: BackgroundJob.done,
        exitCode: 0,
        outputTail: 'ok',
        startedAtMs: 100,
        finishedAtMs: 200,
      );
      final back = BackgroundJob.fromMap(job.toMap());
      expect(back.id, '1-1');
      expect(back.command, 'sleep 5');
      expect(back.status, 'done');
      expect(back.exitCode, 0);
      expect(back.outputTail, 'ok');
      expect(back.startedAtMs, 100);
      expect(back.finishedAtMs, 200);
    });

    test('fromMap tolerates missing fields', () {
      final job = BackgroundJob.fromMap({'id': 'x', 'command': 'ls'});
      expect(job.status, BackgroundJob.failed);
      expect(job.exitCode, isNull);
      expect(job.outputTail, '');
    });

    test('canTransition allows only legal moves', () {
      expect(
          BackgroundJob.canTransition(
              BackgroundJob.queued, BackgroundJob.running),
          isTrue);
      expect(
          BackgroundJob.canTransition(
              BackgroundJob.queued, BackgroundJob.failed),
          isTrue);
      expect(
          BackgroundJob.canTransition(
              BackgroundJob.queued, BackgroundJob.done),
          isFalse);
      expect(
          BackgroundJob.canTransition(
              BackgroundJob.running, BackgroundJob.done),
          isTrue);
      expect(
          BackgroundJob.canTransition(
              BackgroundJob.running, BackgroundJob.failed),
          isTrue);
      expect(
          BackgroundJob.canTransition(
              BackgroundJob.running, BackgroundJob.queued),
          isFalse);
      expect(
          BackgroundJob.canTransition(
              BackgroundJob.done, BackgroundJob.failed),
          isFalse);
      expect(
          BackgroundJob.canTransition(
              BackgroundJob.failed, BackgroundJob.running),
          isFalse);
    });

    test('truncateTail keeps the last 4000 chars', () {
      final long = 'x' * 5000;
      final tail = BackgroundJob.truncateTail(long);
      expect(tail.length, 4000);
      expect(BackgroundJob.truncateTail('short'), 'short');
    });

    test('prune drops oldest finished jobs past the cap', () {
      final jobs = List.generate(
        60,
        (i) => BackgroundJob(
          id: '$i',
          command: 'cmd $i',
          status: BackgroundJob.done,
        ),
      );
      final pruned = BackgroundJob.prune(jobs);
      expect(pruned.length, 50);
      expect(pruned.first.id, '10');
    });

    test('prune keeps queued and running jobs', () {
      final jobs = <BackgroundJob>[
        const BackgroundJob(
            id: 'q', command: 'c', status: BackgroundJob.queued),
        ...List.generate(
          55,
          (i) => BackgroundJob(
            id: 'd$i',
            command: 'c',
            status: BackgroundJob.done,
          ),
        ),
      ];
      final pruned = BackgroundJob.prune(jobs);
      expect(pruned.any((j) => j.id == 'q'), isTrue);
      expect(pruned.length, 50);
    });

    test('statusLabel is plain', () {
      expect(
          const BackgroundJob(
                  id: '1', command: 'c', status: BackgroundJob.queued)
              .statusLabel,
          'Queued');
      expect(
          const BackgroundJob(
                  id: '1', command: 'c', status: BackgroundJob.running)
              .statusLabel,
          'Running');
      expect(
          const BackgroundJob(
                  id: '1', command: 'c', status: BackgroundJob.done)
              .statusLabel,
          'Done');
      expect(
          const BackgroundJob(
                  id: '1', command: 'c', status: BackgroundJob.failed)
              .statusLabel,
          'Failed');
    });
  });

  group('AgentEventLog', () {
    test('records events in order', () {
      final log = AgentEventLog();
      log.add(AgentEvent(kind: AgentEventKind.note, text: 'first'));
      log.add(AgentEvent(
          kind: AgentEventKind.tool, text: 'tap 1,2', tool: 'tap'));
      expect(log.length, 2);
      expect(log.events.first.text, 'first');
      expect(log.events.last.text, 'tap 1,2');
    });

    test('caps at the constant, oldest drops off', () {
      final log = AgentEventLog();
      for (var i = 0; i < 205; i++) {
        log.add(AgentEvent(kind: AgentEventKind.note, text: 'event $i'));
      }
      expect(log.length, AppConstants.agentEventMaxEvents);
      expect(log.events.first.text, 'event 5');
      expect(log.events.last.text, 'event 204');
    });

    test('clear empties the log', () {
      final log = AgentEventLog();
      log.add(AgentEvent(kind: AgentEventKind.note, text: 'x'));
      log.clear();
      expect(log.isEmpty, isTrue);
      expect(log.length, 0);
    });

    test('counters: calls, results, failures, duration', () {
      final log = AgentEventLog();
      log.add(AgentEvent(
          kind: AgentEventKind.tool,
          text: 'tap 1,2',
          tool: 'tap',
          round: 1));
      log.add(AgentEvent(
          kind: AgentEventKind.tool,
          text: 'tap: tapped (1.0, 2.0)',
          tool: 'tap',
          round: 1,
          durationMs: 120,
          failed: false));
      log.add(AgentEvent(
          kind: AgentEventKind.tool,
          text: 'guestShell "ls"',
          tool: 'guestShell',
          round: 2));
      log.add(AgentEvent(
          kind: AgentEventKind.tool,
          text: 'guestShell: guestShell failed: no output',
          tool: 'guestShell',
          round: 2,
          durationMs: 300,
          failed: true));
      expect(log.toolCallCount, 2);
      expect(log.toolResultCount, 2);
      expect(log.failureCount, 1);
      expect(log.totalDurationMs, 420);
    });

    test('lastPlan returns the latest plan event, or null', () {
      final log = AgentEventLog();
      expect(log.lastPlan, isNull);
      log.add(AgentEvent(
        kind: AgentEventKind.plan,
        text: 'Plan created: 2 steps',
        details: '📋 Plan (2 steps):\n1. a\n2. b',
      ));
      log.add(AgentEvent(kind: AgentEventKind.note, text: 'x'));
      expect(log.lastPlan?.text, 'Plan created: 2 steps');
      expect(log.lastPlan?.details, contains('1. a'));
    });
  });

  group('ResultNormalizer', () {
    test('success results are ok with a first-line summary', () {
      final r = ResultNormalizer.normalize('tapped (120, 300)');
      expect(r.ok, isTrue);
      expect(r.summary, 'tapped (120, 300)');
      expect(r.evidence, 'tapped (120, 300)');
    });

    test('ERROR prefix is a failure', () {
      final r = ResultNormalizer.normalize('ERROR: No local model loaded.');
      expect(r.ok, isFalse);
      expect(r.summary, startsWith('ERROR'));
    });

    test('native error: prefix is a failure', () {
      final r =
          ResultNormalizer.normalize('error: guest session died (exit=255)');
      expect(r.ok, isFalse);
      expect(r.evidence, 'error: guest session died (exit=255)');
    });

    test('failed first line is a failure', () {
      final r = ResultNormalizer.normalize('guestShell failed: no output');
      expect(r.ok, isFalse);
      expect(r.summary, 'guestShell failed: no output');
    });

    test('exit= code is the evidence', () {
      final r = ResultNormalizer.normalize('exit=0\nhello\nworld');
      expect(r.ok, isTrue);
      expect(r.evidence, 'exit=0');
      expect(r.summary, 'exit=0');
    });

    test('long first lines are capped in the summary', () {
      final r = ResultNormalizer.normalize('x' * 500);
      expect(r.ok, isTrue);
      expect(r.summary.length, lessThanOrEqualTo(201));
      expect(r.summary, endsWith('…'));
    });
  });

  group('TaskRun', () {
    test('toMap/fromMap round-trip preserves everything', () {
      final run = TaskRun(
        id: 'tr_1',
        sessionId: 's1',
        goal: 'Set up notes',
        status: TaskRunStatus.running,
        mode: TaskRunMode.task,
        steps: [
          const StepTrace(
            taskRunId: 'tr_1',
            stepIndex: 0,
            intent: 'Create notes.md',
            tool: 'guestWrite',
            argsSummary: 'guestWrite notes.md',
            resultSummary: 'Wrote notes.md',
            status: StepTraceStatus.done,
            durationMs: 120,
            retryCount: 0,
          ),
          const StepTrace(
            taskRunId: 'tr_1',
            stepIndex: 1,
            intent: 'List the files',
            tool: 'guestList',
            status: StepTraceStatus.failed,
            durationMs: 50,
            retryCount: 1,
          ),
        ],
      );
      final back = TaskRun.fromMap(run.toMap());
      expect(back.id, 'tr_1');
      expect(back.sessionId, 's1');
      expect(back.goal, 'Set up notes');
      expect(back.status, TaskRunStatus.running);
      expect(back.mode, TaskRunMode.task);
      expect(back.steps.length, 2);
      expect(back.steps[0].tool, 'guestWrite');
      expect(back.steps[0].resultSummary, 'Wrote notes.md');
      expect(back.steps[1].status, StepTraceStatus.failed);
      expect(back.steps[1].retryCount, 1);
    });

    test('copyWith updates status and keeps the rest', () {
      final run = TaskRun(
        id: 'tr_2',
        sessionId: 's1',
        goal: 'Do the thing',
      );
      expect(run.status, TaskRunStatus.running);
      final done = run.copyWith(status: TaskRunStatus.done);
      expect(done.status, TaskRunStatus.done);
      expect(done.id, run.id);
      expect(done.goal, run.goal);
      expect(done.mode, run.mode);
    });

    test('StepTrace defaults are pending with no tool yet', () {
      const trace = StepTrace(
        taskRunId: 'tr_3',
        stepIndex: 0,
        intent: 'First step',
      );
      expect(trace.status, StepTraceStatus.pending);
      expect(trace.tool, '');
      expect(trace.durationMs, 0);
      expect(trace.retryCount, 0);
      final updated = trace.copyWith(
        tool: 'guestShell',
        status: StepTraceStatus.done,
        durationMs: 42,
      );
      expect(updated.tool, 'guestShell');
      expect(updated.status, StepTraceStatus.done);
      expect(updated.durationMs, 42);
      expect(updated.intent, 'First step');
    });

    test('fromMap tolerates missing fields', () {
      final run = TaskRun.fromMap({'id': 'tr_4'});
      expect(run.sessionId, '');
      expect(run.goal, '');
      expect(run.status, TaskRunStatus.running);
      expect(run.steps, isEmpty);
    });
  });

  group('ToolRegistry — remember', () {
    test('the definition is general, not preference-only', () {
      // The memory fix: the definition must cover ANY fact worth
      // remembering — user, project, decision, preference,
      // constraint — and explicitly tell the model to call the tool
      // instead of only replying.
      final definition = ToolRegistry.byName('remember')!;
      expect(definition.line, contains('"tool":"remember"'));
      expect(definition.line, contains('call this tool'));
      expect(definition.line, contains('instead of only replying'));
      for (final kind in [
        'project',
        'decision',
        'preference',
        'constraint',
      ]) {
        expect(definition.line, contains(kind));
      }
      // Nothing is saved automatically — the definition instructs,
      // the model still decides.
      expect(definition.line, isNot(contains('automatic')));
    });

    test('hidden when memory is off, listed when on', () {
      const off = ToolAvailability(memoryEnabled: false);
      expect(
        ToolRegistry.available(off).map((d) => d.name),
        isNot(contains('remember')),
      );
      const on = ToolAvailability(memoryEnabled: true);
      expect(
        ToolRegistry.available(on).map((d) => d.name),
        contains('remember'),
      );
    });
  });

  group('memory end to end (remember → retrieve → prompt)', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('memory_e2e_test');
      Hive.init(dir.path);
      final hive = await HiveService().init();
      Get.put(hive);
      Get.put(AgentMemoryService());
    });

    tearDown(() async {
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
    });

    test('a remembered fact is in the next run prompt, all facts',
        () async {
      final memory = Get.find<AgentMemoryService>();
      final agent = AgentService();

      // The model calls the remember tool…
      final result = await agent.executeTool({
        'tool': 'remember',
        'fact': 'the user likes tea',
      });
      expect(result, startsWith('Remembered:'));
      expect(memory.facts, contains('the user likes tea'));

      // …a project fact stores with its type…
      final saved = await memory.remember(
        'the project uses SQLite for storage',
        type: MemoryFactType.project,
      );
      expect(saved, isTrue);
      expect(memory.factObjects.last.type, MemoryFactType.project);

      // …and the next agent run's system prompt carries ALL stored
      // facts — no ranking, no subset, no query needed.
      final prompt = AgentService.withMemory('sys', memory);
      expect(prompt, contains('What you remember:'));
      expect(prompt, contains('the user likes tea'));
      expect(prompt, contains('the project uses SQLite for storage'));

      // …and the same prompt is what plain chat builds: a fact saved
      // in one run is answerable from in a later run.
      final packet = ContextBuilder.build(
        systemPrompt: prompt,
        history: const [],
      );
      expect(packet.systemPrompt, contains('the user likes tea'));
      expect(packet.systemPrompt,
          contains('the project uses SQLite for storage'));
    });

    test('more than seven facts are all injected, no cap', () async {
      final memory = Get.find<AgentMemoryService>();
      for (var i = 0; i < 10; i++) {
        await memory.remember('fact number $i');
      }
      expect(memory.facts.length, 10);
      final prompt = AgentService.withMemory('sys', memory);
      for (var i = 0; i < 10; i++) {
        expect(prompt, contains('fact number $i'));
      }
    });

    test('memory off injects nothing', () async {
      final memory = Get.find<AgentMemoryService>();
      await memory.remember('the user likes tea');
      await memory.setEnabled(false);
      expect(AgentService.withMemory('sys', memory), 'sys');
    });

    test('remember is rejected with a clear message when off',
        () async {
      final memory = Get.find<AgentMemoryService>();
      final agent = AgentService();
      await memory.setEnabled(false);

      final result = await agent.executeTool({
        'tool': 'remember',
        'fact': 'the project uses SQLite for storage',
      });
      expect(result, contains('Agent memory is off'));
      expect(memory.facts, isEmpty);
    });

    test('the session summary reaches the prompt packet', () async {
      final memory = Get.find<AgentMemoryService>();
      await memory.updateSummary(
        sessionId: 's1',
        recentTurns: const [
          {'role': 'user', 'content': 'Create notes.md'},
          {'role': 'assistant', 'content': 'Done'},
        ],
        completedSteps: const ['Create notes.md'],
      );

      final summary = memory.summaryTextFor('s1');
      expect(summary, contains('Create notes.md'));

      final packet = ContextBuilder.build(
        systemPrompt: 'sys',
        history: const [],
        sessionSummary: summary,
      );
      expect(packet.systemPrompt, contains('Session summary:'));
      expect(packet.systemPrompt, contains('Create notes.md'));
    });
  });
}
