import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/chat_controller.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/services/agent_memory_service.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

/// Scripted brain that answers in prose, like the live failure: the
/// model says "Got it" and never calls listTools/remember. Records
/// every history it receives, so the test can prove the fact was
/// saved before the run started and injected into that same run.
class _ProseBrain extends InferenceService {
  _ProseBrain(this.replies);

  final List<String> replies;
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
    histories.add(List<Map<String, String>>.from(conversationHistory ?? []));
    if (_next >= replies.length) return 'Done.';
    return replies[_next++];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('extractRememberRequest', () {
    test('English triggers extract the fact', () {
      expect(
        extractRememberRequest('Remember my test animal is a red fox'),
        'my test animal is a red fox',
      );
      expect(
        extractRememberRequest('Remember that my test animal is a red fox'),
        'my test animal is a red fox',
      );
      expect(
        extractRememberRequest('Remember this: my test animal is a red fox'),
        'my test animal is a red fox',
      );
      expect(
        extractRememberRequest("Don't forget my test animal is a red fox"),
        'my test animal is a red fox',
      );
      expect(
        extractRememberRequest('Keep in mind my test animal is a red fox'),
        'my test animal is a red fox',
      );
      expect(
        extractRememberRequest(
            'Keep in mind that my test animal is a red fox'),
        'my test animal is a red fox',
      );
      expect(
        extractRememberRequest('Note that my test animal is a red fox'),
        'my test animal is a red fox',
      );
      // Case-insensitive, and the live failing sentence.
      expect(
        extractRememberRequest(
            'remember for this test my test animal is a red fox'),
        'for this test my test animal is a red fox',
      );
      expect(
        extractRememberRequest(
            'Please remember my test animal is a red fox'),
        'my test animal is a red fox',
      );
    });

    test('Arabic triggers extract the fact', () {
      expect(
        extractRememberRequest('تذكر حيواني هو ثعلب أحمر'),
        'حيواني هو ثعلب أحمر',
      );
      expect(
        extractRememberRequest('تذكر أن حيواني هو ثعلب أحمر'),
        'حيواني هو ثعلب أحمر',
      );
      expect(
        extractRememberRequest('تذكري أن حيواني هو ثعلب أحمر'),
        'حيواني هو ثعلب أحمر',
      );
      expect(
        extractRememberRequest('احفظ حيواني هو ثعلب أحمر'),
        'حيواني هو ثعلب أحمر',
      );
      expect(
        extractRememberRequest('لا تنسى حيواني هو ثعلب أحمر'),
        'حيواني هو ثعلب أحمر',
      );
      expect(
        extractRememberRequest('لا تنسي حيواني هو ثعلب أحمر'),
        'حيواني هو ثعلب أحمر',
      );
    });

    test('"remember to <verb>" is a reminder, not a fact', () {
      expect(extractRememberRequest('Remember to buy milk'), isNull);
      expect(
          extractRememberRequest("Don't forget to buy milk"), isNull);
      expect(
          extractRememberRequest('Remember to call mama tomorrow'), isNull);
      // "tomorrow" merely starts with "to" — still a fact.
      expect(
        extractRememberRequest('Remember tomorrow is Friday'),
        'tomorrow is Friday',
      );
    });

    test('questions are recall, not a save', () {
      expect(
        extractRememberRequest('Do you remember my test animal?'),
        isNull,
      );
      expect(
        extractRememberRequest('Do you remember my test animal'),
        isNull,
      );
      expect(
        extractRememberRequest('Can you remember what I told you?'),
        isNull,
      );
      expect(
        extractRememberRequest('What is my test animal?'),
        isNull,
      );
      expect(
        extractRememberRequest('هل تذكر حيواني؟'),
        isNull,
      );
    });

    test('empty, trigger-only and non-requests return null', () {
      expect(extractRememberRequest(''), isNull);
      expect(extractRememberRequest('   '), isNull);
      expect(extractRememberRequest('Remember'), isNull);
      expect(extractRememberRequest('Remember   '), isNull);
      expect(extractRememberRequest('Remember: '), isNull);
      expect(extractRememberRequest('Remember that'), isNull);
      expect(extractRememberRequest('تذكر'), isNull);
      expect(
        extractRememberRequest('My test animal is a red fox'),
        isNull,
      );
      expect(
        extractRememberRequest('I will remember this forever'),
        isNull,
      );
    });
  });

  group('sendMessage saves an explicit remember request', () {
    const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');
    late Directory dir;
    late AgentMemoryService memory;
    late _ProseBrain brain;
    late ChatController chat;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('memory_extract_test');
      Hive.init(dir.path);
      final hive = await HiveService().init();
      Get.put(hive);
      Get.put(SettingsController());
      brain = _ProseBrain(['Got it — red fox, noted.']);
      brain.isModelLoaded.value = true;
      Get.put<InferenceService>(brain);
      Get.put(AgentService());
      memory = AgentMemoryService();
      Get.put<AgentMemoryService>(memory);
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
      chat = ChatController();
      Get.put<ChatController>(chat);
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, null);
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
    });

    test('"Remember …" saves the fact before the run, and the run '
        'already sees it', () async {
      chat.textController.text =
          'Remember for this test my test animal is a red fox';
      await chat.sendMessage();

      expect(
        memory.facts,
        contains('for this test my test animal is a red fox'),
      );
      // The model answered in prose and never called remember — the
      // fact still landed, and the same run's context already
      // injected it via the run-context turn.
      expect(
        brain.histories.any((h) => h.any((m) =>
            (m['content'] ?? '').contains('red fox'))),
        isTrue,
      );
      // No extra message was shown for the save: the model reply is
      // the only assistant message.
      expect(
        chat.messages.where((m) => m.role == 'assistant').length,
        1,
      );
    });

    test('a plain statement without a trigger saves nothing', () async {
      chat.textController.text = 'My test animal is a red fox';
      await chat.sendMessage();
      expect(memory.facts, isEmpty);
    });

    test('a "remember to" reminder saves nothing', () async {
      chat.textController.text = 'Remember to buy milk';
      await chat.sendMessage();
      expect(memory.facts, isEmpty);
    });

    test('memory toggle off saves nothing', () async {
      await memory.setEnabled(false);
      chat.textController.text =
          'Remember for this test my test animal is a red fox';
      await chat.sendMessage();
      expect(memory.facts, isEmpty);
    });
  });
}
