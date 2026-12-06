import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/chat_controller.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/models/space.dart';
import 'package:privatelm/services/agent_memory_service.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';
import 'package:privatelm/services/memory_facts.dart';
import 'package:privatelm/services/tool_availability.dart';

/// Phase 4, slice 3 — policy enforcement: Private never reaches the
/// cloud, a space only sees its allowed tools, and memory is scoped to
/// the space (Private reads and writes nothing long-term).
class _RecordingBrain extends InferenceService {
  _RecordingBrain(this.replies);

  final List<String> replies;
  final prompts = <String>[];
  final histories = <List<Map<String, String>>>[];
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
    histories.add(
        List<Map<String, String>>.from(conversationHistory ?? const []));
    if (_next >= replies.length) return 'Done.';
    return replies[_next++];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  late Directory dir;
  late HiveService hive;

  void mockAgentChannel() {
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
        case 'agentGuestRead':
          return 'hello from the guest\n';
        default:
          return null;
      }
    });
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('spaces_policy_test');
    Hive.init(dir.path);
    hive = await HiveService().init();
    Get.put<HiveService>(hive);
    Get.put<SettingsController>(SettingsController());
    // Space policy applies only while the feature is enabled (slice 6);
    // the off-by-default gate is covered in spaces_gate_test.dart.
    Get.find<SettingsController>().spacesEnabled.value = true;
    mockAgentChannel();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, null);
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
  });

  group('Private cloud refusal (chat path)', () {
    test('a cloud inference mode is refused with an honest message',
        () async {
      final inference = InferenceService();
      Get.put<InferenceService>(inference);
      final chat = ChatController();
      Get.put<ChatController>(chat);
      await chat.setActiveSpace('private');
      await hive.setSetting(AppConstants.keyInferenceMode, 'cloud');
      chat.textController.text = 'hello';

      await chat.sendMessage();

      expect(chat.isLoading.value, isFalse);
      expect(chat.messages.length, 2);
      final reply = chat.messages.last;
      expect(reply.role, 'assistant');
      expect(reply.content, contains('Private space is local-only'));
      expect(reply.content, contains('inference is set to cloud'));
      expect(reply.content, contains('will not use the cloud'));
    });

    test('local mode with no model loaded is refused, not sent to cloud',
        () async {
      final inference = InferenceService();
      Get.put<InferenceService>(inference);
      final chat = ChatController();
      Get.put<ChatController>(chat);
      await chat.setActiveSpace('private');
      await hive.setSetting(AppConstants.keyInferenceMode, 'local');
      chat.textController.text = 'hello';

      await chat.sendMessage();

      expect(chat.messages.last.content,
          contains('no local model is loaded'));
      expect(chat.messages.last.content, contains('will not use the cloud'));
    });

    test('a non-Private space is not refused', () async {
      Get.put<InferenceService>(InferenceService());
      final chat = ChatController();
      Get.put<ChatController>(chat);
      await chat.setActiveSpace('coding');
      await hive.setSetting(AppConstants.keyInferenceMode, 'cloud');
      chat.textController.text = 'hello';

      // The helper is the gate; Coding allows the cloud.
      expect(
        chat.spaceCloudRefusal(
          inferenceMode: 'cloud',
          localModelLoaded: false,
        ),
        isNull,
      );
    });
  });

  group('agent loop cloud lock', () {
    test('Private uses the local brain even when brain mode is cloud',
        () async {
      final brain = _RecordingBrain([
        '{"tool":"guestRead","path":"notes.md"}',
        'The file says hello.',
      ]);
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);
      final agent = AgentService();
      await agent.setBrainMode('cloud');

      final result = await agent.runToolLoop(
        history: const [
          {'role': 'user', 'content': 'read notes.md'},
        ],
        lastUserText: 'read notes.md',
        systemPrompt: 'sys',
        space: Space.byId('private'),
      );

      expect(result.finalText, 'The file says hello.');
      expect(result.finalText, isNot(contains('Cloud service')));
      expect(result.toolUses.join('\n'), isNot(contains('using cloud')));
      expect(brain.prompts, isNotEmpty);
    });
  });

  group('tool allow-list enforcement', () {
    test('listTools never lists a tool the space forbids', () async {
      Get.put<InferenceService>(InferenceService());
      final agent = AgentService();
      final listed = await agent.executeTool(
        {'tool': 'listTools'},
        availability: ToolAvailability.all(),
        space: Space.byId('private'),
      );

      expect(listed, contains('guestRead'));
      expect(listed, contains('guestWrite'));
      expect(listed, isNot(contains('guestShell')));
      expect(listed, isNot(contains('"tap"')));
      expect(listed, isNot(contains('guestBrowserNavigate')));
    });

    test('executing a forbidden tool is refused, not run', () async {
      Get.put<InferenceService>(InferenceService());
      final agent = AgentService();
      final result = await agent.executeTool(
        {'tool': 'guestShell', 'command': 'ls'},
        availability: ToolAvailability.all(),
        space: Space.byId('private'),
      );
      expect(result,
          'guestShell is not available in the Private space.');
    });

    test('the run context names only the allowed usable tools', () async {
      final turn = AgentService.runContextTurn(
        availability: ToolAvailability.all(),
        allowedTools: Space.byId('private').allowedFrom(
          ToolAvailability.all().toolNames,
        ),
      )!;

      expect(turn, contains('guestRead'));
      expect(turn, isNot(contains('guestShell')));
      expect(turn, isNot(contains('screen control')));
    });

    test('the loop runs a listTools call filtered by the space', () async {
      final brain = _RecordingBrain([
        '{"tool":"listTools"}',
        'Done.',
      ]);
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);
      final agent = AgentService();

      await agent.runToolLoop(
        history: const [
          {'role': 'user', 'content': 'what can you do?'},
        ],
        lastUserText: 'what can you do?',
        systemPrompt: 'sys',
        space: Space.byId('private'),
      );

      final sent = brain.histories
          .expand((history) => history)
          .map((turn) => turn['content'] ?? '')
          .join('\n');
      expect(sent, contains('guestRead'));
      expect(sent, isNot(contains('guestShell')));
    });
  });

  group('space memory scoping', () {
    test('Private reads no facts and no summary', () async {
      final memory = AgentMemoryService();
      Get.put(memory);
      await memory.remember('the user likes tea');
      final brain = _RecordingBrain(['Done.']);
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);
      final agent = AgentService();

      await agent.runToolLoop(
        history: const [
          {'role': 'user', 'content': 'hello'},
        ],
        lastUserText: 'hello',
        systemPrompt: 'sys',
        space: Space.byId('private'),
      );

      final sent = brain.histories
          .expand((history) => history)
          .map((turn) => turn['content'] ?? '')
          .join('\n');
      expect(sent, isNot(contains('the user likes tea')));
      expect(AgentService.withMemory('sys', memory,
              space: Space.byId('private')),
          'sys');
    });

    test('a space fact is visible only in its own space', () async {
      final memory = AgentMemoryService();
      Get.put(memory);
      await memory.remember('global fact');
      await memory.remember('coding fact',
          scope: MemoryFactScope.space, spaceId: 'coding');
      await memory.remember('writing fact',
          scope: MemoryFactScope.space, spaceId: 'writing');

      expect(
        MemoryFactStore.forSpace(
          memory.factObjects.toList(),
          longTerm: true,
          readGlobal: true,
          spaceId: 'coding',
        ),
        ['global fact', 'coding fact'],
      );
      final coding = AgentService.withMemory('sys', memory,
          space: Space.byId('coding'));
      expect(coding, contains('global fact'));
      expect(coding, contains('coding fact'));
      expect(coding, isNot(contains('writing fact')));
    });

    test('remember saves a space fact under the space id', () async {
      final memory = AgentMemoryService();
      Get.put(memory);
      Get.put<InferenceService>(InferenceService());
      final agent = AgentService();

      final result = await agent.executeTool(
        {'tool': 'remember', 'fact': 'prefers dark mode'},
        availability: ToolAvailability.all(),
        space: Space.byId('coding'),
      );

      expect(result, contains('Remembered'));
      expect(memory.factObjects.last.scope, MemoryFactScope.space);
      expect(memory.factObjects.last.spaceId, 'coding');
    });
  });
}
