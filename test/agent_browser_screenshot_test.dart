import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/cloud_service.dart';
import 'package:privatelm/services/guest_browser_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/tool_availability.dart';

import 'fake_cdp_server.dart';

/// Scripted brain that returns the queued replies in order, records
/// every prompt it receives, and records the image path attached to
/// each call — so the test can prove the screenshot rode to the
/// local model, not just that the tool ran. [visionReady] flips
/// the local vision gate the way a loaded GGUF vision model would.
class _RecordingBrain extends InferenceService {
  _RecordingBrain();

  final List<String> replies = [];
  final prompts = <String>[];
  final imagePaths = <String?>[];
  var visionReady = false;
  var _next = 0;

  @override
  bool get localVisionReady => visionReady;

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
    imagePaths.add(imagePath);
    if (_next >= replies.length) return 'Done.';
    return replies[_next++];
  }
}

/// Scripted cloud that returns the queued replies in order and
/// records every message list and image it received — so the test
/// can prove the screenshot rode to the cloud model as base64.
class _FakeCloud extends CloudService {
  final List<String> replies = [];
  final messagesSent = <List<Map<String, String>>>[];
  final imageBase64s = <String?>[];
  var _next = 0;

  @override
  Future<String> sendMessageAs(
    String provider, {
    required List<Map<String, String>> messages,
    String? imageBase64,
    int? maxTokens,
    List<Map<String, dynamic>>? tools,
  }) async {
    messagesSent.add(messages);
    imageBase64s.add(imageBase64);
    if (_next >= replies.length) return 'Done.';
    return replies[_next++];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  group('guestBrowserScreenshot — the second, vision-only option', () {
    late Directory dir;
    late FakeCdpServer server;
    late GuestBrowserService browser;
    late _RecordingBrain brain;
    late _FakeCloud cloud;
    late HiveService hive;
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
      dir = await Directory.systemTemp.createTemp('browser_screenshot_test');
      Hive.init(dir.path);
      hive = await HiveService().init();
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
      cloud = _FakeCloud();
      Get.put<CloudService>(cloud);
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

    /// Configures the cloud leg as a vision model (Groq + gpt-4o)
    /// so the agent's cloud vision gate reads true.
    Future<void> enableCloudVision() async {
      await hive.setSetting(AppConstants.keyGroqKey, 'test-groq-key');
      await hive.setSetting(AppConstants.keyGroqModel, 'gpt-4o');
    }

    const screenshotPlan =
        '{"goal": "Look at the page", "steps": [{"id": 1, '
        '"title": "Take a screenshot", "doneWhen": "screenshot '
        'captured", "toolHint": "guestBrowserScreenshot"}]}';
    const screenshotCall = '{"tool":"guestBrowserScreenshot"}';

    test('hidden for a text-only model, and a direct call is refused '
        'honestly', () async {
      // Local brain, text-only model (the LiteRT Gemma): the image
      // option must not appear anywhere the model can see it.
      agent.brainMode.value = 'local';
      final run1 = await run(
        ['{"tool":"listTools"}', 'Done.'],
        'Take a screenshot of the page',
      );
      // The listTools result is the rendered tool list: the
      // screenshot tool is not in it, and the run-context line
      // never named it either.
      expect(run1.prompts[1], contains('Tool listTools result:'));
      expect(run1.prompts[1], isNot(contains('guestBrowserScreenshot')));
      expect(run1.prompts[0], isNot(contains('guestBrowserScreenshot')));
      // A hand-written call reaches the same honest refusal, not a
      // silent failure or a faked picture.
      final direct = await agent.executeTool(
        {'tool': 'guestBrowserScreenshot'},
        availability:
            const ToolAvailability(guestReady: true, browserReady: true),
      );
      expect(direct, contains('cannot see images'));
    });

    test('listed and executes for a cloud vision model', () async {
      await enableCloudVision();
      agent.brainMode.value = 'cloud';
      cloud.replies.addAll([screenshotPlan, screenshotCall, 'Done.']);
      final result = await agent.runToolLoop(
        history: const [
          {'role': 'user', 'content': 'Open example.com'},
        ],
        lastUserText: 'Take a screenshot of the page',
        systemPrompt: 'sys',
      );
      // The run-context line names the second option for this model.
      final probeText =
          cloud.messagesSent.first.map((m) => m['content'] ?? '').join('\n');
      expect(probeText, contains('browser screenshot'));
      expect(probeText, contains('second option'));
      // The screenshot really executed: the fake CDP server returns
      // a canned 1×1 PNG, so the result names 1x1.
      expect(result.toolUses.join('\n'), contains('Screenshot captured (1x1)'));
    });

    test('the local leg carries the screenshot image', () async {
      agent.brainMode.value = 'local';
      brain.visionReady = true;
      final run1 = await run(
        [screenshotPlan, screenshotCall, 'Done.'],
        'Take a screenshot of the page',
      );
      expect(run1.result.toolUses.join('\n'),
          contains('Screenshot captured (1x1)'));
      // Three prompts: probe, step 1, and the next step after the
      // screenshot — the picture rides on that third call.
      expect(brain.prompts.length, 3);
      expect(brain.imagePaths[0], isNull);
      expect(brain.imagePaths[1], isNull);
      final shotPath = brain.imagePaths[2];
      expect(shotPath, isNotNull);
      final shotFile = File(shotPath!);
      expect(shotFile.existsSync(), isTrue);
      final bytes = shotFile.readAsBytesSync();
      // A JPEG, not the PNG the CDP server returned: resized for
      // vision (768 max side, JPEG 72).
      expect(bytes[0], 0xFF);
      expect(bytes[1], 0xD8);
    });

    test('the cloud leg carries the screenshot image', () async {
      await enableCloudVision();
      agent.brainMode.value = 'cloud';
      cloud.replies.addAll([screenshotPlan, screenshotCall, 'Done.']);
      final result = await agent.runToolLoop(
        history: const [
          {'role': 'user', 'content': 'Open example.com'},
        ],
        lastUserText: 'Take a screenshot of the page',
        systemPrompt: 'sys',
      );
      expect(result.toolUses.join('\n'), contains('Screenshot captured (1x1)'));
      // Three cloud calls: probe, step 1, and the next step after
      // the screenshot — the picture rides on that third call.
      expect(cloud.imageBase64s.length, 3);
      expect(cloud.imageBase64s[0], isNull);
      expect(cloud.imageBase64s[1], isNull);
      final shotBase64 = cloud.imageBase64s[2];
      expect(shotBase64, isNotNull);
      final bytes = base64Decode(shotBase64!);
      expect(bytes[0], 0xFF);
      expect(bytes[1], 0xD8);
    });

    test('both mode routes the post-screenshot prompt to the cloud '
        'when only the cloud can see', () async {
      await enableCloudVision();
      agent.brainMode.value = 'both';
      brain.visionReady = false;
      brain.replies.addAll([screenshotPlan, screenshotCall]);
      cloud.replies.addAll(['Done.']);
      final result = await agent.runToolLoop(
        history: const [
          {'role': 'user', 'content': 'Open example.com'},
        ],
        lastUserText: 'Take a screenshot of the page',
        systemPrompt: 'sys',
      );
      expect(result.toolUses.join('\n'), contains('Screenshot captured (1x1)'));
      // The local brain answered the probe and the step only; the
      // prompt after the screenshot went to the cloud instead.
      expect(brain.prompts.length, 2);
      expect(cloud.messagesSent.length, 1);
      final shotBase64 = cloud.imageBase64s.single;
      expect(shotBase64, isNotNull);
      final bytes = base64Decode(shotBase64!);
      expect(bytes[0], 0xFF);
      expect(bytes[1], 0xD8);
    });

    test('click with space image maps the screenshot point to the '
        'page', () async {
      agent.brainMode.value = 'local';
      brain.visionReady = true;
      const clickPlan =
          '{"goal": "Click the top-left of the screenshot", "steps": '
          '[{"id": 1, "title": "Take a screenshot", "doneWhen": '
          '"screenshot captured", "toolHint": "guestBrowserScreenshot"}, '
          '{"id": 2, "title": "Click the point", "doneWhen": "clicked", '
          '"toolHint": "guestBrowserClick"}]}';
      final run1 = await run(
        [
          clickPlan,
          screenshotCall,
          '{"tool":"guestBrowserClick","x":1,"y":1,"space":"image"}',
          'Done.',
        ],
        'Click the top-left corner of the page picture',
      );
      // The canned screenshot is 1×1, so the image point (1,1) is
      // the bottom-right corner: it maps to the page corner
      // (1279,799), not to (1,1) — the image-space mapping ran.
      final pressed = server.received.firstWhere(
        (m) =>
            m['method'] == 'Input.dispatchMouseEvent' &&
            m['params']['type'] == 'mousePressed',
      );
      expect(pressed['params']['x'], 1279);
      expect(pressed['params']['y'], 799);
      expect(run1.result.toolUses.join('\n'),
          contains('Clicked (1279, 799)'));
    });

    test('click with space image and no screenshot fails honestly',
        () async {
      agent.brainMode.value = 'local';
      brain.visionReady = true;
      const clickPlan =
          '{"goal": "Click the page picture", "steps": [{"id": 1, '
          '"title": "Click the point", "doneWhen": "clicked", '
          '"toolHint": "guestBrowserClick"}]}';
      final run1 = await run(
        [
          clickPlan,
          '{"tool":"guestBrowserClick","x":100,"y":100,"space":"image"}',
          'Done.',
        ],
        'Click the point in the page picture',
      );
      expect(run1.result.toolUses.join('\n'),
          contains('guestBrowserClick failed: no screenshot taken yet'));
      expect(
        server.received.where((m) =>
            m['method'] == 'Input.dispatchMouseEvent' &&
            m['params']['type'] == 'mousePressed'),
        isEmpty,
      );
    });
  });
}
