import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/tool_availability.dart';
import 'package:privatelm/services/tool_registry.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  group('ToolRegistry — the saved tool definitions', () {
    test('available returns only usable tools', () {
      // 2026-12-03: the definitions live saved in code; the
      // registry — not the prompt — decides what the model may see.
      expect(
        ToolRegistry.available(const ToolAvailability())
            .map((d) => d.name)
            .toList(),
        [
          'listTools',
          'now',
          'webSearch',
          'webFetch',
          'openApp',
          'copyText',
          'setAlarm',
          'createReminder',
          'wirelessStatus',
          'browserOpen',
          'browserRead',
          'browserClick',
          'browserType',
          'browserScroll',
          'browserBack',
          'browserForward',
          'browserTab',
        ],
      );
      expect(
        ToolRegistry.available(ToolAvailability.all())
            .map((d) => d.name)
            .toList(),
        [
          'listTools',
          'now',
          'webSearch',
          'webFetch',
          'tap',
          'clickText',
          'swipe',
          'back',
          'home',
          'recents',
          'dumpScreen',
          'visionScreen',
          'openApp',
          'typeText',
          'prepareMessage',
          'scroll',
          'copyText',
          'setAlarm',
          'createReminder',
          'wirelessStatus',
          'wirelessShell',
          'guestShell',
          'guestWrite',
          'guestRead',
          'guestList',
          'guestShare',
          'guestWriteDocx',
          'browserOpen',
          'browserRead',
          'browserClick',
          'browserType',
          'browserScroll',
          'browserBack',
          'browserForward',
          'browserTab',
          'guestBrowserNavigate',
          'guestBrowserClick',
          'guestBrowserType',
          'guestBrowserScroll',
          'guestBrowserDump',
          'guestBrowserBack',
          'guestBrowserForward',
          'guestBrowserScreenshot',
          'remember',
          'guestDownload',
          'guestSearch',
          'backgroundShell',
          'opencodeRun',
          'claudeRun',
        ],
      );
      const guestOnly = ToolAvailability(guestReady: true);
      final guestNames = ToolRegistry.available(guestOnly)
          .map((d) => d.name)
          .toList();
      expect(guestNames, contains('guestWriteDocx'));
      expect(guestNames, isNot(contains('tap')));
      expect(guestNames, isNot(contains('wirelessShell')));
      expect(guestNames, isNot(contains('remember')));
      expect(guestNames, isNot(contains('guestDownload')));
    });

    test('filter narrows to the relevant tools only', () {
      final all = ToolAvailability.all();
      final files = ToolRegistry.availableMatching(all, 'file')
          .map((d) => d.name)
          .toList();
      expect(
        files,
        [
          'guestWrite',
          'guestRead',
          'guestList',
          'guestShare',
          'guestWriteDocx',
          'guestDownload',
          'guestSearch',
        ],
      );
      final screen = ToolRegistry.availableMatching(all, 'screen')
          .map((d) => d.name)
          .toList();
      expect(
        screen,
        [
          'now',
          'tap',
          'clickText',
          'swipe',
          'back',
          'home',
          'recents',
          'dumpScreen',
          'visionScreen',
        ],
      );
      expect(
        ToolRegistry.availableMatching(all, '').length,
        ToolRegistry.available(all).length,
      );
      expect(
        ToolRegistry.availableMatching(all, 'zzz'),
        isEmpty,
      );
    });

    test('byName is the single source for required args', () {
      expect(
        ToolRegistry.byName('guestWriteDocx')?.requiredArgs,
        ['path'],
      );
      expect(ToolRegistry.byName('tap')?.requiredArgs, ['x', 'y']);
      expect(ToolRegistry.byName('guestWrite')?.requiredArgs,
          ['path', 'content']);
      expect(ToolRegistry.byName('listTools')?.requiredArgs, isEmpty);
      expect(ToolRegistry.byName('nope'), isNull);
      // The validation reads the same table: no second source.
      expect(
        AgentService.missingToolArgs({'tool': 'tap'}),
        contains('x'),
      );
      expect(
        AgentService.missingToolArgs({'tool': 'tap', 'x': 1, 'y': 2}),
        isNull,
      );
      expect(
        AgentService.missingToolArgs({'tool': 'nope'}),
        isNull,
      );
    });

    test('render lists only usable definitions, filtered', () {
      final all = ToolRegistry.render(ToolAvailability.all());
      expect(all, contains('"tool":"guestWriteDocx"'));
      expect(all, contains('"tool":"tap"'));
      expect(all, contains('Shared with the phone: /phone'));
      final none = ToolRegistry.render(const ToolAvailability());
      expect(none, contains('"tool":"listTools"'));
      expect(none, contains('"tool":"wirelessStatus"'));
      expect(none, isNot(contains('"tool":"tap"')));
      expect(none, isNot(contains('"tool":"guestShell"')));
      // The no-service phone tools are listed even with everything
      // else off, and the note names what to turn on for the rest.
      expect(none, contains('"tool":"openApp"'));
      expect(none, contains('"tool":"setAlarm"'));
      expect(none, contains('Screen taps, the wireless shell'));
      final files =
          ToolRegistry.render(ToolAvailability.all(), filter: 'file');
      expect(files, contains('"tool":"guestShare"'));
      expect(files, isNot(contains('"tool":"tap"')));
      expect(files, isNot(contains('"tool":"wirelessShell"')));
    });
  });

  group('AgentService.agentSystemPrompt — pointer only', () {
    test('same base always gives the same string', () {
      final a = AgentService.agentSystemPrompt('sys');
      final b = AgentService.agentSystemPrompt('sys');
      expect(a, b);
      expect(a, startsWith('sys'));
    });

    test('carries the pointer, not the definitions', () {
      final prompt = AgentService.agentSystemPrompt('sys');
      // The one bootstrap line.
      expect(prompt, contains('{"tool":"listTools"}'));
      expect(prompt, contains('exactly one JSON object'));
      // No tool definitions ride in the prompt any more.
      for (final tool in [
        'guestWriteDocx',
        'guestShare',
        'guestShell',
        'tap',
        'wirelessShell',
        'remember',
        'backgroundShell',
      ]) {
        expect(prompt, isNot(contains('"tool":"$tool"')),
            reason: tool);
      }
      // The plan format still lives at load time.
      expect(prompt, contains('"doneWhen"'));
      expect(prompt, contains('PLAN:\n1.'));
    });

    test('says the in-app browser tools are real and must be used',
        () {
      // 2026-12-04: with the tools listed the model still refused
      // in prose ("I cannot open a web browser") — the frozen
      // prompt now says the browser tools are real.
      final prompt = AgentService.agentSystemPrompt('sys');
      expect(prompt, contains('in-app browser tools'));
      expect(
        prompt,
        contains(
            'never say the browser is unavailable when they are listed'),
      );
    });

    test('a different base gives a different prompt', () {
      expect(
        AgentService.agentSystemPrompt('one'),
        isNot(AgentService.agentSystemPrompt('two')),
      );
    });
  });
  group('AgentService.runContextTurn — per-run data, not steering', () {
    test('nothing to say when everything is available, no facts, '
        'no summary', () {
      expect(
        AgentService.runContextTurn(
            availability: ToolAvailability.all()),
        isNull,
      );
    });

    test('unavailable groups are named as data, with reasons', () {
      final turn = AgentService.runContextTurn(
        availability: const ToolAvailability(),
      );
      expect(turn, isNotNull);
      expect(turn, contains('Run context'));
      expect(turn, contains('Available now: web search and page fetch'));
      expect(turn, isNot(contains('Available now: none.')));
      expect(turn, contains('Not available:'));
      expect(turn, contains('screen control (accessibility is off)'));
      expect(turn, contains('phone shell (not paired)'));
      expect(turn, contains('Linux guest (not set up)'));
    });

    test('partial availability names what is usable and what is not', () {
      final turn = AgentService.runContextTurn(
        availability: const ToolAvailability(guestReady: true),
      );
      expect(turn, contains('Available now: web search and page fetch'));
      expect(turn, contains('Linux guest tools'));
      expect(turn, contains('screen control (accessibility is off)'));
      expect(turn, isNot(contains('Linux guest (not set up)')));
    });

    test('browser line names a missing install only', () {
      // Guest ready, browser not ready, Chromium not installed:
      // the one case that sends the user to the Browser pane.
      final missing = AgentService.runContextTurn(
        availability: const ToolAvailability(guestReady: true),
      );
      expect(missing, contains('in-app browser (not installed'));
      expect(missing, contains('Terminal tab → Browser'));
      // Guest ready, browser not ready, Chromium installed (a
      // start failed): no browser line at all — the agent already
      // tried to start it, there is nothing to send the user to do.
      final failed = AgentService.runContextTurn(
        availability: const ToolAvailability(
          guestReady: true,
          browserInstalled: true,
        ),
      );
      expect(failed, isNot(contains('in-app browser (not installed')));
      // Browser ready: listed as available, never as missing.
      final ready = AgentService.runContextTurn(
        availability: const ToolAvailability(
          guestReady: true,
          browserReady: true,
          browserInstalled: true,
        ),
      );
      expect(ready, contains('in-app browser (navigate, click, type, dump)'));
      expect(ready, isNot(contains('not installed')));
    });

    test('screenshot line appears only for a vision model', () {
      // Browser ready, text-only model: no screenshot line — the
      // image option must not be named anywhere the model can see.
      final textOnly = AgentService.runContextTurn(
        availability: const ToolAvailability(
          guestReady: true,
          browserReady: true,
          browserInstalled: true,
        ),
      );
      expect(textOnly, isNot(contains('screenshot')));
      // Browser ready, vision model: the line names the second
      // option and its conditions.
      final vision = AgentService.runContextTurn(
        availability: const ToolAvailability(
          guestReady: true,
          browserReady: true,
          browserInstalled: true,
          visionSupported: true,
        ),
      );
      expect(vision, contains('browser screenshot'));
      expect(vision, contains('second option'));
    });

    test('facts and summary ride in the turn, never as instructions',
        () {
      final turn = AgentService.runContextTurn(
        availability: ToolAvailability.all(),
        facts: ['the user prefers dark mode'],
        sessionSummary: 'Edited notes.md yesterday.',
      );
      expect(turn, isNotNull);
      expect(turn, contains('What you remember:'));
      expect(turn, contains('the user prefers dark mode'));
      expect(turn, contains('Session summary: Edited notes.md yesterday.'));
      expect(turn, isNot(contains('How to work:')));
      expect(turn, isNot(contains('write the new content back')));
    });
  });

  group('ToolAvailability.toolNames', () {
    test('nothing available still lists the no-service phone tools', () {
      expect(const ToolAvailability().toolNames, [
        'listTools',
        'now',
        'webSearch',
        'webFetch',
        'openApp',
        'copyText',
        'setAlarm',
        'createReminder',
        'wirelessStatus',
        'browserOpen',
        'browserRead',
        'browserClick',
        'browserType',
        'browserScroll',
        'browserBack',
        'browserForward',
        'browserTab',
      ]);
    });

    test('all available lists every tool in prompt order', () {
      expect(
        ToolAvailability.all().toolNames,
        [
          'listTools',
          'now',
          'webSearch',
          'webFetch',
          'tap',
          'clickText',
          'swipe',
          'back',
          'home',
          'recents',
          'dumpScreen',
          'visionScreen',
          'typeText',
          'prepareMessage',
          'scroll',
          'openApp',
          'copyText',
          'setAlarm',
          'createReminder',
          'wirelessStatus',
          'wirelessShell',
          'guestShell',
          'guestWrite',
          'guestRead',
          'guestList',
          'guestShare',
          'guestWriteDocx',
          'browserOpen',
          'browserRead',
          'browserClick',
          'browserType',
          'browserScroll',
          'browserBack',
          'browserForward',
          'browserTab',
          'guestBrowserNavigate',
          'guestBrowserClick',
          'guestBrowserType',
          'guestBrowserScroll',
          'guestBrowserDump',
          'guestBrowserBack',
          'guestBrowserForward',
          'guestBrowserScreenshot',
          'remember',
          'guestDownload',
          'guestSearch',
          'backgroundShell',
          'opencodeRun',
          'claudeRun',
        ],
      );
    });

    test('screenshot is listed only for a vision model with the '
        'browser running', () {
      // The browser runs but the model is text-only (the LiteRT
      // Gemma): the image option must not appear anywhere the model
      // can see it.
      const textOnly = ToolAvailability(
        guestReady: true,
        browserReady: true,
        browserInstalled: true,
      );
      final textNames =
          ToolRegistry.available(textOnly).map((d) => d.name).toList();
      expect(textNames, contains('guestBrowserDump'));
      expect(textNames, isNot(contains('guestBrowserScreenshot')));
      expect(textOnly.toolNames, isNot(contains('guestBrowserScreenshot')));
      // The rendered list must not name the screenshot tool either:
      // the click description's image-space sentence is a vision
      // note, hidden from text-only models.
      expect(
        ToolRegistry.render(textOnly),
        isNot(contains('guestBrowserScreenshot')),
      );
      expect(
        ToolRegistry.render(textOnly),
        isNot(contains('space":"image"')),
      );
      // A vision model with no browser running: still hidden — the
      // tool needs both gates, like guestExtra needs guestReady.
      const noBrowser =
          ToolAvailability(guestReady: true, visionSupported: true);
      expect(
        ToolRegistry.available(noBrowser).map((d) => d.name).toList(),
        isNot(contains('guestBrowserScreenshot')),
      );
      expect(noBrowser.toolNames, isNot(contains('guestBrowserScreenshot')));
      // Both gates: listed, and the click line carries the
      // image-space sentence.
      const vision = ToolAvailability(
        guestReady: true,
        browserReady: true,
        browserInstalled: true,
        visionSupported: true,
      );
      expect(
        ToolRegistry.available(vision).map((d) => d.name).toList(),
        contains('guestBrowserScreenshot'),
      );
      expect(vision.toolNames, contains('guestBrowserScreenshot'));
      final visionRendered = ToolRegistry.render(vision);
      expect(visionRendered, contains('guestBrowserScreenshot'));
      expect(visionRendered, contains('space":"image"'));
    });
  });

  group('AgentService.toolCallLogLine — audit trail', () {
    test('records a browser call with its arguments', () {
      // 2026-12-04: the type call's coordinates could not be
      // audited post-hoc — the hive holds only the result line.
      expect(
        AgentService.toolCallLogLine(
          'guestBrowserClick',
          {'tool': 'guestBrowserClick', 'x': 632, 'y': 775},
        ),
        'Tool call: guestBrowserClick {x: 632, y: 775}',
      );
      expect(
        AgentService.toolCallLogLine(
          'guestBrowserNavigate',
          {'tool': 'guestBrowserNavigate', 'url': 'https://example.com'},
        ),
        contains('https://example.com'),
      );
    });

    test('redacts secret-looking values', () {
      final line = AgentService.toolCallLogLine(
        'guestWrite',
        {
          'tool': 'guestWrite',
          'path': 'notes.md',
          'api_key': 'SECRET-VALUE',
          'password': 'hunter2',
        },
      );
      expect(line, contains('[redacted]'));
      expect(line, isNot(contains('SECRET-VALUE')));
      expect(line, isNot(contains('hunter2')));
      expect(line, contains('notes.md'));
    });

    test('caps long values and collapses newlines to one line', () {
      final long = 'x' * 300;
      final line = AgentService.toolCallLogLine(
        'guestWrite',
        {'tool': 'guestWrite', 'path': 'a.md', 'content': long},
      );
      expect(line.contains(long), isFalse);
      expect(line, contains('…'));
      final multi = AgentService.toolCallLogLine(
        'guestWrite',
        {'tool': 'guestWrite', 'path': 'a.md', 'content': 'a\nb\nc'},
      );
      expect(multi, isNot(contains('\n')));
      expect(multi, contains('a b c'));
    });
  });

  group('AgentService.toolAvailability snapshot', () {
    late AgentService service;

    setUp(() {
      service = AgentService();
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, null);
    });

    Future<void> mockChannel({
      required String guestState,
      required bool accessibility,
      required bool paired,
    }) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        switch (call.method) {
          case 'agentGuestSetupStatus':
            return {
              'state': guestState,
              'packagesInstalled': guestState == 'ready',
            };
          case 'agentAccessibilityEnabled':
            return accessibility;
          case 'agentWirelessStatus':
            return {
              'wirelessDebugging': paired,
              'adbTcpPort': paired ? 12345 : 0,
              'paired': paired,
              'guid': paired ? 'adb-TEST' : '',
            };
          default:
            return null;
        }
      });
    }

    test('all on: snapshot says everything is available', () async {
      await mockChannel(
          guestState: 'ready', accessibility: true, paired: true);
      final avail = await service.toolAvailability();
      expect(avail.accessibility, isTrue);
      expect(avail.wirelessPaired, isTrue);
      expect(avail.guestReady, isTrue);
      // No memory/background services are registered in this test.
      expect(avail.memoryEnabled, isFalse);
      expect(avail.backgroundTasks, isFalse);
      expect(avail.extraGuestTools, isTrue);
    });

    test('all off: snapshot hides every gated tool', () async {
      await mockChannel(
          guestState: 'not_started', accessibility: false, paired: false);
      final avail = await service.toolAvailability();
      expect(avail.accessibility, isFalse);
      expect(avail.wirelessPaired, isFalse);
      expect(avail.guestReady, isFalse);
    });

    test('channel failures fail closed, never assumed on', () async {
      // No mock at all: every channel call throws.
      final avail = await service.toolAvailability();
      expect(avail.accessibility, isFalse);
      expect(avail.wirelessPaired, isFalse);
      expect(avail.guestReady, isFalse);
    });
  });

  group('AgentService.executeTool availability gate', () {
    late AgentService service;

    setUp(() {
      service = AgentService();
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, null);
    });

    test('tap is rejected while accessibility is off', () async {
      final result = await service.executeTool(
        {'tool': 'tap', 'x': 120, 'y': 300},
        availability: const ToolAvailability(),
      );
      expect(result, contains('is not enabled'));
    });

    test('wirelessShell is rejected while unpaired', () async {
      final result = await service.executeTool(
        {'tool': 'wirelessShell', 'command': 'getprop ro.build.version.sdk'},
        availability: const ToolAvailability(accessibility: true),
      );
      expect(result, contains('is not available'));
      expect(result, contains('not paired'));
    });

    test('guest tools are rejected while the guest is not ready', () async {
      for (final tool in [
        'guestShell',
        'guestWrite',
        'guestRead',
        'guestList',
        'guestShare',
        'guestWriteDocx',
      ]) {
        final result = await service.executeTool(
          {'tool': tool, 'path': 'notes.md', 'command': 'ls'},
          availability: const ToolAvailability(accessibility: true),
        );
        expect(result, contains('is not available'), reason: tool);
      }
    });

    test('unknown tool lists only the available tools', () async {
      final result = await service.executeTool(
        {'tool': 'nope'},
        availability: const ToolAvailability(),
      );
      expect(result, contains('Unknown tool "nope"'));
      expect(result, contains('wirelessStatus'));
      expect(result, isNot(contains('tap')));
      expect(result, isNot(contains('guestShell')));
    });

    test('an available guest tool is not blocked by the gate', () async {
      service.guestSetupState.value = 'ready';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        if (call.method == 'agentGuestShell') return 'exit=0\nok';
        return null;
      });
      final result = await service.executeTool(
        {'tool': 'guestShell', 'command': 'ls'},
        availability: const ToolAvailability(guestReady: true),
      );
      expect(result, 'exit=0\nok');
    });
  });

  group('AgentService.cloudReplyLogLine — cloud turn in the log', () {
    test('records provider, model and reply length, never content', () {
      // 2026-12-07 (test #16): a Groq turn left no entry in
      // app-log.txt at all — the local path logs its stream, the
      // cloud path logged nothing.
      expect(
        AgentService.cloudReplyLogLine(
          'groq',
          'openai/gpt-oss-120b',
          '2 + 2 = 4.',
        ),
        '[Inference] Cloud reply - groq / openai/gpt-oss-120b, 10 chars',
      );
    });

    test('counts chars of the reply as given', () {
      expect(
        AgentService.cloudReplyLogLine('groq', 'openai/gpt-oss-120b', ''),
        '[Inference] Cloud reply - groq / openai/gpt-oss-120b, 0 chars',
      );
      expect(
        AgentService.cloudReplyLogLine('mistral', 'mistral-small-latest', 'ok'),
        '[Inference] Cloud reply - mistral / mistral-small-latest, 2 chars',
      );
    });
  });

}
