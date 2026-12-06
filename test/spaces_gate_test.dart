import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/chat_controller.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/models/chat_session.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/models/space.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

/// Phase 4, slice 6 — spaces are opt-in and off by default.
///
/// Off must mean the app behaves exactly as it did before spaces: no
/// space bound to a new chat, no prompt card, no cloud lock, no policy
/// handed to the agent loop, and the stored last space never rewritten.
/// On must mean the slices 1–5 behaviour, unchanged.
void main() {
  late Directory dir;
  late HiveService hive;
  late SettingsController settings;
  late ChatController chat;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('spaces_gate_test');
    Hive.init(dir.path);
    hive = await HiveService().init();
    Get.put<HiveService>(hive);
    settings = SettingsController();
    Get.put<SettingsController>(settings);
    Get.put<InferenceService>(InferenceService());
    chat = ChatController();
    Get.put<ChatController>(chat);
  });

  tearDown(() async {
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
  });

  group('off by default', () {
    test('the switch is false and no space policy is exposed', () {
      expect(settings.spacesEnabled.value, isFalse);
      expect(hive.getSetting<bool>(AppConstants.keySpacesEnabled), isNull);
      expect(chat.spacesEnabled, isFalse);
      expect(chat.policySpace, isNull);
    });

    test('a new chat carries no space at all', () {
      chat.createNewChat();
      final stored =
          hive.sessionsBox.get(chat.currentSessionId.value) as Map;
      expect(stored['spaceId'], isNull);
      // Nothing was remembered either.
      expect(hive.getSetting<String>(AppConstants.keyLastSpaceId), isNull);
    });

    test('opening a bound chat does not rebind the live space', () async {
      await hive.saveSession(
        's-code',
        ChatSession(id: 's-code', spaceId: 'coding').toMap(),
      );
      chat.loadSessions();
      chat.openChat('s-code');
      // The session keeps its stored id; the live policy is not applied.
      expect(hive.sessionsBox.get('s-code')!['spaceId'], 'coding');
      expect(chat.activeSpaceId.value, 'general');
      expect(chat.policySpace, isNull);
    });

    test('setActiveSpace is ignored and the saved choice survives', () async {
      await hive.setSetting(AppConstants.keyLastSpaceId, 'coding');

      await chat.setActiveSpace('private');

      expect(chat.activeSpaceId.value, 'general');
      expect(hive.getSetting<String>(AppConstants.keyLastSpaceId), 'coding');
    });

    test('the system prompt has no space card', () {
      final base = settings.effectiveSystemPromptForModel('');
      // Bots are on by default, so the General Bot card rides the
      // prompt even while spaces are off — but no space card does.
      expect(chat.effectiveSystemPrompt,
          '${Bot.generalBot.promptCard}\n\n$base');
      expect(chat.effectiveSystemPrompt, isNot(contains('Work in the')));
    });

    test('a live Private id locks nothing while the feature is off', () {
      chat.activeSpaceId.value = 'private';
      expect(
        chat.spaceCloudRefusal(
          inferenceMode: 'cloud',
          localModelLoaded: false,
        ),
        isNull,
      );
    });

    test('a chat created off stays unbound after a previous choice', () async {
      // Pretend the user had picked Private before turning spaces off.
      await hive.setSetting(AppConstants.keyLastSpaceId, 'private');
      await settings.setSpacesEnabled(true);
      await chat.setActiveSpace('private');
      await settings.setSpacesEnabled(false);

      chat.createNewChat();
      final stored =
          hive.sessionsBox.get(chat.currentSessionId.value) as Map;
      expect(stored['spaceId'], isNull);
      // The saved choice itself is kept for when spaces return.
      expect(hive.getSetting<String>(AppConstants.keyLastSpaceId), 'private');
    });
  });

  group('enabled', () {
    setUp(() {
      settings.spacesEnabled.value = true;
    });

    test('a new chat carries the chosen space and remembers it', () async {
      await chat.setActiveSpace('coding');
      chat.createNewChat();

      final stored =
          hive.sessionsBox.get(chat.currentSessionId.value) as Map;
      expect(stored['spaceId'], 'coding');
      expect(hive.getSetting<String>(AppConstants.keyLastSpaceId), 'coding');
    });

    test('the space card leads the system prompt', () async {
      await chat.setActiveSpace('coding');
      // The bot card leads (bots are always on); the space card
      // follows it, ahead of the user's own prompt.
      expect(
        chat.effectiveSystemPrompt,
        startsWith(Bot.generalBot.promptCard),
      );
      expect(
        chat.effectiveSystemPrompt,
        contains(
            '${Bot.generalBot.promptCard}\n\n${Space.byId('coding').promptCard}'),
      );
    });

    test('Private locks the cloud again', () async {
      await chat.setActiveSpace('private');
      final refusal = chat.spaceCloudRefusal(
        inferenceMode: 'cloud',
        localModelLoaded: false,
      );
      expect(refusal, isNotNull);
      expect(refusal, contains('local-only'));
    });

    test('off ignores the choice; on restores it without a relaunch',
        () async {
      await chat.setActiveSpace('coding');
      expect(chat.policySpace?.id, 'coding');

      await settings.setSpacesEnabled(false);
      expect(hive.getSetting<String>(AppConstants.keyLastSpaceId), 'coding');
      expect(chat.policySpace, isNull);

      await settings.setSpacesEnabled(true);
      expect(chat.policySpace?.id, 'coding');
    });
  });
}
