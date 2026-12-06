import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/chat_controller.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/models/chat_message.dart';
import 'package:privatelm/models/chat_session.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/models/space.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

/// Phase 4, slice 2 — wiring: session binding, Hive persistence and the
/// prompt card. The picker itself is a thin sheet over these calls; its
/// device proof comes separately, these tests cover the logic.
void main() {
  late Directory dir;
  late HiveService hive;
  late ChatController chat;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('spaces_wiring_test');
    Hive.init(dir.path);
    hive = await HiveService().init();
    Get.put<HiveService>(hive);
    Get.put<SettingsController>(SettingsController());
    // These cover the enabled behaviour; the off-by-default gate has its
    // own file (spaces_gate_test.dart).
    Get.find<SettingsController>().spacesEnabled.value = true;
    Get.put<InferenceService>(InferenceService());
    chat = ChatController();
    Get.put<ChatController>(chat);
  });

  tearDown(() async {
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
  });

  group('session space binding', () {
    test('spaceId round-trips through toMap/fromMap', () {
      final session = ChatSession(id: 's1', spaceId: 'coding');
      final map = session.toMap();
      expect(map['spaceId'], 'coding');
      expect(ChatSession.fromMap(map).spaceId, 'coding');
    });

    test('a pre-space session reads as no space (General later)', () {
      final old = ChatSession.fromMap({
        'id': 'old',
        'title': 'Old chat',
        'createdAt': DateTime(2026, 1, 1).toIso8601String(),
        'updatedAt': DateTime(2026, 1, 1).toIso8601String(),
      });
      expect(old.spaceId, isNull);
    });

    test('copyWith can set a space without touching the rest', () {
      final s = ChatSession(id: 's2', title: 'T', spaceId: 'general');
      final moved = s.copyWith(spaceId: 'private');
      expect(moved.spaceId, 'private');
      expect(moved.title, 'T');
      expect(moved.id, 's2');
    });
  });

  group('space persistence in Hive', () {
    test('the five built-ins are seeded once and read back', () {
      expect(hive.getSpaces().map((s) => s.id).toList(),
          ['general', 'coding', 'phone', 'writing', 'private']);
      for (final id in ['general', 'coding', 'phone', 'writing', 'private']) {
        expect(hive.settingsBox.containsKey('space_$id'), isTrue, reason: id);
        expect(hive.getSpace(id)?.id, id, reason: id);
      }
    });

    test('an edited built-in wins over the code default', () async {
      final edited = Space.general.copyWith(systemCard: 'Edited card.');
      await hive.saveSpace(edited);
      expect(hive.getSpace('general')!.systemCard, 'Edited card.');
      final fromList = hive.getSpaces().firstWhere((s) => s.id == 'general');
      expect(fromList.systemCard, 'Edited card.');
    });

    test('a custom space is appended after the built-ins', () async {
      const custom = Space(
        id: 'custom_work',
        name: 'Aaa Custom',
        description: 'A user space.',
        kind: SpaceKind.general,
        systemCard: 'Be brief.',
        allowedTools: ['listTools'],
        isBuiltIn: false,
      );
      await hive.saveSpace(custom);
      final all = hive.getSpaces();
      expect(all.length, 6);
      expect(all.last.id, 'custom_work');
      expect(all.last.isBuiltIn, isFalse);
    });

    test('unknown and empty ids resolve to null, not a crash', () {
      expect(hive.getSpace('gone'), isNull);
      expect(hive.getSpace(''), isNull);
    });
  });

  group('ChatController wiring', () {
    test('defaults to General with the full space list', () {
      expect(chat.activeSpaceId.value, 'general');
      expect(chat.activeSpace.id, 'general');
      expect(chat.spaces.length, 5);
    });

    test('a new chat carries the active space and persists it', () async {
      await chat.setActiveSpace('coding');
      chat.createNewChat();

      final id = chat.currentSessionId.value;
      expect(id, isNotEmpty);
      expect(chat.activeSpaceId.value, 'coding');
      final stored = hive.sessionsBox.get(id) as Map;
      expect(stored['spaceId'], 'coding');
      expect(hive.getSetting<String>(AppConstants.keyLastSpaceId), 'coding');
    });

    test(
        'switching on a chat with history starts a new chat; the old '
        'session keeps its space', () async {
      chat.createNewChat();
      final oldId = chat.currentSessionId.value;
      chat.messages.add(ChatMessage(
        id: 'm1',
        chatId: oldId,
        role: 'user',
        content: 'hi',
      ));

      await chat.setActiveSpace('private');

      expect(chat.currentSessionId.value, isNot(oldId));
      expect(chat.activeSpaceId.value, 'private');
      final oldStored = hive.sessionsBox.get(oldId) as Map;
      expect(oldStored['spaceId'], 'general');
      final newStored =
          hive.sessionsBox.get(chat.currentSessionId.value) as Map;
      expect(newStored['spaceId'], 'private');
    });

    test('switching on an empty chat rebinds it in place', () async {
      chat.createNewChat();
      final id = chat.currentSessionId.value;

      await chat.setActiveSpace('writing');

      expect(chat.currentSessionId.value, id);
      expect((hive.sessionsBox.get(id) as Map)['spaceId'], 'writing');
    });

    test('opening a chat restores its space; old chats are General', () async {
      await hive.eachSessionSeedForTest();
      chat.loadSessions();

      chat.openChat('s-code');
      expect(chat.activeSpaceId.value, 'coding');

      chat.openChat('s-old');
      expect(chat.activeSpaceId.value, 'general');
    });

    test('an unknown space id falls back to General, never empty', () async {
      await chat.setActiveSpace('deleted_custom');
      expect(chat.activeSpaceId.value, 'general');
      expect(chat.activeSpace.id, 'general');
    });
  });

  group('prompt card injection', () {
    test('the active space card leads the system prompt', () async {
      await chat.setActiveSpace('coding');
      final prompt = chat.effectiveSystemPrompt;
      // The bot card leads (bots are always on); the space card
      // follows it, ahead of the user's own prompt.
      expect(prompt, startsWith(Bot.generalBot.promptCard));
      expect(
        prompt,
        contains(
            '${Bot.generalBot.promptCard}\n\n${Space.byId('coding').promptCard}'),
      );
      expect(prompt, contains(AppConstants.systemPrompt));
    });

    test('Private carries its lock rule into the prompt', () async {
      await chat.setActiveSpace('private');
      final prompt = chat.effectiveSystemPrompt;
      expect(prompt, contains('Work in the Private space.'));
      expect(prompt, contains('local models only'));
    });
  });
}

/// Seeds two sessions straight into Hive: one bound to coding, one from
/// before spaces existed. Kept as an extension so the test body reads as
/// the scenario, not as box plumbing.
extension on HiveService {
  Future<void> eachSessionSeedForTest() async {
    await saveSession(
      's-code',
      ChatSession(id: 's-code', spaceId: 'coding').toMap(),
    );
    await saveSession('s-old', ChatSession(id: 's-old').toMap());
  }
}
