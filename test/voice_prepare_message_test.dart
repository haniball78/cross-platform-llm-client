import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/models/tool_bundle.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/phone_bot_safety.dart';
import 'package:privatelm/services/tool_availability.dart';
import 'package:privatelm/services/tool_registry.dart';
import 'package:privatelm/services/voice_service.dart';
import 'package:privatelm/widgets/approval_card.dart';

/// Phone agent phases 2+3: Arabic voice helpers, prepareMessage
/// compound approval (never sends without approval), the raw-tap
/// dangerous-bounds gate, and the approval card state.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VoiceHelpers — locale pick', () {
    test('Arabic first, regional variant preferred', () {
      expect(VoiceHelpers.pickSttLocale(['en_US', 'ar_SA', 'tr_TR']), 'ar_SA');
      expect(VoiceHelpers.pickSttLocale(['ar', 'ar-EG']), 'ar-EG');
      expect(VoiceHelpers.pickSttLocale(['en_GB', 'ar']), 'ar');
    });

    test('falls back to en_US, then first, then en_US', () {
      expect(VoiceHelpers.pickSttLocale(['tr_TR', 'en_US']), 'en_US');
      expect(VoiceHelpers.pickSttLocale(['tr_TR']), 'tr_TR');
      expect(VoiceHelpers.pickSttLocale([]), 'en_US');
    });
  });

  group('VoiceHelpers — spoken summary', () {
    test('strips markdown and collapses whitespace', () {
      expect(
          VoiceHelpers.spokenSummary('**تم**  فتح\nالساعة'), 'تم فتح الساعة');
      expect(VoiceHelpers.spokenSummary(''), '');
    });

    test('truncates long replies on a word boundary', () {
      final long = List.filled(80, 'كلمة').join(' ');
      final spoken = VoiceHelpers.spokenSummary(long, maxChars: 50);
      expect(spoken.length, lessThanOrEqualTo(51));
      expect(spoken, endsWith('…'));
      expect(spoken, isNot(endsWith(' ك…')));
    });
  });

  group('VoiceHelpers — approval question', () {
    test('names exact app, recipient and text, untruncated', () {
      const text = 'اجتماعنا بكرة الساعة تسعة، لا تنسى الملفات كلها';
      final q = VoiceHelpers.approvalQuestion(
          app: 'whatsapp', recipient: 'ماما', text: text);
      expect(q, contains('واتساب'));
      expect(q, contains('ماما'));
      expect(q, contains(text));
      expect(q, contains('نعم'));
      expect(q, contains('موافق'));
      expect(
          VoiceHelpers.approvalQuestion(
              app: 'sms', recipient: '+905551112233', text: 'hi'),
          contains('رسالة نصية'));
    });

    test('pending variants carry their context', () {
      final prepared = PhoneBotSafety.preparedMessagePending(
        app: 'whatsapp',
        recipient: 'أحمد',
        text: 'وصلت؟',
        sendLabel: 'إرسال',
        foregroundPackage: 'com.whatsapp',
      );
      final q = VoiceHelpers.approvalQuestionForPending(prepared);
      expect(q, contains('أحمد'));
      expect(q, contains('وصلت؟'));

      final pay = VoiceHelpers.approvalQuestionForPending({
        'tool': 'clickText',
        'text': 'Confirm order',
        '_foregroundPackage': 'com.shop',
      });
      expect(pay, contains('Confirm order'));
      expect(pay, contains('com.shop'));

      final tap = VoiceHelpers.approvalQuestionForPending({
        'tool': 'tap',
        'x': 330,
        'y': 725,
        '_dangerousLabel': 'Send',
        '_foregroundPackage': 'com.whatsapp',
      });
      expect(tap, contains('Send'));
    });

    test('voice approval is the exact-word gate', () {
      expect(VoiceHelpers.isVoiceApproval('نعم'), isTrue);
      expect(VoiceHelpers.isVoiceApproval(' موافق '), isTrue);
      expect(VoiceHelpers.isVoiceApproval('نعم أرسلها'), isFalse);
      expect(VoiceHelpers.isVoiceApproval('لا'), isFalse);
    });
  });

  group('PhoneBotSafety — raw tap dangerous bounds', () {
    const dump = 'WhatsApp [0,0,400,80] TextView\n'
        'Send [300,700,360,750]* Button\n'
        'إرسال [10,700,70,750]* Button\n'
        'Settings [10,100,110,150]* Button\n';

    test('tap inside a dangerous label is named', () {
      expect(PhoneBotSafety.dangerousLabelAt(dump, 330, 725), 'Send');
      expect(PhoneBotSafety.dangerousLabelAt(dump, 40, 725), 'إرسال');
      // Inclusive bounds.
      expect(PhoneBotSafety.dangerousLabelAt(dump, 300, 700), 'Send');
    });

    test('tap elsewhere is free', () {
      expect(PhoneBotSafety.dangerousLabelAt(dump, 60, 125), isNull);
      expect(PhoneBotSafety.dangerousLabelAt(dump, 200, 400), isNull);
      expect(PhoneBotSafety.dangerousLabelAt('', 330, 725), isNull);
    });

    test('prepareMessage is tap-class (idle gate)', () {
      expect(PhoneBotSafety.tapTools, contains('prepareMessage'));
    });
  });

  group('prepareMessage helpers', () {
    test('app normalisation never guesses', () {
      expect(PhoneBotSafety.normalizeMessageApp('WhatsApp'), 'whatsapp');
      expect(PhoneBotSafety.normalizeMessageApp('sms'), 'sms');
      expect(PhoneBotSafety.normalizeMessageApp('telegram'), isNull);
    });

    test('phone-number recipients vs names', () {
      expect(PhoneBotSafety.isPhoneNumberRecipient('+90 555 111 2233'), isTrue);
      expect(PhoneBotSafety.isPhoneNumberRecipient('05551112233'), isTrue);
      expect(PhoneBotSafety.isPhoneNumberRecipient('ماما'), isFalse);
      expect(PhoneBotSafety.isPhoneNumberRecipient('Ahmed 123'), isFalse);
      expect(PhoneBotSafety.phoneDigits('+90 (555) 111-2233'), '905551112233');
    });

    test('send label from dump, pending construction', () {
      expect(
          PhoneBotSafety.sendLabelFromDump(
              'Message [10,650,290,700] EditText editable\n'
              'Send [300,700,360,750]* Button\n'),
          'Send');
      expect(PhoneBotSafety.sendLabelFromDump('Chat [0,0,9,9]'), isNull);
      final pending = PhoneBotSafety.preparedMessagePending(
        app: 'sms',
        recipient: '+905551112233',
        text: ' exact text ',
        sendLabel: 'Send',
        foregroundPackage: 'com.google.android.apps.messaging',
      );
      expect(pending['tool'], 'clickText');
      expect(pending['text'], 'Send');
      expect(pending['_preparedText'], ' exact text ');
      expect(pending['_preparedRecipient'], '+905551112233');
    });

    test('registry, Phone Bot and bundle carry prepareMessage', () {
      final def = ToolRegistry.byName('prepareMessage');
      expect(def, isNotNull);
      expect(def!.need, ToolNeed.accessibility);
      expect(def.requiredArgs, ['app', 'recipient', 'text']);
      expect(Bot.byId(Bot.phoneBotId).allowedTools, contains('prepareMessage'));
      expect(ToolBundle.byId(ToolBundle.phoneToolBundleId)!.toolNames,
          contains('prepareMessage'));
    });
  });

  group('executeTool — prepareMessage and raw-tap gate', () {
    const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');
    late Directory dir;
    late AgentService agent;
    var foreground = <String, Object?>{
      'package': 'com.orailnoor.privatelm',
      'isLauncher': false,
    };
    var clickTexts = <String>[];
    var tapCalls = 0;
    var typedTexts = <String>[];
    var composerCalls = <Map<dynamic, dynamic>>[];
    var composerText = '';

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('voice_prepare');
      Hive.init(dir.path);
      Get.put<HiveService>(await HiveService().init());
      foreground = {
        'package': 'com.orailnoor.privatelm',
        'isLauncher': false,
      };
      clickTexts = [];
      tapCalls = 0;
      typedTexts = [];
      composerCalls = [];
      composerText = '';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        switch (call.method) {
          case 'agentGuestSetupStatus':
            return {'state': 'ready', 'packagesInstalled': true};
          case 'agentAccessibilityEnabled':
            return true;
          case 'agentForegroundPackage':
            return foreground;
          case 'agentDumpScreen':
            // The composer's field carries the typed text, as a
            // real EditText dump does.
            return 'Chat [0,0,400,80] TextView\n'
                '${composerText.isEmpty ? 'Message' : composerText} [10,650,290,700] EditText editable focused\n'
                'Send [300,700,360,750]* Button\n';
          case 'agentOpenApp':
            final query = '${call.arguments['query']}';
            if (query == 'com.whatsapp' || query == 'WhatsApp') {
              foreground = {
                'package': 'com.whatsapp',
                'isLauncher': false,
              };
              return 'com.whatsapp';
            }
            return null;
          case 'agentOpenMessageComposer':
            composerCalls.add(call.arguments as Map);
            composerText = '${call.arguments['text']}';
            foreground = {
              'package': 'com.whatsapp',
              'isLauncher': false,
            };
            return 'com.whatsapp';
          case 'agentClickText':
            clickTexts.add('${call.arguments['text']}');
            return true;
          case 'agentTap':
            tapCalls++;
            return true;
          case 'agentTypeText':
            typedTexts.add('${call.arguments['text']}');
            composerText = '${call.arguments['text']}';
            return true;
          default:
            return null;
        }
      });
      agent = AgentService();
      Get.put<AgentService>(agent);
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, null);
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
    });

    test('number recipient: composer opens, stops, never sends', () async {
      final result = await agent.executeTool(
        {
          'tool': 'prepareMessage',
          'app': 'whatsapp',
          'recipient': '+905551112233',
          'text': 'مرحبا، وصلت؟',
        },
        availability: ToolAvailability.all(),
      );
      expect(result, startsWith(PhoneBotSafety.pendingConfirmationPrefix));
      expect(result, contains('+905551112233'));
      expect(result, contains('مرحبا، وصلت؟'));
      expect(result, contains('NOT sent'));
      expect(composerCalls.length, 1);
      // The send click has NOT run.
      expect(clickTexts, isEmpty);
      expect(agent.hasPendingDestructive, isTrue);
      expect(agent.pendingDestructive.value, isNotNull);
      expect(
          agent.pendingDestructiveCall!['_preparedRecipient'], '+905551112233');
      expect(agent.pendingDestructiveCall!['_preparedText'], 'مرحبا، وصلت؟');
      expect(
          agent.pendingDestructiveCall!['_foregroundPackage'], 'com.whatsapp');

      // Cancel clears; nothing sent, ever.
      agent.clearPendingDestructive();
      expect(agent.hasPendingDestructive, isFalse);
      expect(agent.pendingDestructive.value, isNull);
      expect(clickTexts, isEmpty);
      expect(await agent.runPendingDestructive(), isNull);
      expect(clickTexts, isEmpty);
    });

    test('approval runs exactly one send click and verifies', () async {
      await agent.executeTool(
        {
          'tool': 'prepareMessage',
          'app': 'whatsapp',
          'recipient': '+905551112233',
          'text': 'hi',
        },
        availability: ToolAvailability.all(),
      );
      expect(clickTexts, isEmpty);
      // User approves from MindLoca.
      foreground = {
        'package': 'com.orailnoor.privatelm',
        'isLauncher': false,
      };
      final output = await agent.runPendingDestructive();
      expect(clickTexts, ['Send']);
      expect(output, contains('sent the prepared message'));
      expect(output, contains('Verify: foreground com.whatsapp'));
      expect(agent.hasPendingDestructive, isFalse);
      // A second yes cannot re-send.
      expect(await agent.runPendingDestructive(), isNull);
      expect(clickTexts, ['Send']);
    });

    test('approval refuses when the composer is gone', () async {
      await agent.executeTool(
        {
          'tool': 'prepareMessage',
          'app': 'whatsapp',
          'recipient': '+905551112233',
          'text': 'hi there',
        },
        availability: ToolAvailability.all(),
      );
      // Screen moved on: neither text nor recipient is visible.
      composerText = 'unrelated screen';
      foreground = {
        'package': 'com.orailnoor.privatelm',
        'isLauncher': false,
      };
      final output = await agent.runPendingDestructive();
      expect(output, contains('I did not send'));
      expect(clickTexts, isEmpty);
    });

    test('name recipient: open, tap name, focus field, type, stop', () async {
      final result = await agent.executeTool(
        {
          'tool': 'prepareMessage',
          'app': 'whatsapp',
          'recipient': 'ماما',
          'text': 'أنا بالطريق',
        },
        availability: ToolAvailability.all(),
      );
      expect(result, startsWith(PhoneBotSafety.pendingConfirmationPrefix));
      expect(clickTexts, ['ماما']); // name tap only — no send
      expect(typedTexts, ['أنا بالطريق']);
      expect(agent.pendingDestructiveCall!['_preparedRecipient'], 'ماما');
    });

    test('bad app / empty text fails, nothing pending', () async {
      for (final call in [
        {
          'tool': 'prepareMessage',
          'app': 'telegram',
          'recipient': 'x',
          'text': 'hi'
        },
        {
          'tool': 'prepareMessage',
          'app': 'sms',
          'recipient': '+905551112233',
          'text': '  '
        },
      ]) {
        final result =
            await agent.executeTool(call, availability: ToolAvailability.all());
        expect(result, contains('prepareMessage failed'));
        expect(agent.hasPendingDestructive, isFalse);
      }
      expect(composerCalls, isEmpty);
      expect(clickTexts, isEmpty);
    });

    test('raw tap on Send waits; approval taps once', () async {
      // Retained dump comes from a dumpScreen read, as in a run.
      await agent.executeTool({'tool': 'dumpScreen'},
          availability: ToolAvailability.all());
      final gated = await agent.executeTool(
        {'tool': 'tap', 'x': 330, 'y': 725},
        availability: ToolAvailability.all(),
      );
      expect(gated, startsWith(PhoneBotSafety.pendingConfirmationPrefix));
      expect(gated, contains('tapping "Send"'));
      expect(tapCalls, 0);
      expect(agent.pendingDestructiveCall!['_dangerousLabel'], 'Send');

      final output = await agent.runPendingDestructive();
      expect(tapCalls, 1);
      expect(output, contains('tapped'));
      expect(agent.hasPendingDestructive, isFalse);
    });

    test('raw tap off dangerous labels runs directly', () async {
      await agent.executeTool({'tool': 'dumpScreen'},
          availability: ToolAvailability.all());
      final result = await agent.executeTool(
        {'tool': 'tap', 'x': 100, 'y': 400},
        availability: ToolAvailability.all(),
      );
      expect(result, contains('tapped'));
      expect(tapCalls, 1);
      expect(agent.hasPendingDestructive, isFalse);
    });
  });

  group('ApprovalCard state', () {
    testWidgets('shows exact recipient/text; buttons fire callbacks',
        (tester) async {
      var approved = 0;
      var cancelled = 0;
      final pending = PhoneBotSafety.preparedMessagePending(
        app: 'whatsapp',
        recipient: 'ماما',
        text: 'أنا بالطريق',
        sendLabel: 'Send',
        foregroundPackage: 'com.whatsapp',
      );
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ApprovalCard(
            pending: pending,
            onApprove: () => approved++,
            onCancel: () => cancelled++,
          ),
        ),
      ));
      expect(find.textContaining('ماما'), findsWidgets);
      expect(find.textContaining('أنا بالطريق'), findsWidgets);
      expect(find.text('موافق'), findsOneWidget);
      expect(find.text('إلغاء'), findsOneWidget);
      await tester.tap(find.text('موافق'));
      expect(approved, 1);
      expect(cancelled, 0);
      await tester.tap(find.text('إلغاء'));
      expect(cancelled, 1);
    });
  });
}
