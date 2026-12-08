import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/cloud_escalation_policy.dart';
import 'package:privatelm/services/cloud_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

/// Scripted brain: returns the queued replies in order, whatever the
/// prompt is (same stand-in as agent_multitask_test.dart).
class _ScriptedBrain extends InferenceService {
  _ScriptedBrain(this.replies);

  final List<String> replies;
  var _next = 0;

  int get used => _next;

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
    if (_next >= replies.length) return 'Done.';
    return replies[_next++];
  }
}

/// Fake cloud: captures what the agent sends and answers with a canned
/// reply. No network, no provider keys needed beyond the Hive setting
/// that makes [CloudService.agentCloudProvider] non-null.
class _FakeCloud extends CloudService {
  String canned = 'cloud answer';
  List<Map<String, String>>? lastMessages;
  int calls = 0;

  @override
  Future<String> sendMessageAs(
    String provider, {
    required List<Map<String, String>> messages,
    String? imageBase64,
    int? maxTokens,
    List<Map<String, dynamic>>? tools,
  }) async {
    calls++;
    lastMessages = messages;
    return canned;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CloudEscalationPolicy.decide (pure)', () {
    CloudEscalationDecision decide({
      String brainMode = 'both',
      bool hasLocalModel = true,
      bool hasCloudProvider = true,
      bool localJsonFailedTwice = false,
      bool planProbeFailed = false,
      int estimatedTokens = 0,
      int? localContextSize,
    }) =>
        CloudEscalationPolicy.decide(
          brainMode: brainMode,
          hasLocalModel: hasLocalModel,
          hasCloudProvider: hasCloudProvider,
          localJsonFailedTwice: localJsonFailedTwice,
          planProbeFailed: planProbeFailed,
          estimatedTokens: estimatedTokens,
          localContextSize: localContextSize,
        );

    test('explicit request (brain mode cloud) always escalates', () {
      final d = decide(brainMode: 'cloud', hasLocalModel: false,
          hasCloudProvider: false);
      expect(d.escalate, isTrue);
      expect(d.reason, CloudEscalationReason.explicitRequest);
    });

    test('local-only mode never escalates, for any reason', () {
      expect(
          decide(brainMode: 'local', localJsonFailedTwice: true).escalate,
          isFalse);
      expect(
          decide(
                  brainMode: 'local',
                  planProbeFailed: true,
                  estimatedTokens: 99999,
                  localContextSize: 1000)
              .escalate,
          isFalse);
    });

    test('no local model means no escalation decision to make', () {
      expect(
          decide(hasLocalModel: false, localJsonFailedTwice: true).escalate,
          isFalse);
    });

    test('JSON failure twice escalates only when a provider exists',
        () {
      // With a provider saved, a broken tool call twice escalates.
      final d = decide(localJsonFailedTwice: true, hasCloudProvider: true);
      expect(d.escalate, isTrue);
      expect(d.reason, CloudEscalationReason.jsonFailure);
    });

    test('JSON failure twice stays local with no provider key', () {
      // Without a provider there is no cloud to escalate to: the
      // loop keeps the local reply (and the cut-off safety net
      // handles a truncated tool call) instead of storing a
      // misleading "using cloud" note for a call that never
      // happened. Live proof 2026-12-03.
      final d = decide(localJsonFailedTwice: true, hasCloudProvider: false);
      expect(d.escalate, isFalse);
      expect(d.reason, CloudEscalationReason.none);
    });

    test('complex plan escalates only when a provider exists', () {
      expect(
          decide(planProbeFailed: true).reason,
          CloudEscalationReason.complexPlan);
      expect(decide(planProbeFailed: true).escalate, isTrue);
      expect(
          decide(planProbeFailed: true, hasCloudProvider: false).escalate,
          isFalse);
    });

    test('context window: over 80% escalates, under stays local', () {
      expect(
          decide(estimatedTokens: 4000, localContextSize: 4096).escalate,
          isTrue);
      expect(
          decide(estimatedTokens: 4000, localContextSize: 4096).reason,
          CloudEscalationReason.contextWindow);
      expect(
          decide(estimatedTokens: 3000, localContextSize: 4096).escalate,
          isFalse);
    });

    test('context window: exactly 80% does not escalate, one over does',
        () {
      expect(decide(estimatedTokens: 800, localContextSize: 1000).escalate,
          isFalse);
      expect(decide(estimatedTokens: 801, localContextSize: 1000).escalate,
          isTrue);
    });

    test('context window: unknown size never escalates (fail-safe local)',
        () {
      expect(
          decide(estimatedTokens: 99999, localContextSize: null).escalate,
          isFalse);
      expect(
          decide(estimatedTokens: 99999, localContextSize: 0).escalate,
          isFalse);
    });

    test('context window: no provider means no escalation', () {
      expect(
          decide(
                  estimatedTokens: 4000,
                  localContextSize: 4096,
                  hasCloudProvider: false)
              .escalate,
          isFalse);
    });

    test('nothing wrong means stay local', () {
      expect(decide().escalate, isFalse);
      expect(decide().reason, CloudEscalationReason.none);
    });
  });

  group('AgentService askModel routing (fake brain + fake cloud)', () {
    late Directory dir;
    late _FakeCloud cloud;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('cloud_esc_test');
      Hive.init(dir.path);
      final hive = await HiveService().init();
      Get.put(hive);
      await hive.setSetting(AppConstants.keyGroqKey, 'gsk-test-key');
      cloud = _FakeCloud();
      Get.put<CloudService>(cloud);
    });

    tearDown(() async {
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
    });

    AgentService agentWithBrain(_ScriptedBrain brain) {
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);
      return AgentService();
    }

    test('JSON failure twice escalates to cloud (behaviour kept)', () async {
      final agent = agentWithBrain(_ScriptedBrain([
        '{"tool": "guestWrite", "path":',
        '{"tool": "guestWrite", "path":',
      ]));
      cloud.canned = 'cloud fixed it';
      final reply = await agent.askModel(
        prompt: 'do it',
        systemPrompt: 'sys',
      );
      expect(reply.brain, 'cloud');
      expect(reply.escalated, isTrue);
      expect(reply.text, 'cloud fixed it');
      expect(cloud.calls, 1);
    });

    test('local-only mode never escalates on broken JSON', () async {
      final agent = agentWithBrain(_ScriptedBrain([
        '{"tool": "guestWrite", "path":',
        '{"tool": "guestWrite", "path":',
      ]));
      agent.brainMode.value = 'local';
      final reply = await agent.askModel(
        prompt: 'do it',
        systemPrompt: 'sys',
      );
      expect(reply.brain, 'local');
      expect(reply.escalated, isFalse);
      expect(cloud.calls, 0);
    });

    test('explicit request (brain mode cloud) goes straight to cloud',
        () async {
      final brain = _ScriptedBrain(['local answer']);
      final agent = agentWithBrain(brain);
      agent.brainMode.value = 'cloud';
      final reply = await agent.askModel(
        prompt: 'do it',
        systemPrompt: 'sys',
      );
      expect(reply.brain, 'cloud');
      expect(brain.used, 0);
      expect(cloud.calls, 1);
    });

    test('packet over 80% of the local window escalates to cloud',
        () async {
      final brain = _ScriptedBrain(['local answer']);
      brain.contextTokensTotal.value = 1000;
      final agent = agentWithBrain(brain);
      final reply = await agent.askModel(
        prompt: 'do it',
        systemPrompt: 'x' * 4000,
      );
      expect(reply.brain, 'cloud');
      expect(reply.escalated, isTrue);
      expect(brain.used, 0);
      expect(cloud.calls, 1);
    });

    test('packet under 80% of the window stays local', () async {
      final brain = _ScriptedBrain(['local answer']);
      brain.contextTokensTotal.value = 1000;
      final agent = agentWithBrain(brain);
      final reply = await agent.askModel(
        prompt: 'do it',
        systemPrompt: 'x' * 2000,
      );
      expect(reply.brain, 'local');
      expect(reply.text, 'local answer');
      expect(cloud.calls, 0);
    });

    test('unknown window size never escalates (fail-safe local)', () async {
      final brain = _ScriptedBrain(['local answer']);
      // contextTokensTotal stays 0: no size was ever reported.
      final agent = agentWithBrain(brain);
      final reply = await agent.askModel(
        prompt: 'do it',
        systemPrompt: 'x' * 4000,
      );
      expect(reply.brain, 'local');
      expect(cloud.calls, 0);
    });

    test('Strict privacy redacts secrets before the cloud call',
        () async {
      final agent = agentWithBrain(_ScriptedBrain(['local answer']));
      agent.privacyStrict.value = true;
      final result = await agent.verifyWithCloud(
        claim: 'the key is sk-abc1234567890',
        evidence: 'none',
      );
      expect(result, 'cloud answer');
      final sent =
          cloud.lastMessages!.map((m) => m['content'] ?? '').join('\n');
      expect(sent, contains('[REDACTED]'));
      expect(sent, isNot(contains('sk-abc1234567890')));
      expect(cloud.calls, 1);
    });

    test('Normal privacy sends the text unchanged (current behaviour)',
        () async {
      final agent = agentWithBrain(_ScriptedBrain(['local answer']));
      expect(agent.privacyStrict.value, isFalse);
      await agent.verifyWithCloud(
        claim: 'the key is sk-abc1234567890',
        evidence: 'none',
      );
      final sent =
          cloud.lastMessages!.map((m) => m['content'] ?? '').join('\n');
      expect(sent, contains('sk-abc1234567890'));
      expect(sent, isNot(contains('[REDACTED]')));
    });

    test('verify / summarise return empty with no provider key', () async {
      await Get.delete<CloudService>(force: true);
      final agent = agentWithBrain(_ScriptedBrain(['local answer']));
      expect(await agent.verifyWithCloud(claim: 'x', evidence: 'y'), '');
      expect(await agent.summarizeWithCloud('some text'), '');
      expect(cloud.calls, 0);
    });

    test('verify / summarise return empty when the cloud errors', () async {
      final agent = agentWithBrain(_ScriptedBrain(['local answer']));
      cloud.canned = 'ERROR: provider is down';
      expect(await agent.verifyWithCloud(claim: 'x', evidence: 'y'), '');
      expect(await agent.summarizeWithCloud('some text'), '');
    });

    test('runCloudCheck stores the result as a note, never in chat',
        () async {
      final agent = agentWithBrain(_ScriptedBrain(['local answer']));
      agent.lastRunFinalText.value = 'Created notes.md.';
      cloud.canned = 'CONFIRMED — notes.md was created.';
      await agent.runCloudCheck('verify');
      expect(agent.cloudCheckResult.value,
          startsWith('Cloud check: CONFIRMED'));
      expect(agent.cloudCheckBusy.value, isFalse);
      expect(cloud.calls, 1);
    });

    test('runCloudCheck is a no-op with no final answer', () async {
      final agent = agentWithBrain(_ScriptedBrain(['local answer']));
      await agent.runCloudCheck('verify');
      expect(agent.cloudCheckResult.value, isNull);
      expect(cloud.calls, 0);
    });
  });

  group('complex-plan escalation end to end (runToolLoop)', () {
    const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');
    late Directory dir;
    late _FakeCloud cloud;

    const cloudPlan =
        '{"goal": "Create notes and share it", "steps": [{"id": 1, '
        '"title": "Create notes.md", "doneWhen": "notes.md exists", '
        '"toolHint": "guestWrite"}, {"id": 2, "title": "Share notes.md", '
        '"doneWhen": "file card shown", "toolHint": "guestShare"}]}';

    Future<void> setUpLoop(List<String> brainReplies) async {
      dir = await Directory.systemTemp.createTemp('cloud_plan_test');
      Hive.init(dir.path);
      final hive = await HiveService().init();
      Get.put(hive);
      await hive.setSetting(AppConstants.keyGroqKey, 'gsk-test-key');
      cloud = _FakeCloud()..canned = cloudPlan;
      Get.put<CloudService>(cloud);
      final brain = _ScriptedBrain(brainReplies);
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
          case 'agentGuestWrite':
            return 'wrote 8 bytes to /home/agent/notes.md';
          case 'agentGuestShare':
            return {
              'name': 'notes.md',
              'phonePath': '/storage/emulated/0/Download/PrivateLM/notes.md',
              'size': 8,
              'uri': 'content://media/notes.md',
            };
          default:
            return null;
        }
      });
    }

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, null);
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
    });

    test('a broken local plan retries once, then the cloud plan runs',
        () async {
      await setUpLoop([
        // Round 1 probe: a plan attempt that does not parse.
        '{"goal": "Create notes", "steps": [{"id": 1, '
            '"title": "Create notes.md"',
        // Simpler retry: still a broken plan attempt.
        '{"goal": "Create notes", "steps": [{"id": 1',
        // Step 1 (cloud plan adopted): create the file.
        '{"tool":"guestWrite","path":"notes.md","content":"- apples"}',
        // Step 2: share it.
        '{"tool":"guestShare","path":"notes.md"}',
        // Plan done: final answer.
        'Done — created and shared notes.md.',
      ]);
      final agent = AgentService();
      final result = await agent.runToolLoop(
        history: const [
          {
            'role': 'user',
            'content':
                'Create notes.md with the shopping list and then share it',
          },
        ],
        lastUserText:
            'Create notes.md with the shopping list and then share it',
        systemPrompt: 'sys',
      );
      expect(result.finalText, contains('Done — created and shared'));
      expect(result.stopped, isFalse);
      expect(cloud.calls, 1, reason: 'exactly one cloud call in round 1');
      expect(
          result.toolUses.any((l) => l.contains('local plan was unclear')),
          isTrue);
      expect(agent.lastRunFinalText.value, result.finalText);
    });

    test('no provider: a broken plan falls through to free-form, no crash',
        () async {
      await setUpLoop([
        '{"goal": "Create notes", "steps": [{"id": 1, '
            '"title": "Create notes.md"',
        '{"goal": "Create notes", "steps": [{"id": 1',
      ]);
      await Get.delete<CloudService>(force: true);
      final agent = AgentService();
      final result = await agent.runToolLoop(
        history: const [
          {
            'role': 'user',
            'content':
                'Create notes.md with the shopping list and then share it',
          },
        ],
        lastUserText:
            'Create notes.md with the shopping list and then share it',
        systemPrompt: 'sys',
      );
      // The cut-off fragment is never shown as the final answer: the
      // loop retries once for the complete plan (the cut-off safety
      // net) and the coherent retry answer becomes the final text —
      // still no cloud call, no crash, no invented plan.
      expect(result.finalText, 'Done.');
      expect(cloud.calls, 0);
    });

    test('a plain-text round-1 answer is not a failed plan (no escalation)',
        () async {
      await setUpLoop(['Just answer me in plain text.']);
      final agent = AgentService();
      final result = await agent.runToolLoop(
        history: const [
          {'role': 'user', 'content': 'Tell me a joke and then stop'},
        ],
        lastUserText: 'Tell me a joke and then stop',
        systemPrompt: 'sys',
      );
      expect(result.finalText, 'Just answer me in plain text.');
      expect(cloud.calls, 0);
    });
  });
}
