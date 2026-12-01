import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/tool_availability.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  group('AgentService.buildToolsSuffix', () {
    test('nothing available: only the read-only status, no action tools',
        () {
      const avail = ToolAvailability();
      final suffix = AgentService.buildToolsSuffix(avail);
      expect(suffix, contains('"tool":"wirelessStatus"'));
      expect(suffix, isNot(contains('"tool":"tap"')));
      expect(suffix, isNot(contains('"tool":"clickText"')));
      expect(suffix, isNot(contains('"tool":"dumpScreen"')));
      expect(suffix, isNot(contains('"tool":"wirelessShell"')));
      expect(suffix, isNot(contains('"tool":"guestShell"')));
      expect(suffix, isNot(contains('"tool":"guestShare"')));
      expect(suffix, isNot(contains('"tool":"guestWriteDocx"')));
      expect(suffix, isNot(contains('"tool":"remember"')));
      expect(suffix, isNot(contains('Tap only on coordinates')));
      expect(suffix, contains('No other tools are available right now'));
    });

    test('everything available: every tool listed', () {
      final suffix = AgentService.buildToolsSuffix(
        ToolAvailability.all(),
        memoryEnabled: true,
        extraGuestTools: true,
        backgroundTasks: true,
      );
      for (final tool in [
        'tap',
        'clickText',
        'swipe',
        'back',
        'home',
        'recents',
        'dumpScreen',
        'wirelessStatus',
        'wirelessShell',
        'guestShell',
        'guestWrite',
        'guestRead',
        'guestList',
        'guestShare',
        'guestWriteDocx',
        'remember',
        'guestDownload',
        'guestSearch',
        'backgroundShell',
      ]) {
        expect(suffix, contains('"tool":"$tool"'), reason: tool);
      }
      expect(suffix, contains('Tap only on coordinates from the dump'));
    });

    test('accessibility only: hands listed, guest and shell hidden', () {
      const avail = ToolAvailability(accessibility: true);
      final suffix = AgentService.buildToolsSuffix(avail);
      expect(suffix, contains('"tool":"tap"'));
      expect(suffix, contains('"tool":"dumpScreen"'));
      expect(suffix, isNot(contains('"tool":"guestShell"')));
      expect(suffix, isNot(contains('"tool":"wirelessShell"')));
      expect(suffix, contains('accessibility (tap, clickText, dumpScreen)'));
      expect(suffix, isNot(contains('guest tools for files')));
    });

    test('guest only: guest tools listed, hands and shell hidden', () {
      const avail = ToolAvailability(guestReady: true);
      final suffix = AgentService.buildToolsSuffix(avail);
      expect(suffix, contains('"tool":"guestShell"'));
      expect(suffix, contains('"tool":"guestShare"'));
      expect(suffix, contains('"tool":"guestWriteDocx"'));
      expect(suffix, isNot(contains('"tool":"tap"')));
      expect(suffix, isNot(contains('"tool":"wirelessShell"')));
      expect(suffix, contains('guest tools for files and Linux commands'));
    });

    test('paired only: wirelessShell listed, hands and guest hidden', () {
      const avail = ToolAvailability(wirelessPaired: true);
      final suffix = AgentService.buildToolsSuffix(avail);
      expect(suffix, contains('"tool":"wirelessShell"'));
      expect(suffix, isNot(contains('"tool":"tap"')));
      expect(suffix, isNot(contains('"tool":"guestShell"')));
    });

    test('memory and extra tools follow their toggles, not the rest', () {
      const guestOnly = ToolAvailability(guestReady: true);
      expect(
        AgentService.buildToolsSuffix(guestOnly, memoryEnabled: true),
        contains('"tool":"remember"'),
      );
      expect(
        AgentService.buildToolsSuffix(guestOnly, memoryEnabled: false),
        isNot(contains('"tool":"remember"')),
      );
      expect(
        AgentService.buildToolsSuffix(guestOnly, extraGuestTools: true),
        contains('"tool":"guestDownload"'),
      );
      expect(
        AgentService.buildToolsSuffix(guestOnly, extraGuestTools: false),
        isNot(contains('"tool":"guestDownload"')),
      );
      expect(
        AgentService.buildToolsSuffix(guestOnly, backgroundTasks: true),
        contains('"tool":"backgroundShell"'),
      );
      // Extra tools and backgroundShell also need the guest.
      const noGuest = ToolAvailability();
      expect(
        AgentService.buildToolsSuffix(noGuest, extraGuestTools: true),
        isNot(contains('"tool":"guestDownload"')),
      );
      expect(
        AgentService.buildToolsSuffix(noGuest, backgroundTasks: true),
        isNot(contains('"tool":"backgroundShell"')),
      );
    });
  });

  group('ToolAvailability.toolNames', () {
    test('nothing available lists only the read-only status', () {
      expect(const ToolAvailability().toolNames, ['wirelessStatus']);
    });

    test('all available lists every tool in prompt order', () {
      expect(
        ToolAvailability.all().toolNames,
        [
          'tap',
          'clickText',
          'swipe',
          'back',
          'home',
          'recents',
          'dumpScreen',
          'wirelessStatus',
          'wirelessShell',
          'guestShell',
          'guestWrite',
          'guestRead',
          'guestList',
          'guestShare',
          'guestWriteDocx',
          'remember',
          'guestDownload',
          'guestSearch',
          'backgroundShell',
        ],
      );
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

  group('AgentService.buildToolsSuffix method guide', () {
    test('method section appears when the toggle is on', () {
      final suffix = AgentService.buildToolsSuffix(
        ToolAvailability.all(),
        memoryEnabled: true,
        extraGuestTools: true,
        backgroundTasks: true,
        methodGuide: true,
      );
      expect(suffix, contains('What you can do:'));
      expect(suffix, contains('How to work:'));
      expect(suffix, contains('Picture what "done" looks like'));
      expect(suffix,
          contains('never say a step is done when its tool failed'));
      expect(suffix, contains('make the next plan'));
      // Capabilities name the available groups.
      expect(suffix, contains('control the phone screen'));
      expect(suffix, contains('run phone shell commands'));
      expect(suffix, contains('full Linux system'));
      expect(suffix, contains('run long work in the background'));
      expect(suffix, contains('remember facts for later chats'));
    });

    test('method section is absent when the toggle is off', () {
      final suffix = AgentService.buildToolsSuffix(
        ToolAvailability.all(),
        memoryEnabled: true,
        methodGuide: false,
      );
      expect(suffix, isNot(contains('How to work:')));
      expect(suffix, isNot(contains('Picture what "done" looks like')));
      expect(suffix, isNot(contains('make the next plan')));
      // The capabilities line stays: it only lists available tools
      // and is not governed by the toggle.
      expect(suffix, contains('What you can do:'));
      expect(suffix, contains('control the phone screen'));
    });

    test('capabilities omit unavailable groups', () {
      const avail = ToolAvailability();
      final suffix = AgentService.buildToolsSuffix(avail);
      expect(suffix, isNot(contains('control the phone screen')));
      expect(suffix, isNot(contains('run phone shell commands')));
      expect(suffix, isNot(contains('full Linux system')));
      expect(suffix, isNot(contains('remember facts')));
      // No capabilities line at all when nothing is available.
      expect(suffix, isNot(contains('What you can do:')));
    });

    test('explore line only names tools this run has', () {
      const guestOnly = ToolAvailability(guestReady: true);
      final guestSuffix = AgentService.buildToolsSuffix(guestOnly);
      expect(guestSuffix, contains('guestList/guestShell/guestRead'));
      expect(guestSuffix, isNot(contains('dumpScreen for the screen')));
      const a11yOnly = ToolAvailability(accessibility: true);
      final a11ySuffix = AgentService.buildToolsSuffix(a11yOnly);
      expect(a11ySuffix, contains('dumpScreen for the screen'));
      expect(a11ySuffix, isNot(contains('guestList/guestShell/guestRead')));
      const none = ToolAvailability();
      expect(
        AgentService.buildToolsSuffix(none),
        isNot(contains("If you don't know how, LOOK first")),
      );
    });
  });
}
