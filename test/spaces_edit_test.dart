import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/core/ui.dart';
import 'package:privatelm/models/space.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/tool_registry.dart';
import 'package:privatelm/views/spaces_view.dart';

/// Phase 4, slice 4 — the Spaces settings screen and editor.
///
/// Two layers:
/// - plain tests on the real Hive store: a saved edit round-trips,
///   a relaunch never overwrites it, and built-ins cannot be deleted;
/// - widget tests on the real views with a recording HiveService, so a
///   tap through the form proves what would be written without depending
///   on Hive's disk writes under fake async.
/// Scroll a target fully into view before tapping: editors are taller
/// than the 480x800 test viewport, and a tap whose centre lies
/// off-screen silently misses.
Future<void> _reveal(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(finder, 200,
      scrollable: find.byType(Scrollable).first);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late _RecordingHive hive;
  late HiveService realHive;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('spaces_edit_test');
    Hive.init(dir.path);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async {
        if (call.method == 'getApplicationDocumentsDirectory' ||
            call.method == 'getApplicationSupportDirectory') {
          return dir.path;
        }
        return null;
      },
    );
    // google_fonts fetches Inter at runtime unless its on-disk cache is
    // populated; seed it exactly like the other widget tests.
    final iconBytes =
        (await rootBundle.load('fonts/MaterialIcons-Regular.otf'))
            .buffer
            .asUint8List();
    const fontHashes = <String, String>{
      'regular':
          'ecdb53099b1a68cd24c6900ea5beeafec81bd3c8cb9d0f3c51b9986583ba3982',
      '500':
          '492dec3bc33255f9d81bd5fb18704ad72f96f9b9318e4171bc9f9be9dd4bf44b',
      '600':
          'd7ba633bab7f40576e539a7e934a1301d7618dceea59c743de477c2c493462fc',
      '700':
          'b7e339223d56e8c4210c86f1ba87b3d43d6c47e03956ea56f0a7a938ae61b2a3',
    };
    for (final entry in fontHashes.entries) {
      await File('${dir.path}/Inter_${entry.key}_${entry.value}.ttf')
          .writeAsBytes(iconBytes);
    }
    hive = _RecordingHive();
    await hive.init();
    realHive = await HiveService().init();
    Get.put<HiveService>(hive);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
    Get.reset();
    try {
      await Hive.deleteFromDisk().timeout(const Duration(seconds: 5));
    } catch (_) {
      // A box that never opened; the temp dir removal below is enough.
    }
    await dir.delete(recursive: true);
  });

  group('space store (real Hive)', () {
    test('an edited space round-trips every policy field', () async {
      final edited = Space.general.copyWith(
        name: 'My General',
        description: 'Edited description.',
        systemCard: 'Edited rules.',
        allowedTools: ['listTools', 'guestRead'],
        memory: const SpaceMemoryPolicy(
          scope: SpaceMemoryScope.space,
          longTerm: false,
          readGlobal: false,
        ),
        cloud: SpaceCloudPolicy.localOnly,
      );
      await realHive.saveSpace(edited);

      final loaded = realHive.getSpace('general')!;
      expect(loaded.id, 'general');
      expect(loaded.name, 'My General');
      expect(loaded.description, 'Edited description.');
      expect(loaded.systemCard, 'Edited rules.');
      expect(loaded.allowedTools, ['listTools', 'guestRead']);
      expect(loaded.memory.scope, SpaceMemoryScope.space);
      expect(loaded.memory.longTerm, isFalse);
      expect(loaded.memory.readGlobal, isFalse);
      expect(loaded.cloud, SpaceCloudPolicy.localOnly);
      expect(loaded.isBuiltIn, isTrue);
      expect(loaded.kind, SpaceKind.general);
    });

    test('a relaunch never overwrites a user edit', () async {
      await realHive.saveSpace(Space.general.copyWith(
        name: 'My General',
        allowedTools: ['listTools'],
      ));

      // A new HiveService on the same boxes re-runs the seeding pass.
      final relaunched = await HiveService().init();
      expect(relaunched.getSpace('general')!.name, 'My General');
      expect(relaunched.getSpace('general')!.allowedTools, ['listTools']);
      // Untouched built-ins are still the code defaults.
      expect(relaunched.getSpace('private')!.cloud,
          SpaceCloudPolicy.localOnly);
    });

    test('built-ins cannot be deleted; a custom space can', () async {
      expect(await realHive.deleteSpace('general'), isFalse);
      expect(realHive.getSpace('general'), isNotNull);

      const custom = Space(
        id: 'custom_notes',
        name: 'Notes',
        description: 'A user space.',
        kind: SpaceKind.general,
        systemCard: 'Be brief.',
        allowedTools: ['listTools'],
        isBuiltIn: false,
      );
      await realHive.saveSpace(custom);
      expect(realHive.getSpace('custom_notes'), isNotNull);

      expect(await realHive.deleteSpace('custom_notes'), isTrue);
      expect(realHive.getSpace('custom_notes'), isNull);
      expect(realHive.getSpaces().any((s) => s.id == 'custom_notes'), isFalse);
      // Unknown ids and empties are refused, not crashes.
      expect(await realHive.deleteSpace('gone'), isFalse);
      expect(await realHive.deleteSpace(''), isFalse);
    });
  });

  group('Spaces list', () {
    Future<void> pumpSpaces(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const GetMaterialApp(home: SpacesView()));
      await tester.pumpAndSettle();
    }

    testWidgets('lists every space and opens the editor', (tester) async {
      await pumpSpaces(tester);
      expect(tester.takeException(), isNull);
      for (final name in [
        'General',
        'Coding / Linux',
        'Phone Automation',
        'Writing / Research',
        'Private',
      ]) {
        expect(find.text(name), findsOneWidget, reason: name);
      }

      await _reveal(tester, find.text('Private'));
      await tester.tap(find.text('Private'));
      await tester.pumpAndSettle();
      expect(find.text('Edit Private'), findsOneWidget);
      expect(find.text('Local only'), findsOneWidget);
    });

    testWidgets('a built-in editor has no delete action', (tester) async {
      await pumpSpaces(tester);
      await _reveal(tester, find.text('General'));
      await tester.tap(find.text('General'));
      await tester.pumpAndSettle();

      await _reveal(tester, find.text('Save'));
      expect(find.text('Delete space'), findsNothing);
    });
  });

  group('Space editor', () {
    Future<void> pumpEditor(WidgetTester tester, Space space) async {
      tester.view.physicalSize = const Size(1440, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
          GetMaterialApp(home: SpaceEditView(space: space)));
      await tester.pumpAndSettle();
    }

    Future<void> tapSave(WidgetTester tester) async {
      await _reveal(tester, find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
    }

    // Get.snackbar keeps a 3 s timer alive; a test that ends with a
    // toast on screen fails the binding's pending-timer invariant and
    // leaks the snackbar into the next test. Let it dismiss first.
    Future<void> clearToast(WidgetTester tester) async {
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    }

    testWidgets('name, description and rules are saved through saveSpace',
        (tester) async {
      await pumpEditor(tester, Space.byId('coding'));

      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'Firmware');
      await tester.enterText(fields.at(1), 'Board bring-up work.');
      await tester.enterText(fields.at(2), 'Check the datasheet first.');
      await tapSave(tester);

      final saved = hive.lastSaved!;
      expect(saved.id, 'coding');
      expect(saved.name, 'Firmware');
      expect(saved.description, 'Board bring-up work.');
      expect(saved.systemCard, 'Check the datasheet first.');
      expect(saved.isBuiltIn, isTrue);
      expect(saved.kind, SpaceKind.coding);
      expect(find.text('Saved'), findsOneWidget);
      await clearToast(tester);
    });

    testWidgets('a tool can be removed but listTools is locked on',
        (tester) async {
      await pumpEditor(tester, Space.byId('coding'));
      expect(Space.byId('coding').allowsTool('guestShell'), isTrue);

      await _reveal(tester, find.text('guestShell'));
      await tester.tap(find.text('guestShell'));
      await tester.pump();

      // The listTools checkbox is disabled: it cannot be removed.
      final listRow = find.ancestor(
          of: find.text('listTools'), matching: find.byType(AppRow));
      final listCheckbox =
          tester.widget<Checkbox>(find.descendant(
              of: listRow, matching: find.byType(Checkbox)));
      expect(listCheckbox.onChanged, isNull);

      await tapSave(tester);
      final saved = hive.lastSaved!;
      expect(saved.allowedTools, isNot(contains('guestShell')));
      expect(saved.allowedTools.first, 'listTools');
      // Canonical registry order, not tap order.
      final expected = [
        for (final tool in ToolRegistry.all)
          if (saved.allowedTools.contains(tool.name)) tool.name
      ];
      expect(saved.allowedTools, expected);
      await clearToast(tester);
    });

    testWidgets('Private can allow the cloud, with an honest warning',
        (tester) async {
      await pumpEditor(tester, Space.byId('private'));

      await _reveal(tester, find.text('Local only'));
      final localOnlyRow = find.ancestor(
          of: find.text('Local only'), matching: find.byType(AppRow));
      await tester.tap(find.descendant(
          of: localOnlyRow, matching: find.byType(Switch)));
      await tester.pump();

      expect(
        find.textContaining('Private promises local-only'),
        findsOneWidget,
      );

      await tapSave(tester);
      expect(hive.lastSaved!.cloud, SpaceCloudPolicy.allowed);
      await clearToast(tester);
    });

    testWidgets('memory policies are saved (scope, long-term, read global)',
        (tester) async {
      await pumpEditor(tester, Space.byId('general'));

      // Scope: switch from Global to This space.
      await _reveal(tester, find.text('Global'));
      await tester.tap(find.text('Global'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('This space').last);
      await tester.pumpAndSettle();
      // Long-term off also turns readGlobal off.
      await _reveal(tester, find.text('Long-term memory'));
      final longTermRow = find.ancestor(
          of: find.text('Long-term memory'), matching: find.byType(AppRow));
      await tester.tap(find.descendant(
          of: longTermRow, matching: find.byType(Switch)));
      await tester.pump();

      await tapSave(tester);
      final saved = hive.lastSaved!;
      expect(saved.memory.scope, SpaceMemoryScope.space);
      expect(saved.memory.longTerm, isFalse);
      expect(saved.memory.readGlobal, isFalse);
      await clearToast(tester);
    });

    testWidgets('an empty name is refused and nothing is saved',
        (tester) async {
      await pumpEditor(tester, Space.byId('writing'));

      await tester.enterText(find.byType(TextField).first, '   ');
      await tapSave(tester);

      expect(hive.lastSaved, isNull);
      expect(find.text('Name required'), findsOneWidget);
      await clearToast(tester);
    });

    testWidgets('saving guarantees listTools even if it was missing',
        (tester) async {
      const space = Space(
        id: 'custom_x',
        name: 'Custom',
        description: '',
        kind: SpaceKind.general,
        systemCard: '',
        allowedTools: ['guestRead'],
        isBuiltIn: false,
      );
      await pumpEditor(tester, space);
      await tapSave(tester);

      expect(hive.lastSaved!.allowedTools.first, 'listTools');
      expect(hive.lastSaved!.allowedTools, contains('guestRead'));
      await clearToast(tester);
    });

    testWidgets('a custom space can be deleted from its editor',
        (tester) async {
      const space = Space(
        id: 'custom_x',
        name: 'Custom',
        description: '',
        kind: SpaceKind.general,
        systemCard: '',
        allowedTools: ['listTools'],
        isBuiltIn: false,
      );
      await pumpEditor(tester, space);

      await _reveal(tester, find.text('Delete space'));
      await tester.tap(find.text('Delete space'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(hive.deleteRequests, ['custom_x']);
      expect(find.text('Deleted'), findsOneWidget);
      await clearToast(tester);
    });
  });
}

/// A HiveService whose space writes are recorded in memory: Hive's real
/// disk writes can stall under testWidgets' fake async and keep the test
/// alive past its body. Reads still come from the real seeded boxes.
class _RecordingHive extends HiveService {
  Space? lastSaved;
  final deleteRequests = <String>[];

  @override
  Future<void> saveSpace(Space space) async {
    lastSaved = space;
  }

  @override
  Future<bool> deleteSpace(String id) async {
    deleteRequests.add(id);
    return !Space.builtIns.any((s) => s.id == id);
  }
}
