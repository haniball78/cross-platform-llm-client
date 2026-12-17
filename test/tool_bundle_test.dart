import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/models/tool_bundle.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/tool_registry.dart';

/// Tool bundles — slice 1 (foundation: model + catalog + store).
///
/// The catalog is grounded in the real registry: every catalog tool
/// exists, and together the five built-ins cover every registry tool
/// exactly once, except `listTools`, which belongs to no tool bundle.
/// The store tests run on the real Hive store, mirroring the
/// custom-bot tests.
void main() {
  group('catalog', () {
    test('every catalog tool exists in the registry', () {
      for (final toolBundle in ToolBundle.builtIns) {
        for (final tool in toolBundle.toolNames) {
          expect(ToolRegistry.byName(tool), isNotNull,
              reason: '${toolBundle.id} names $tool');
        }
      }
    });

    test('the catalog covers every registry tool exactly once',
        () {
      final covered = ToolBundle.builtIns.expand((s) => s.toolNames).toList();
      final expected = ToolRegistry.all
          .map((d) => d.name)
          .where((name) => name != 'listTools')
          .toList();

      // Exactly once: no tool in two tool bundles, none missing, none extra.
      expect(covered.toSet().length, covered.length,
          reason: 'a tool is listed in two tool bundles');
      expect(covered.toSet(), expected.toSet());
      expect(covered.length, 40);
    });

    test('listTools belongs to no tool bundle', () {
      for (final toolBundle in ToolBundle.builtIns) {
        expect(toolBundle.allowsTool('listTools'), isFalse);
      }
      expect(ToolBundle.toolsForToolBundleIds(ToolBundle.builtIns.map((s) => s.id)),
          isNot(contains('listTools')));
    });

    test('toolBundlesByCategory groups the five built-ins, one per category',
        () {
      final grouped = ToolBundle.toolBundlesByCategory;
      expect(grouped.keys, ToolCategory.values.toSet());
      for (final category in ToolCategory.values) {
        expect(grouped[category]!.length, 1);
        expect(grouped[category]!.first.category, category);
      }
    });

    test('category labels are English + Arabic', () {
      expect(ToolCategory.phone.label, 'phone');
      expect(ToolCategory.phone.labelAr, 'الهاتف');
      expect(ToolCategory.browser.labelAr, 'المتصفح');
      expect(ToolCategory.files.labelAr, 'الملفات');
      expect(ToolCategory.memory.labelAr, 'الذاكرة');
      expect(ToolCategory.cli.labelAr, 'أدوات سطر الأوامر');
      expect(ToolCategoryLabel.fromName('nope'), ToolCategory.phone);
    });

    test('toolsForToolBundleIds unions in catalog order, ignores unknown ids',
        () {
      expect(
        ToolBundle.toolsForToolBundleIds(
            [ToolBundle.memoryToolBundleId, ToolBundle.phoneToolBundleId]),
        [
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
          'remember',
        ],
      );
      expect(ToolBundle.toolsForToolBundleIds(['gone']), isEmpty);
      expect(ToolBundle.toolsForToolBundleIds([]), isEmpty);
      expect(
        ToolBundle.toolsForToolBundleIds(
            ToolBundle.builtIns.map((s) => s.id)).length,
        40,
      );
    });

    test('allowsTool and toolPolicyLine', () {
      final phone = ToolBundle.byId(ToolBundle.phoneToolBundleId)!;
      expect(phone.allowsTool('tap'), isTrue);
      expect(phone.allowsTool('remember'), isFalse);
      expect(phone.allowsTool('listTools'), isFalse);
      expect(phone.toolPolicyLine, contains('tap'));
      expect(phone.promptCard, contains('Phone Control'));
    });
  });

  group('model', () {
    test('toMap/fromMap round-trips every field', () {
      const original = ToolBundle(
        id: 'skill_custom_abcdef01',
        name: 'My Tool Bundle',
        description: 'First line.',
        category: ToolCategory.files,
        systemCard: 'Do file things.',
        toolNames: ['guestRead', 'guestWrite'],
        isBuiltIn: false,
        enabled: false,
      );

      final restored = ToolBundle.fromMap(original.toMap());

      expect(restored.id, original.id);
      expect(restored.name, original.name);
      expect(restored.description, original.description);
      expect(restored.category, original.category);
      expect(restored.systemCard, original.systemCard);
      expect(restored.toolNames, original.toolNames);
      expect(restored.isBuiltIn, isFalse);
      expect(restored.enabled, isFalse);
    });

    test('fromMap defaults: enabled true, empty tools, phone category',
        () {
      final restored = ToolBundle.fromMap({
        'id': 'skill_phone',
        'name': 'Phone Control',
        'description': 'x',
        'category': 'nope',
        'systemCard': 'y',
      });

      expect(restored.enabled, isTrue);
      expect(restored.toolNames, isEmpty);
      expect(restored.category, ToolCategory.phone);
      expect(restored.isBuiltIn, isTrue);
    });

    test('byId returns the built-in or null — never a fallback', () {
      expect(ToolBundle.byId(ToolBundle.cliToolBundleId)?.name, 'CLI Coders');
      expect(ToolBundle.byId('gone'), isNull);
      expect(ToolBundle.byId(null), isNull);
    });
  });

  group('stored-data compatibility (rename)', () {
    test('a stored Bot map with the old skillIds key round-trips', () {
      // Stored-data compatibility: stored Bot rows keep the 'skillIds'
      // map key and the 'skill_*' ids — the rename must not change them.
      final bot = Bot.fromMap({
        'id': 'bot_phone',
        'name': 'Phone Bot',
        'description': 'x',
        'kind': 'phone',
        'icon': 'phone',
        'systemCard': 'y',
        'allowedTools': ['tap'],
        'skillIds': ['skill_phone'],
      });
      expect(bot.toolBundleIds, ['skill_phone']);
      expect(bot.toMap()['skillIds'], ['skill_phone']);
      expect(bot.toMap().containsKey('toolBundleIds'), isFalse);
    });

    test('a stored ToolBundle map with a skill_* id round-trips', () {
      final bundle = ToolBundle.fromMap({
        'id': 'skill_phone',
        'name': 'Phone Control',
        'description': 'x',
        'category': 'phone',
        'systemCard': 'y',
        'toolNames': ['tap'],
      });
      expect(bundle.id, 'skill_phone');
      expect(bundle.id, ToolBundle.phoneToolBundleId);
      expect(ToolBundle.byId('skill_phone'), isNotNull);
    });
  });

  group('store', () {
    late Directory dir;
    late HiveService hive;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      dir = await Directory.systemTemp.createTemp('tool_bundle_test');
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
      hive = await HiveService().init();
    });

    tearDown(() async {
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'), null);
    });

    test('seeding stores the five built-ins', () {
      final toolBundles = hive.getToolBundles();
      expect(toolBundles.length, 5);
      expect(
        toolBundles.map((s) => s.id),
        [
          ToolBundle.phoneToolBundleId,
          ToolBundle.browserToolBundleId,
          ToolBundle.filesToolBundleId,
          ToolBundle.memoryToolBundleId,
          ToolBundle.cliToolBundleId,
        ],
      );
      expect(toolBundles.every((s) => s.isBuiltIn), isTrue);
      expect(toolBundles.every((s) => s.enabled), isTrue);
    });

    test('createToolBundle stores a custom tool bundle with a stable custom id',
        () async {
      final toolBundle = await hive.createToolBundle(
        name: 'My Search',
        category: ToolCategory.files,
        instructions: 'Search files fast.\nSecond line stays out.',
        toolNames: ['guestSearch', 'guestRead', 'nope', 'guestSearch'],
      );

      expect(toolBundle.id, startsWith('skill_custom_'));
      expect(toolBundle.id.length, 'skill_custom_'.length + 8);
      expect(toolBundle.isBuiltIn, isFalse);
      expect(toolBundle.enabled, isTrue);
      expect(toolBundle.category, ToolCategory.files);
      expect(toolBundle.name, 'My Search');
      expect(toolBundle.description, 'Search files fast.');
      expect(toolBundle.systemCard, 'Search files fast.\nSecond line stays out.');
      // Unknown tools are dropped, duplicates collapse, order kept.
      expect(toolBundle.toolNames, ['guestSearch', 'guestRead']);

      final stored = hive.getToolBundle(toolBundle.id);
      expect(stored, isNotNull);
      expect(stored!.name, 'My Search');
      expect(stored.toolNames, toolBundle.toolNames);
      final all = hive.getToolBundles();
      expect(all.length, 6);
      expect(
        all.sublist(0, 5).map((s) => s.id),
        [
          ToolBundle.phoneToolBundleId,
          ToolBundle.browserToolBundleId,
          ToolBundle.filesToolBundleId,
          ToolBundle.memoryToolBundleId,
          ToolBundle.cliToolBundleId,
        ],
      );
      expect(all.last.id, toolBundle.id);
    });

    test('custom tool bundles sort by name after the built-ins', () async {
      await hive.createToolBundle(name: 'Zebra', category: ToolCategory.cli);
      await hive.createToolBundle(name: 'Alpha', category: ToolCategory.cli);
      await hive.createToolBundle(name: 'Middle', category: ToolCategory.cli);

      final names = hive.getToolBundles().map((s) => s.name).toList();
      expect(names.sublist(5), ['Alpha', 'Middle', 'Zebra']);
    });

    test('every creation gets a unique id; duplicate names are allowed',
        () async {
      final a = await hive.createToolBundle(
          name: 'Same Name', category: ToolCategory.memory);
      final b = await hive.createToolBundle(
          name: 'Same Name', category: ToolCategory.memory);

      expect(a.id, isNot(b.id));
      expect(
          hive.getToolBundles().where((s) => s.name == 'Same Name').length, 2);
    });

    test('a created tool bundle survives a relaunch', () async {
      final created = await hive.createToolBundle(
        name: 'Keeper',
        category: ToolCategory.browser,
        instructions: 'Keep me.',
        toolNames: ['guestBrowserDump'],
      );

      final relaunched = await HiveService().init();
      final again = relaunched.getToolBundle(created.id);
      expect(again, isNotNull);
      expect(again!.name, 'Keeper');
      expect(again.systemCard, 'Keep me.');
      expect(again.toolNames, ['guestBrowserDump']);
      expect(again.id, created.id);
      expect(relaunched.getToolBundles().any((s) => s.id == created.id), isTrue);
    });

    test('deleteToolBundle removes a custom tool bundle and refuses built-ins',
        () async {
      final custom = await hive.createToolBundle(
          name: 'Temp', category: ToolCategory.phone);

      expect(await hive.deleteToolBundle(custom.id), isTrue);
      expect(hive.getToolBundle(custom.id), isNull);
      expect(hive.getToolBundles().any((s) => s.id == custom.id), isFalse);

      for (final builtIn in ToolBundle.builtIns) {
        expect(await hive.deleteToolBundle(builtIn.id), isFalse);
      }
      expect(hive.getToolBundles().length, 5);
      expect(await hive.deleteToolBundle('gone'), isFalse);
      expect(await hive.deleteToolBundle(''), isFalse);
    });

    test('a deleted tool bundle id is never reused', () async {
      final first = await hive.createToolBundle(
          name: 'Gone', category: ToolCategory.files);
      await hive.deleteToolBundle(first.id);

      final second = await hive.createToolBundle(
          name: 'Gone Again', category: ToolCategory.files);
      expect(second.id, isNot(first.id));
      expect(hive.getToolBundle(first.id), isNull);
    });

    test('empty instructions get the default card and Custom description',
        () async {
      final toolBundle = await hive.createToolBundle(
          name: 'Plain', category: ToolCategory.memory);
      expect(toolBundle.description, 'Custom tool bundle');
      expect(toolBundle.systemCard, contains('tools'));
      expect(toolBundle.toolNames, isEmpty);
    });

    test('toolBundlesVersion bumps on save and delete', () async {
      final before = hive.toolBundlesVersion.value;
      final toolBundle = await hive.createToolBundle(
          name: 'Watched', category: ToolCategory.cli);
      expect(hive.toolBundlesVersion.value, greaterThan(before));
      final afterCreate = hive.toolBundlesVersion.value;
      await hive.deleteToolBundle(toolBundle.id);
      expect(hive.toolBundlesVersion.value, greaterThan(afterCreate));
    });
  });
}
