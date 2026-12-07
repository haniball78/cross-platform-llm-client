import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/controllers/settings_controller.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/cloud_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/widgets/home_empty_state.dart';

void main() {
  group('AgentService.resolveChatModelPick — the switching rule', () {
    test('cloud pick always makes the brain Cloud', () {
      for (final current in ['both', 'local', 'cloud']) {
        expect(
          AgentService.resolveChatModelPick(
              cloud: true, currentBrainMode: current),
          (inferenceMode: 'cloud', brainMode: 'cloud'),
        );
      }
    });

    test('local pick from both leaves the brain on both', () {
      expect(
        AgentService.resolveChatModelPick(
            cloud: false, currentBrainMode: 'both'),
        (inferenceMode: 'local', brainMode: null),
      );
    });

    test('local pick from local leaves the brain on local', () {
      expect(
        AgentService.resolveChatModelPick(
            cloud: false, currentBrainMode: 'local'),
        (inferenceMode: 'local', brainMode: null),
      );
    });

    test('local pick from cloud moves the brain to local', () {
      expect(
        AgentService.resolveChatModelPick(
            cloud: false, currentBrainMode: 'cloud'),
        (inferenceMode: 'local', brainMode: 'local'),
      );
    });

    test('the picker offers Groq, Cerebras and Mistral, in order', () {
      expect(
        AgentService.cloudPickerProviders,
        ['groq', 'cerebras', 'mistral'],
      );
    });
  });

  group('CloudService.agentCloudProvider — picked provider first', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('pick_provider_test');
      Hive.init(dir.path);
      final hive = await HiveService().init();
      Get.put<HiveService>(hive);
    });

    tearDown(() async {
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
    });

    Future<void> saveKey(String key, String value) async {
      await Get.find<HiveService>().setSetting(key, value);
    }

    test('no keys and no pick -> null', () {
      expect(CloudService().agentCloudProvider, isNull);
    });

    test('groq key and no pick -> groq (the old rule)', () async {
      await saveKey(AppConstants.keyGroqKey, 'gsk-test');
      expect(CloudService().agentCloudProvider, 'groq');
    });

    test('picked cerebras wins over a saved groq key', () async {
      await saveKey(AppConstants.keyGroqKey, 'gsk-test');
      await saveKey(AppConstants.keyCerebrasKey, 'csk-test');
      final cloud = CloudService();
      await cloud.setAgentProvider('cerebras');
      expect(cloud.agentCloudProvider, 'cerebras');
      expect(cloud.agentPickedProvider, 'cerebras');
    });

    test('picked provider without a key falls back to groq', () async {
      await saveKey(AppConstants.keyGroqKey, 'gsk-test');
      final cloud = CloudService();
      await cloud.setAgentProvider('mistral');
      expect(cloud.agentCloudProvider, 'groq');
    });

    test('picked provider with no keys at all -> null', () async {
      final cloud = CloudService();
      await cloud.setAgentProvider('mistral');
      expect(cloud.agentCloudProvider, isNull);
    });
  });

  group('providerLabel names the agent cloud providers', () {
    late Directory dir;

    setUp(() async {
      // SettingsController's constructor Get.finds HiveService.
      dir = await Directory.systemTemp.createTemp('pick_label_test');
      Hive.init(dir.path);
      final hive = await HiveService().init();
      Get.put<HiveService>(hive);
    });

    tearDown(() async {
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
    });

    test('groq, cerebras and mistral are named, not "the cloud"', () {
      final s = SettingsController();
      s.cloudProvider.value = 'groq';
      expect(providerLabel(s), 'Groq');
      s.cloudProvider.value = 'cerebras';
      expect(providerLabel(s), 'Cerebras');
      s.cloudProvider.value = 'mistral';
      expect(providerLabel(s), 'Mistral');
      s.cloudProvider.value = 'openrouter';
      expect(providerLabel(s), 'OpenRouter');
    });
  });

  group('AgentService.applyLocalModelLoaded — brain follows a real load', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');
    late Directory dir;
    late HiveService hive;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('apply_local_loaded_test');
      Hive.init(dir.path);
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
      hive = await HiveService().init();
      Get.put<HiveService>(hive);
      // AgentService.onInit reads Hive and pings the (mocked) agent
      // channel; registering it is what sets brainMode from Hive.
      Get.put<SettingsController>(SettingsController());
      Get.put<AgentService>(AgentService());
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, null);
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
    });

    test('brain left on cloud moves to local and is saved', () async {
      final agent = Get.find<AgentService>();
      await agent.setBrainMode('cloud');
      expect(agent.brainMode.value, 'cloud');

      await agent.applyLocalModelLoaded();

      expect(agent.brainMode.value, 'local');
      expect(
        hive.getSetting<String>(AppConstants.keyAgentBrainMode),
        'local',
      );
    });

    test('brain on both stays both', () async {
      final agent = Get.find<AgentService>();
      await agent.setBrainMode('both');

      await agent.applyLocalModelLoaded();

      expect(agent.brainMode.value, 'both');
      expect(
        hive.getSetting<String>(AppConstants.keyAgentBrainMode),
        'both',
      );
    });

    test('brain on local stays local', () async {
      final agent = Get.find<AgentService>();
      await agent.setBrainMode('local');

      await agent.applyLocalModelLoaded();

      expect(agent.brainMode.value, 'local');
      expect(
        hive.getSetting<String>(AppConstants.keyAgentBrainMode),
        'local',
      );
    });
  });
}
