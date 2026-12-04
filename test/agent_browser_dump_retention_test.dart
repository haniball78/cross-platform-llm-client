import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/guest_browser_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

import 'fake_cdp_server.dart';

/// Scripted brain that returns the queued replies in order and records
/// every prompt it receives. The replies list is mutable so one test
/// can queue the next run's replies after the previous run ends —
/// the retained dump lives on the [AgentService] across runs, and the
/// test proves it by what the next run's step prompt contains.
class _RecordingBrain extends InferenceService {
  _RecordingBrain();

  final List<String> replies = [];
  final prompts = <String>[];
  var _next = 0;

  @override
  Future<String> generate({
    required String prompt,
    String? systemPrompt,
    List<Map<String, String>>? conversationHistory,
    String source = 'chat',
    String? imagePath,
    String? audioPath,
    int? maxTokens,
    List<String> stopSequences = const [],
    void Function(String token)? onToken,
  }) async {
    prompts.add(prompt);
    if (_next >= replies.length) return 'Done.';
    return replies[_next++];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  group('browser dump retention across runs', () {
    late Directory dir;
    late FakeCdpServer server;
    late GuestBrowserService browser;
    late _RecordingBrain brain;
    late AgentService agent;

    Future<String> launchingShell(String command, {int timeout = 30}) async {
      if (command.contains('command -v')) {
        return 'exit=0\n/usr/bin/chromium-browser';
      }
      if (command.contains('--version')) {
        return 'exit=0\nChromium 107.0.5304.62 Ubuntu';
      }
      if (command.contains('nohup')) return 'exit=0\n1234';
      return 'exit=0\n';
    }

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('dump_retention_test');
      Hive.init(dir.path);
      final hive = await HiveService().init();
      Get.put(hive);
      server = await FakeCdpServer.start();
      browser = GuestBrowserService(
        guestShell: launchingShell,
        httpGet: (uri) async => server.responseFor(uri),
        cdpPort: server.port,
      );
      await browser.ensureStarted();
      Get.put<GuestBrowserService>(browser);
      brain = _RecordingBrain();
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        switch (call.method) {
          case 'agentGuestSetupStatus':
            return {'state': 'ready', 'packagesInstalled': true};
          case 'agentAccessibilityEnabled':
            return false;
          case 'agentWirelessStatus':
            return {
              'wirelessDebugging': false,
              'adbTcpPort': 0,
              'paired': false,
              'guid': '',
            };
          default:
            return null;
        }
      });
      agent = AgentService();
    });

    tearDown(() async {
      await server.close();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, null);
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
    });

    /// Runs one agent run on the shared [agent] and returns the
    /// prompts it sent in this run only, plus the loop result.
    Future<({List<String> prompts, ToolLoopResult result})> run(
      List<String> replies,
      String request,
    ) async {
      final from = brain.prompts.length;
      brain.replies.addAll(replies);
      final result = await agent.runToolLoop(
        history: const [
          {'role': 'user', 'content': 'Open example.com'},
        ],
        lastUserText: request,
        systemPrompt: 'sys',
      );
      return (
        prompts: brain.prompts.sublist(from),
        result: result,
      );
    }

    /// The fake page has four elements: More information (click at
    /// 70,29), Sign in (230,29), Search the web (110,72),
    /// About (325,29).
    const dumpPlan =
        '{"goal": "Dump the example.com page in two batches", "steps": '
        '[{"id": 1, "title": "Dump the first two elements", '
        '"doneWhen": "first batch listed", "toolHint": "guestBrowserDump"}, '
        '{"id": 2, "title": "Dump the next two elements", '
        '"doneWhen": "second batch listed", "toolHint": "guestBrowserDump"}]}';
    const dumpFirst =
        '{"tool":"guestBrowserDump","offset":0,"limit":2}';
    // String args: the offset/limit parser must accept quoted
    // numbers too (the model sometimes quotes them).
    const dumpSecond =
        '{"tool":"guestBrowserDump","offset":"2","limit":"2"}';
    const clickAboutPlan =
        '{"goal": "Click the About link", "steps": [{"id": 1, '
        '"title": "Click the About link", '
        '"doneWhen": "About page open", "toolHint": "guestBrowserClick"}]}';
    const clickAbout =
        '{"tool":"guestBrowserClick","x":325,"y":29}';

    test('two dump chunks accumulate and the next run clicks '
        'coordinates from the second chunk', () async {
      // Live proof 2026-12-04 (test #3, runs 3–4): the dump's
      // element lines never reached the next run — the stored tool
      // line is a one-line summary and retainedRead keeps only
      // guestRead. The click step planned fine and then emitted
      // nothing: the model had no coordinates to copy.
      final run1 = await run([
        dumpPlan,
        dumpFirst,
        dumpSecond,
        'Done.',
      ], 'Dump the example.com page in two batches');
      // The step-2 prompt (prompts[2]) already carries chunk 1:
      // retention works inside the run too, not only across runs.
      expect(run1.prompts[2], contains('Previously dumped browser page'));
      expect(run1.prompts[2], contains('More information'));
      expect(run1.prompts[2], contains('click at (70,29)'));

      // Run 2 adopts a NEW plan — and the dump must survive it.
      // (The first design cleared retention on plan adoption; that
      // would delete exactly the coordinates this click needs, so
      // retention is deliberately not cleared there.)
      final run2 = await run([
        clickAboutPlan,
        clickAbout,
        'Done.',
      ], 'Click the About link using the coordinates from the dump');
      expect(run2.result.toolUses.join('\n'), contains('Plan (1 step)'));
      // The click step's prompt carries BOTH chunks: chunk 2's
      // coordinates to click with, and chunk 1's context still
      // attached.
      final stepPrompt =
          run2.prompts.firstWhere((p) => p.contains('Step 1 of 1'));
      expect(stepPrompt, contains('Previously dumped browser page'));
      expect(stepPrompt, contains('More information'));
      expect(stepPrompt, contains('click at (70,29)'));
      expect(stepPrompt, contains('About'));
      expect(stepPrompt, contains('click at (325,29)'));
      // And the click really executed, at the chunk-2 point.
      final pressed = server.received.firstWhere(
        (m) =>
            m['method'] == 'Input.dispatchMouseEvent' &&
            m['params']['type'] == 'mousePressed',
      );
      expect(pressed['params']['x'], 325);
      expect(pressed['params']['y'], 29);
      expect(run2.result.toolUses.join('\n'), contains('Clicked (325, 29)'));
    });

    test('a dump from offset 0 replaces the retained dump', () async {
      await run([
        dumpPlan,
        dumpFirst,
        dumpSecond,
        'Done.',
      ], 'Dump the example.com page in two batches');
      // Re-dump from the start: only the first batch is kept now.
      const redumpPlan =
          '{"goal": "Dump the page again from the start", "steps": '
          '[{"id": 1, "title": "Dump the first two elements", '
          '"doneWhen": "first batch listed", '
          '"toolHint": "guestBrowserDump"}]}';
      await run([
        redumpPlan,
        dumpFirst,
        'Done.',
      ], 'Dump the page again from the start');
      final run3 = await run([
        clickAboutPlan,
        'I need the coordinates first.',
      ], 'Click the About link');
      final stepPrompt =
          run3.prompts.firstWhere((p) => p.contains('Step 1 of 1'));
      expect(stepPrompt, contains('More information'));
      expect(stepPrompt, contains('click at (230,29)'));
      // Chunk 2 is gone: the About line and its click point are not
      // in the retained dump. (The step's own title still names
      // 'About' — the assertion is on the coordinates, not the word.)
      expect(stepPrompt, isNot(contains('click at (325,29)')));
      expect(stepPrompt, isNot(contains('* About')));
      // No click executed: the model had no About coordinates.
      expect(
        server.received.where((m) =>
            m['method'] == 'Input.dispatchMouseEvent' &&
            m['params']['type'] == 'mousePressed'),
        isEmpty,
      );
    });

    test('navigating to another page clears the retained dump',
        () async {
      await run([
        dumpPlan,
        dumpFirst,
        dumpSecond,
        'Done.',
      ], 'Dump the example.com page in two batches');
      const navPlan =
          '{"goal": "Open other.com", "steps": [{"id": 1, '
          '"title": "Open other.com", "doneWhen": "other page open", '
          '"toolHint": "guestBrowserNavigate"}]}';
      final nav = await run([
        navPlan,
        '{"tool":"guestBrowserNavigate","url":"https://other.com"}',
        'Done.',
      ], 'Open other.com');
      expect(
        nav.result.toolUses.join('\n'),
        contains('Opened https://other.com'),
      );
      final run3 = await run([
        clickAboutPlan,
        'I need the coordinates first.',
      ], 'Click the About link');
      final stepPrompt =
          run3.prompts.firstWhere((p) => p.contains('Step 1 of 1'));
      expect(stepPrompt, isNot(contains('Previously dumped')));
      expect(stepPrompt, isNot(contains('More information')));
      expect(
        server.received.where((m) =>
            m['method'] == 'Input.dispatchMouseEvent' &&
            m['params']['type'] == 'mousePressed'),
        isEmpty,
      );
    });
  });

  group('accumulateDumpChunks — pure merge', () {
    const chunk1 = 'Page: Example — https://example.com '
        '(elements 0–2 of 4)\n'
        '* More information (10,20,120,18) — click at (70,29)\n'
        '* Sign in (200,20,60,18) — click at (230,29)';
    const chunk2 = 'Page: Example — https://example.com '
        '(elements 2–4 of 4)\n'
        '* Search the web (10,60,200,24) — click at (110,72)\n'
        '* About (300,20,50,18) — click at (325,29)';
    const chunkOther = 'Page: Other — https://other.com '
        '(elements 0–1 of 1)\n'
        '* Home (10,20,50,18) — click at (35,29)';

    test('dumpChunkUrl reads the URL from the header', () {
      expect(
        AgentService.dumpChunkUrl(chunk1),
        'https://example.com',
      );
      expect(AgentService.dumpChunkUrl('no header here'), '');
    });

    test('offset 0 replaces, a later chunk for the same URL appends',
        () {
      final first = AgentService.accumulateDumpChunks(
        retained: const [],
        chunk: chunk1,
        offset: 0,
        url: 'https://example.com',
        retainedUrl: null,
      );
      expect(first, [chunk1]);
      final appended = AgentService.accumulateDumpChunks(
        retained: first,
        chunk: chunk2,
        offset: 2,
        url: 'https://example.com',
        retainedUrl: 'https://example.com',
      );
      expect(appended, [chunk1, chunk2]);
      // A re-dump of an already-kept window is skipped.
      final same = AgentService.accumulateDumpChunks(
        retained: appended,
        chunk: chunk2,
        offset: 2,
        url: 'https://example.com',
        retainedUrl: 'https://example.com',
      );
      expect(same, [chunk1, chunk2]);
    });

    test('a different URL replaces, and an empty chunk keeps', () {
      final replaced = AgentService.accumulateDumpChunks(
        retained: [chunk1, chunk2],
        chunk: chunkOther,
        offset: 2,
        url: 'https://other.com',
        retainedUrl: 'https://example.com',
      );
      expect(replaced, [chunkOther]);
      final kept = AgentService.accumulateDumpChunks(
        retained: [chunk1],
        chunk: '',
        offset: 2,
        url: 'https://example.com',
        retainedUrl: 'https://example.com',
      );
      expect(kept, [chunk1]);
    });

    test('past the cap the oldest chunk drops, the newest stays whole',
        () {
      // Three chunks, cap sized for two: the first drops.
      const maxChars = chunk2.length + chunkOther.length + 2;
      final merged = AgentService.accumulateDumpChunks(
        retained: [chunk1, chunk2],
        chunk: chunkOther,
        offset: 2,
        url: 'https://example.com',
        retainedUrl: 'https://example.com',
        maxChars: maxChars,
      );
      expect(merged, [chunk2, chunkOther]);
    });
  });
}
