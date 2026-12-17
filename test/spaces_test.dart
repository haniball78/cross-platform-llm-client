import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/models/space.dart';
import 'package:privatelm/services/tool_registry.dart';

/// Phase 4, slice 1 — the space value model.
///
/// The acceptance line of the plan is "Coding does not have the same
/// permissions as Private"; the tests below prove it mechanically, and
/// every tool name a default space names must exist in the real
/// registry, so the two files can never drift.
void main() {
  group('built-in spaces', () {
    test('there are five, with unique ids and names', () {
      expect(Space.builtIns.length, 5);
      final ids = Space.builtIns.map((s) => s.id).toList();
      final names = Space.builtIns.map((s) => s.name).toList();
      expect(ids.toSet().length, ids.length);
      expect(names.toSet().length, names.length);
      expect(ids,
          containsAll(['general', 'coding', 'phone', 'writing', 'private']));
    });

    test('every allowed tool is a real registry tool', () {
      final known = ToolRegistry.all.map((t) => t.name).toSet();
      for (final space in Space.builtIns) {
        expect(space.allowedTools, isNotEmpty, reason: space.id);
        final unknown =
            space.allowedTools.where((t) => !known.contains(t)).toList();
        expect(unknown, isEmpty,
            reason: '${space.id} names unknown tools: $unknown');
      }
    });

    test('listTools is the entry point of every space', () {
      for (final space in Space.builtIns) {
        expect(space.allowsTool('listTools'), isTrue, reason: space.id);
      }
    });

    test('no space allows the whole catalog', () {
      final known = ToolRegistry.all.map((t) => t.name).toSet();
      for (final space in Space.builtIns) {
        expect(space.allowedTools.toSet(), isNot(known), reason: space.id);
      }
    });

    test('ids never repeat a tool (no accidental double entry)', () {
      for (final space in Space.builtIns) {
        expect(space.allowedTools.toSet().length, space.allowedTools.length,
            reason: space.id);
      }
    });
  });

  group('permissions per space', () {
    Space of(String id) => Space.byId(id);

    test('acceptance: Coding and Private do not share permissions', () {
      final coding = of('coding');
      final private = of('private');
      // The plan's acceptance line: the two spaces are not equivalent.
      expect(coding.allowedTools.toSet(), isNot(private.allowedTools.toSet()));
      // Coding reaches capabilities Private does not (shell, background,
      // cloud CLIs, network). Private is a subset by design — least
      // privilege — so the reverse need not hold.
      expect(coding.allowedTools.any((t) => !private.allowsTool(t)), isTrue);
    });

    test('Coding has the guest shell, background jobs and CLI coders', () {
      final coding = of('coding');
      expect(coding.allowsTool('guestShell'), isTrue);
      expect(coding.allowsTool('backgroundShell'), isTrue);
      expect(coding.allowsTool('opencodeRun'), isTrue);
      expect(coding.allowsTool('claudeRun'), isTrue);
      // …but no phone-control tools: it works in Linux, not on the phone.
      expect(coding.allowsTool('tap'), isFalse);
      expect(coding.allowsTool('dumpScreen'), isFalse);
    });

    test('Phone Automation has the screen tools and wireless, no shell', () {
      final phone = of('phone');
      for (final t in [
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
        'scroll',
        'copyText',
        'setAlarm',
        'createReminder',
        'wirelessStatus',
        'wirelessShell',
      ]) {
        expect(phone.allowsTool(t), isTrue, reason: t);
      }
      expect(phone.allowsTool('guestShell'), isFalse);
      expect(phone.allowsTool('backgroundShell'), isFalse);
    });

    test('Writing has read/write/docx/search, not the shell', () {
      final writing = of('writing');
      for (final t in [
        'guestRead',
        'guestWrite',
        'guestWriteDocx',
        'guestSearch',
      ]) {
        expect(writing.allowsTool(t), isTrue, reason: t);
      }
      expect(writing.allowsTool('guestShell'), isFalse);
      expect(writing.allowsTool('tap'), isFalse);
    });

    test('Private has no cloud-backed, network or background tools', () {
      final private = of('private');
      for (final t in [
        'opencodeRun',
        'claudeRun',
        'guestDownload',
        'guestBrowserNavigate',
        'guestBrowserScreenshot',
        'backgroundShell',
        'guestShell',
        'remember',
        'webSearch',
        'webFetch',
      ]) {
        expect(private.allowsTool(t), isFalse, reason: t);
      }
      // Local file work stays available.
      expect(private.allowsTool('guestRead'), isTrue);
      expect(private.allowsTool('guestWrite'), isTrue);
      expect(private.allowsTool('guestSearch'), isTrue);
    });

    test('General is lean: memory + web search only', () {
      final general = of('general');
      expect(general.allowsTool('remember'), isTrue);
      expect(general.allowsTool('webSearch'), isTrue);
      expect(general.allowsTool('webFetch'), isTrue);
      // guestSearch is file grep, not web search: not in General.
      expect(general.allowsTool('guestSearch'), isFalse);
      expect(general.allowsTool('guestShell'), isFalse);
      expect(general.allowsTool('tap'), isFalse);
    });

    test('allowsTool rejects an unknown name', () {
      expect(Space.general.allowsTool('notATool'), isFalse);
    });
  });

  group('policies', () {
    test('Private is local-only with no long-term memory', () {
      final private = Space.byId('private');
      expect(private.cloud, SpaceCloudPolicy.localOnly);
      expect(private.memory.longTerm, isFalse);
      expect(private.memory.readGlobal, isFalse);
      expect(private.chatStyle, SpaceChatStyle.privacy);
    });

    test('every other space allows cloud and long-term memory', () {
      for (final space in Space.builtIns.where((s) => s.id != 'private')) {
        expect(space.cloud, SpaceCloudPolicy.allowed, reason: space.id);
        expect(space.memory.longTerm, isTrue, reason: space.id);
        expect(space.memory.readGlobal, isTrue, reason: space.id);
      }
    });

    test('work spaces keep their own facts (space scope)', () {
      for (final id in ['coding', 'phone', 'writing']) {
        expect(Space.byId(id).memory.scope, SpaceMemoryScope.space, reason: id);
      }
      expect(Space.byId('general').memory.scope, SpaceMemoryScope.global);
    });

    test('each space has a short system card and a prompt card', () {
      for (final space in Space.builtIns) {
        expect(space.systemCard.trim(), isNotEmpty, reason: space.id);
        expect(space.systemCard.length, lessThanOrEqualTo(240),
            reason: space.id);
        expect(space.promptCard, contains(space.name));
        expect(space.promptCard, contains(space.systemCard));
      }
    });

    test('tool policy line names the allowed tools', () {
      final coding = Space.byId('coding');
      expect(coding.toolPolicyLine, contains('guestShell'));
      expect(coding.toolPolicyLine, isNot(contains('tap')));
    });
  });

  group('allowedFrom', () {
    test('intersects with availability and keeps the space order', () {
      final coding = Space.byId('coding');
      final available = ['tap', 'guestShell', 'guestRead', 'notATool'];
      expect(coding.allowedFrom(available), ['guestShell', 'guestRead']);
    });

    test('private filters cloud tools even when they are available', () {
      final private = Space.byId('private');
      expect(
        private
            .allowedFrom(['guestRead', 'opencodeRun', 'guestBrowserNavigate']),
        ['guestRead'],
      );
    });

    test('empty availability gives an empty list', () {
      expect(Space.general.allowedFrom(const []), isEmpty);
    });
  });

  group('lookup and copy', () {
    test('byId finds a built-in', () {
      expect(Space.byId('coding').id, 'coding');
      expect(Space.byId('private').id, 'private');
    });

    test('byId falls back to General for unknown or null ids', () {
      expect(Space.byId('gone').id, 'general');
      expect(Space.byId(null).id, 'general');
      expect(Space.general.id, 'general');
    });

    test('copyWith keeps the id and kind, edits the rest', () {
      final edited = Space.byId('coding').copyWith(
        systemCard: 'New rules.',
        allowedTools: const ['listTools'],
      );
      expect(edited.id, 'coding');
      expect(edited.kind, SpaceKind.coding);
      expect(edited.systemCard, 'New rules.');
      expect(edited.allowedTools, ['listTools']);
      expect(edited.chatStyle, SpaceChatStyle.timeline);
      expect(edited.isBuiltIn, isTrue);
    });

    test('a custom space is not built-in', () {
      const custom = Space(
        id: 'custom_1',
        name: 'Custom',
        description: 'User space.',
        kind: SpaceKind.general,
        systemCard: 'Be brief.',
        allowedTools: ['listTools'],
        isBuiltIn: false,
      );
      expect(custom.isBuiltIn, isFalse);
      expect(custom.memory.longTerm, isTrue);
      expect(custom.cloud, SpaceCloudPolicy.allowed);
    });
  });

  group('persistence', () {
    test('toMap/fromMap round-trips every field', () {
      for (final space in Space.builtIns) {
        final back = Space.fromMap(space.toMap());
        expect(back.id, space.id);
        expect(back.name, space.name);
        expect(back.description, space.description);
        expect(back.kind, space.kind);
        expect(back.systemCard, space.systemCard);
        expect(back.allowedTools, space.allowedTools);
        expect(back.chatStyle, space.chatStyle);
        expect(back.cloud, space.cloud);
        expect(back.isBuiltIn, space.isBuiltIn);
        expect(back.memory.scope, space.memory.scope);
        expect(back.memory.longTerm, space.memory.longTerm);
        expect(back.memory.readGlobal, space.memory.readGlobal);
      }
    });

    test('fromMap tolerates missing fields', () {
      final back = Space.fromMap(const {'id': 'x'});
      expect(back.id, 'x');
      expect(back.allowedTools, isEmpty);
      expect(back.memory.longTerm, isTrue);
      expect(back.chatStyle, SpaceChatStyle.bubbles);
      expect(back.cloud, SpaceCloudPolicy.allowed);
      expect(back.isBuiltIn, isTrue);
    });

    test('memory policy round-trips on its own', () {
      const policy = SpaceMemoryPolicy(
        scope: SpaceMemoryScope.space,
        longTerm: false,
        readGlobal: false,
      );
      final back = SpaceMemoryPolicy.fromMap(policy.toMap());
      expect(back.scope, SpaceMemoryScope.space);
      expect(back.longTerm, isFalse);
      expect(back.readGlobal, isFalse);
    });

    test('enum fromName falls back safely', () {
      expect(SpaceKindLabel.fromName('nope'), SpaceKind.general);
      expect(SpaceChatStyleLabel.fromName(null), SpaceChatStyle.bubbles);
      expect(SpaceMemoryScopeLabel.fromName(''), SpaceMemoryScope.global);
      expect(SpaceCloudPolicyLabel.fromName('x'), SpaceCloudPolicy.allowed);
    });
  });
}
