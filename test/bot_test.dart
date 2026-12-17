import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/services/tool_registry.dart';

/// Bots, slice 1 — the bot value model.
///
/// Bots are separate from spaces: the acceptance line is "a bot is
/// who you talk to, a space is where the work happens". The tests
/// below prove the three built-ins mechanically, and every tool name
/// a default bot names must exist in the real registry, so the two
/// files can never drift.
void main() {
  group('built-in bots', () {
    test('there are three, with unique ids and names', () {
      expect(Bot.builtIns.length, 3);
      final ids = Bot.builtIns.map((b) => b.id).toList();
      final names = Bot.builtIns.map((b) => b.name).toList();
      expect(ids.toSet().length, ids.length);
      expect(names.toSet().length, names.length);
      expect(
          ids, containsAll([Bot.generalBotId, Bot.chatBotId, Bot.phoneBotId]));
    });

    test('every named tool is a real registry tool', () {
      final known = ToolRegistry.all.map((t) => t.name).toSet();
      for (final bot in Bot.builtIns) {
        final tools = bot.allowedTools;
        if (tools == null) continue; // General Bot: every tool.
        final unknown = tools.where((t) => !known.contains(t)).toList();
        expect(unknown, isEmpty,
            reason: '${bot.id} names unknown tools: $unknown');
      }
    });

    test('General Bot allows every tool', () {
      final bot = Bot.generalBot;
      expect(bot.allowedTools, isNull);
      expect(bot.allowsTool('guestShell'), isTrue);
      expect(bot.allowsTool('tap'), isTrue);
      expect(bot.allowsTool('listTools'), isTrue);
      final known = ToolRegistry.all.map((t) => t.name).toList();
      expect(bot.allowedFrom(known).toSet(), known.toSet());
    });

    test('Chat Bot allows no tools at all', () {
      final bot = Bot.byId(Bot.chatBotId);
      expect(bot.allowedTools, isEmpty);
      expect(bot.isChatBot, isTrue);
      expect(bot.allowsTool('listTools'), isFalse);
      expect(bot.allowsTool('guestShell'), isFalse);
      expect(bot.allowedFrom(['listTools', 'guestShell']), isEmpty);
    });

    test('Phone Bot allows phone tools, not guest tools', () {
      final bot = Bot.byId(Bot.phoneBotId);
      expect(bot.isChatBot, isFalse);
      // Stored list is exactly its tool bundle tools + listTools — the
      // browser tools and remember the seed used to carry are dead:
      // the slice-4 tool bundle filter drops them before the engine ever
      // sees them, so they must not be stored at all.
      expect(bot.allowedTools, [
        'listTools',
        'now',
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
      ]);
      for (final tool in [
        'listTools',
        'tap',
        'clickText',
        'swipe',
        'dumpScreen',
        'wirelessShell',
      ]) {
        expect(bot.allowsTool(tool), isTrue, reason: tool);
      }
      for (final tool in [
        'guestShell',
        'guestWrite',
        'guestRead',
        'remember',
        'guestBrowserNavigate',
        'guestBrowserScreenshot',
      ]) {
        expect(bot.allowsTool(tool), isFalse, reason: tool);
      }
    });

    test('ids never repeat a tool (no accidental double entry)', () {
      for (final bot in Bot.builtIns) {
        final tools = bot.allowedTools;
        if (tools == null) continue;
        expect(tools.toSet().length, tools.length, reason: bot.id);
      }
    });

    test('prompt cards name the bot and carry its instructions', () {
      for (final bot in Bot.builtIns) {
        expect(bot.promptCard, contains(bot.name));
        expect(bot.promptCard, contains(bot.systemCard));
      }
      expect(Bot.byId(Bot.chatBotId).promptCard, contains('no tools'));
    });

    test('toMap/fromMap round-trips, including null and empty lists', () {
      for (final bot in Bot.builtIns) {
        final restored = Bot.fromMap(bot.toMap());
        expect(restored.id, bot.id);
        expect(restored.name, bot.name);
        expect(restored.description, bot.description);
        expect(restored.kind, bot.kind);
        expect(restored.icon, bot.icon);
        expect(restored.systemCard, bot.systemCard);
        expect(restored.allowedTools, bot.allowedTools);
        expect(restored.memory.scope, bot.memory.scope);
        expect(restored.cloud, bot.cloud);
        expect(restored.preferredBrain, bot.preferredBrain);
        expect(restored.isBuiltIn, bot.isBuiltIn);
      }
    });

    test('byId falls back to General Bot for unknown ids', () {
      expect(Bot.byId('no-such-bot').id, Bot.generalBotId);
      expect(Bot.byId(null).id, Bot.generalBotId);
      expect(Bot.generalBot.id, Bot.generalBotId);
    });

    test('every built-in prefers the local brain', () {
      for (final bot in Bot.builtIns) {
        expect(bot.preferredBrain, 'local', reason: bot.id);
      }
    });

    test('every built-in keeps bot-scoped long-term memory', () {
      for (final bot in Bot.builtIns) {
        expect(bot.memory.scope, BotMemoryScope.bot, reason: bot.id);
        expect(bot.memory.longTerm, isTrue, reason: bot.id);
        expect(bot.memory.readGlobal, isTrue, reason: bot.id);
        expect(bot.cloud, BotCloudPolicy.allowed, reason: bot.id);
      }
    });
  });
}
