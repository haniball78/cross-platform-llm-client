import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/core/ui.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/cli_tools.dart';
import 'package:privatelm/services/device_info_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/views/cli_tools_view.dart';
import 'package:privatelm/views/settings_view.dart';

/// The CLI tools page, now reached from Models → CLI tools: opening
/// it renders the four key fields and the opencode installer, and
/// the installer drives a mocked guest shell from "not installed"
/// to a probed install.
///
/// The page reads no observables outside the install card (its
/// fields use plain TextEditingControllers), so the card manages its
/// own Obx — the GetX "improper use" rule from the old Settings
/// page still applies to the rest of the page.
void main() {
  late Directory dir;
  var installerRan = false;
  var installerRanClaude = false;
  var installerRanAgy = false;

  setUp(() async {
    installerRan = false;
    installerRanClaude = false;
    installerRanAgy = false;
    dir = await Directory.systemTemp.createTemp('cli_tools_view_test');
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
    // google_fonts fetches Inter at runtime and rethrows a failed
    // fetch as an uncaught async error. Pre-seed its on-disk cache
    // with a bundled font's bytes, so no fetch is attempted (same
    // approach as model_picker_test).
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
      // NB: the hash copied into model_picker_test for '700' is
      // corrupt (76 chars — the w500 tail pasted onto it); the true
      // w700 hash below comes from the google_fonts descriptor.
      '700':
          'b7e339223d56e8c4210c86f1ba87b3d43d6c47e03956ea56f0a7a938ae61b2a3',
    };
    for (final entry in fontHashes.entries) {
      await File('${dir.path}/Inter_${entry.key}_${entry.value}.ttf')
          .writeAsBytes(iconBytes);
    }
    // The key fields render in the mono style (FiraCode regular),
    // so pre-seed that weight too (hash from the google_fonts
    // descriptor for FiraCode w400 normal).
    await File('${dir.path}/FiraCode_regular_'
            '4540c487fc61613210e8c63f1d1bea87c5ee4faa34f41e67d174b9eb40af64f4.ttf')
        .writeAsBytes(iconBytes);

    // The agent channel: the guest shell is mocked. The probe
    // reports "not installed" until the installer launch runs,
    // then the done marker and the probe report success.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.orailnoor.privatelm/agent'),
      (MethodCall call) async {
        if (call.method == 'agentGuestShell') {
          final command =
              (call.arguments as Map?)?['command'] as String? ?? '';
          if (command.contains('command -v opencode')) {
            return installerRan ? 'exit=0\nopencode 1.19.6' : 'exit=1\n';
          }
          if (command.contains('command -v claude')) {
            return installerRanClaude
                ? 'exit=0\nclaude 2.1.337'
                : 'exit=1\n';
          }
          if (command.contains('command -v agy')) {
            return installerRanAgy ? 'exit=0\nagy 1.5.25' : 'exit=1\n';
          }
          if (command.contains('nohup bash')) {
            if (command.contains('claude-install.sh')) {
              installerRanClaude = true;
            } else if (command.contains('agy-install.sh')) {
              installerRanAgy = true;
            } else {
              installerRan = true;
            }
            return 'exit=0\nstarted';
          }
          if (command.contains('cat ${CliTools.installDonePath}')) {
            return installerRan ? 'exit=0\n0' : 'exit=1\n';
          }
          if (command.contains('cat ${CliTools.claudeInstallDonePath}')) {
            return installerRanClaude ? 'exit=0\n0' : 'exit=1\n';
          }
          if (command.contains('cat ${CliTools.agyInstallDonePath}')) {
            return installerRanAgy ? 'exit=0\n0' : 'exit=1\n';
          }
          return 'exit=0\n';
        }
        return null;
      },
    );

    final hive = await HiveService().init();
    Get.put<HiveService>(hive);
    Get.put<SettingsController>(SettingsController());
    Get.put<DeviceInfoService>(DeviceInfoService());
    final agent = AgentService();
    Get.put<AgentService>(agent);
    agent.guestSetupState.value = 'ready';
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('com.orailnoor.privatelm/agent'), null);
    Get.reset();
    // Same per-box timed delete as model_picker_test: a plain
    // Hive.deleteFromDisk() can hang behind fake-async IO.
    for (final name in [
      AppConstants.settingsBox,
      AppConstants.chatSessionsBox,
      AppConstants.chatMessagesBox,
      AppConstants.tasksBox,
    ]) {
      try {
        await Hive.box(name)
            .deleteFromDisk()
            .timeout(const Duration(seconds: 5));
      } catch (_) {
        // Expected for a box that was never opened; the temp dir
        // below removes its files regardless.
      }
    }
    await dir.delete(recursive: true);
  });

  Future<void> pumpCliTools(WidgetTester tester) async {
    // Tall enough for the whole page to build: a ListView only
    // builds children within the viewport plus its cache extent,
    // so a short surface silently drops the lowest rows (the agy
    // backup section and install card fell off when the opencode
    // key field joined the page, t28g).
    tester.view.physicalSize = const Size(1440, 7200);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const GetMaterialApp(home: CliToolsPage()));
    await tester.pumpAndSettle();
  }

  Future<void> pumpSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 4800);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const GetMaterialApp(home: SettingsView()));
    await tester.pumpAndSettle();
  }

  testWidgets('CLI tools page renders the four key fields and the '
      'install button', (tester) async {
    await pumpCliTools(tester);
    expect(tester.takeException(), isNull);

    expect(find.text('opencode — opencode API key (الأصلي)'),
        findsOneWidget);
    expect(find.text('opencode — Groq API key (optional)'),
        findsOneWidget);
    expect(find.text('Claude Code — Anthropic API key'), findsOneWidget);
    expect(find.text('agy — Gemini API key'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(4));
    expect(find.text('opencode not installed'), findsOneWidget);
    expect(find.text('Install opencode'), findsOneWidget);
    // The backup keys are collapsed by default: one row per
    // tool, no field open until tapped. The backup keys belong to
    // the same connection — the "other providers" list below is
    // opencode-only.
    expect(find.text('Backup keys'), findsNWidgets(3));
    expect(find.text('No backup keys'), findsNWidgets(3));
    expect(find.text('Add backup key'), findsNothing);
  });

  testWidgets('backup keys open on tap, save and identify '
      'each key', (tester) async {
    await pumpCliTools(tester);
    expect(tester.takeException(), isNull);

    // The first row is opencode's: tap to open its list.
    await tester.tap(find.text('Backup keys').first);
    await tester.pumpAndSettle();
    expect(find.text('Add backup key'), findsOneWidget);

    await tester.tap(find.text('Add backup key'));
    await tester.pumpAndSettle();
    expect(find.text('opencode — backup key 1'), findsOneWidget);

    // The new field is the third TextField on the page (after the
    // opencode key and the Groq key), and its Save is the third
    // Save button.
    await tester.enterText(
        find.byType(TextField).at(2), 'gsk-test-backup-1');
    await tester.tap(find.widgetWithText(PillButton, 'Save').at(2));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(Get.find<SettingsController>().backupKeysFor('groq'),
        ['gsk-test-backup-1']);

    // Collapse again: the row identifies the saved key by
    // its last 4 characters.
    await tester.tap(find.text('Backup keys').first);
    await tester.pumpAndSettle();
    expect(find.text('1 key · …up-1'), findsOneWidget);
    expect(find.text('Add backup key'), findsNothing);
  });

  testWidgets('other providers section is opencode-only and prefills '
      'from saved keys', (tester) async {
    final settings = Get.find<SettingsController>();
    // Set the Google key on the Rx directly, not via setApiKey: a
    // real Hive write before the first pump hangs behind fake-async
    // IO (same hazard the tearDown comment notes for
    // deleteFromDisk). The prefill reads googleKey.value, so this
    // is all it needs; the Hive round-trip is covered by the
    // rotation test in a plain test().
    settings.googleKey.value = 'AIza-test-google-1';
    await pumpCliTools(tester);
    expect(tester.takeException(), isNull);

    // Only opencode has the section.
    expect(find.text('Other providers'), findsOneWidget);
    expect(find.text('No other providers'), findsOneWidget);

    await tester.tap(find.text('Other providers'));
    await tester.pumpAndSettle();
    // The add buttons offer the providers not yet added.
    expect(find.text('Add Google'), findsOneWidget);
    expect(find.text('Add Mistral'), findsOneWidget);

    await tester.tap(find.text('Add Google'));
    await tester.pumpAndSettle();
    expect(find.text('opencode — Google key'), findsOneWidget);
    // Prefilled from the Google key already saved (for agy). The
    // field is the third TextField (after the opencode and Groq
    // key fields).
    final field = tester.widget<TextField>(find.byType(TextField).at(2));
    expect(field.controller?.text, 'AIza-test-google-1');

    // Collapse again: the row names the provider. The save path
    // itself is not tapped here: a real Hive write hangs inside
    // testWidgets fake async (same lesson as slice 6), and it is
    // covered by the rotation test in a plain test() instead.
    await tester.tap(find.text('Other providers'));
    await tester.pumpAndSettle();
    expect(find.text('1 provider · Google'), findsOneWidget);
  });

  testWidgets('install button installs opencode and reports the '
      'version', (tester) async {
    await pumpCliTools(tester);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Install opencode'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
        find.text('opencode ${CliTools.opencodeVersion} installed'),
        findsOneWidget);
    expect(find.text('Reinstall opencode'), findsOneWidget);
    expect(Get.find<AgentService>().opencodeInstalled.value, isTrue);
  });

  testWidgets('Claude Code and agy install cards render', (tester) async {
    await pumpCliTools(tester);
    expect(tester.takeException(), isNull);

    expect(find.text('Claude Code not installed'), findsOneWidget);
    expect(find.text('Install Claude Code'), findsOneWidget);
    expect(find.text('agy not installed'), findsOneWidget);
    expect(find.text('Install agy'), findsOneWidget);
  });

  testWidgets('install buttons install Claude Code and agy and report '
      'them installed', (tester) async {
    await pumpCliTools(tester);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Install Claude Code'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Claude Code installed'), findsOneWidget);
    expect(find.text('Reinstall Claude Code'), findsOneWidget);
    expect(Get.find<AgentService>().claudeInstalled.value, isTrue);

    await tester.tap(find.text('Install agy'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('agy installed'), findsOneWidget);
    expect(find.text('Reinstall agy'), findsOneWidget);
    expect(Get.find<AgentService>().agyInstalled.value, isTrue);
  });

  testWidgets('Settings no longer lists CLI tools', (tester) async {
    await pumpSettings(tester);
    expect(tester.takeException(), isNull);

    expect(find.text('CLI tools'), findsNothing);
  });
}
