import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';

/// Key rotation for the CLI tools: when a key's usage is exhausted
/// (rate limit / quota), the same task retries with the next saved
/// key — the primary first, then the backup connections in order.
/// Any other failure stops at once and never burns a backup.
///
/// The guest shell is scripted per call: each test queues the
/// outputs its calls should return, in order. The keys are fake
/// test values (gsk-test-… / sk-ant-test-…), never real secrets.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late SettingsController settings;
  late AgentService service;
  final guestCommands = <String>[];
  final scriptedOutputs = <String>[];

  setUp(() async {
    Get.reset();
    guestCommands.clear();
    scriptedOutputs.clear();
    dir = await Directory.systemTemp.createTemp('cli_key_rotation_test');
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('com.orailnoor.privatelm/agent'),
      (MethodCall call) async {
        if (call.method == 'agentGuestShell') {
          final command =
              (call.arguments as Map?)?['command'] as String? ?? '';
          guestCommands.add(command);
          if (scriptedOutputs.isNotEmpty) {
            return scriptedOutputs.removeAt(0);
          }
          return 'exit=0\n';
        }
        return null;
      },
    );
    final hive = await HiveService().init();
    Get.put<HiveService>(hive);
    settings = SettingsController();
    Get.put<SettingsController>(settings);
    service = AgentService();
    Get.put<AgentService>(service);
    service.guestSetupState.value = 'ready';
    // t28g: opencodeRun takes the Groq branch only when a Groq
    // model is explicitly configured AND a Groq key is saved — the
    // rotation tests exercise that branch, so configure the model
    // here (the opencode branch has no backups to rotate).
    await settings.setCloudModel('groq', 'openai/gpt-oss-120b');
    // Let onInit's unawaited guest refresh settle before scripting
    // outputs, so it cannot consume a queued response.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    guestCommands.clear();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('com.orailnoor.privatelm/agent'), null);
    Get.reset();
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

  test('opencodeRun retries with the backup key after a 429', () async {
    await settings.setApiKey('groq', 'gsk-test-primary-1111');
    await settings.setBackupKeysFor('groq', ['gsk-test-backup-2222']);
    scriptedOutputs.addAll([
      'exit=1\nError: Rate limit reached for model llama-3.3-70b',
      'exit=0\nTask done.',
    ]);
    final result = await service.executeTool(
        {'tool': 'opencodeRun', 'task': 'say hi'});
    expect(result, contains('Task done.'));
    expect(result, contains('backup key 2 of 2'));
    expect(guestCommands, hasLength(2));
    expect(guestCommands[0], contains('gsk-test-primary-1111'));
    expect(guestCommands[1], contains('gsk-test-backup-2222'));
  });

  test('a 429 with no backup fails honestly after one call', () async {
    await settings.setApiKey('groq', 'gsk-test-primary-1111');
    await settings.setBackupKeysFor('groq', []);
    scriptedOutputs.add('exit=1\nError: Rate limit reached');
    final result = await service.executeTool(
        {'tool': 'opencodeRun', 'task': 'say hi'});
    expect(result, contains('Rate limit'));
    expect(guestCommands, hasLength(1));
  });

  test('a non-exhaustion failure never touches the backup', () async {
    await settings.setApiKey('groq', 'gsk-test-primary-1111');
    await settings.setBackupKeysFor('groq', ['gsk-test-backup-2222']);
    scriptedOutputs.add('exit=1\nbash: opencode: command not found');
    final result = await service.executeTool(
        {'tool': 'opencodeRun', 'task': 'say hi'});
    expect(result, contains('command not found'));
    expect(result, isNot(contains('backup key')));
    expect(guestCommands, hasLength(1));
    expect(guestCommands[0], contains('gsk-test-primary-1111'));
  });

  test('claudeRun rotates the same way', () async {
    await settings.setApiKey('anthropic', 'sk-ant-test-primary-1111');
    await settings.setBackupKeysFor(
        'anthropic', ['sk-ant-test-backup-2222']);
    scriptedOutputs.addAll([
      'exit=1\nYou have exceeded your quota for this month',
      'exit=0\nDone.',
    ]);
    final result = await service.executeTool(
        {'tool': 'claudeRun', 'task': 'say hi'});
    expect(result, contains('Done.'));
    expect(result, contains('backup key 2 of 2'));
    expect(guestCommands, hasLength(2));
    expect(guestCommands[0], contains('sk-ant-test-primary-1111'));
    expect(guestCommands[1], contains('sk-ant-test-backup-2222'));
  });

  test('opencodeRun passes extra provider keys on every attempt', () async {
    await settings.setApiKey('groq', 'gsk-test-primary-1111');
    await settings.setBackupKeysFor('groq', ['gsk-test-backup-2222']);
    await settings.setOpencodeExtraProviders([
      (provider: 'google', key: 'AIza-test-extra-1'),
      (provider: 'mistral', key: 'mistral-test-extra-1'),
    ]);
    scriptedOutputs.addAll([
      'exit=1\nError: Rate limit reached',
      'exit=0\nTask done.',
    ]);
    final result = await service.executeTool(
        {'tool': 'opencodeRun', 'task': 'say hi'});
    expect(result, contains('Task done.'));
    expect(guestCommands, hasLength(2));
    for (final command in guestCommands) {
      expect(command,
          contains("GOOGLE_GENERATIVE_AI_API_KEY='AIza-test-extra-1'"));
      expect(
          command, contains("MISTRAL_API_KEY='mistral-test-extra-1'"));
    }
    expect(guestCommands[0], contains('gsk-test-primary-1111'));
    expect(guestCommands[1], contains('gsk-test-backup-2222'));
  });

  test('all keys exhausted says so honestly', () async {
    await settings.setApiKey('groq', 'gsk-test-primary-1111');
    await settings.setBackupKeysFor(
        'groq', ['gsk-test-backup-2222', 'gsk-test-backup-3333']);
    scriptedOutputs.addAll([
      'exit=1\nError: Rate limit reached',
      'exit=1\nError: Rate limit reached',
      'exit=1\nError: Rate limit reached',
    ]);
    final result = await service.executeTool(
        {'tool': 'opencodeRun', 'task': 'say hi'});
    expect(result, contains('All 3 saved keys ran out of usage'));
    expect(guestCommands, hasLength(3));
    expect(guestCommands[2], contains('gsk-test-backup-3333'));
  });
}
