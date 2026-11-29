import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/agent_memory_service.dart';
import 'package:privatelm/services/background_job.dart';
import 'package:privatelm/services/guest_tools.dart';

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
}
