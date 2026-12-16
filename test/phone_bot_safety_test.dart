import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/phone_bot_safety.dart';

/// Bots, slice 4 — the Phone Bot safety rules, pure: when a tap may
/// run, which words approve a destructive action, and which shell
/// commands are destructive. No channels, no engine — the rule
/// alone, so a failure here names the rule, not the wiring.
void main() {
  group('mayAct — never tap while the user is using the phone', () {
    test('a failed screen query fails closed: no tap', () {
      expect(
        PhoneBotSafety.mayAct(
          foregroundPackage: null,
          isLauncher: false,
        ),
        isFalse,
      );
    });

    test('PrivateLM itself in front: tap', () {
      expect(
        PhoneBotSafety.mayAct(
          foregroundPackage: PhoneBotSafety.ownPackage,
          isLauncher: false,
        ),
        isTrue,
      );
    });

    test('the home screen in front: tap', () {
      expect(
        PhoneBotSafety.mayAct(
          foregroundPackage: 'com.sec.android.app.launcher',
          isLauncher: true,
        ),
        isTrue,
      );
    });

    test('another app in front: no tap', () {
      expect(
        PhoneBotSafety.mayAct(
          foregroundPackage: 'com.whatsapp',
          isLauncher: false,
        ),
        isFalse,
      );
    });

    test('the screen the bot opened this run: tap', () {
      expect(
        PhoneBotSafety.mayAct(
          foregroundPackage: 'com.sec.android.app.camera',
          isLauncher: false,
          lastSeenPackage: 'com.sec.android.app.camera',
        ),
        isTrue,
      );
    });

    test('a different screen than the last bot action: no tap', () {
      expect(
        PhoneBotSafety.mayAct(
          foregroundPackage: 'com.whatsapp',
          isLauncher: false,
          lastSeenPackage: 'com.sec.android.app.camera',
        ),
        isFalse,
      );
    });
  });

  group('isApproval — exact words only', () {
    test('Arabic and English approval words pass', () {
      for (final word in [
        'نعم',
        'موافق',
        'أيوه',
        'ايوه',
        'أيوة',
        'تمام',
        'yes',
        'ok',
        'okay',
        'confirm',
        'go ahead',
        'do it',
      ]) {
        expect(PhoneBotSafety.isApproval(word), isTrue, reason: word);
      }
    });

    test('approval inside a longer sentence is not approval', () {
      expect(PhoneBotSafety.isApproval('yes please'), isFalse);
      expect(PhoneBotSafety.isApproval('نعم، شكرا'), isFalse);
      expect(PhoneBotSafety.isApproval('no'), isFalse);
      expect(PhoneBotSafety.isApproval(''), isFalse);
    });

    test('case and surrounding space do not matter', () {
      expect(PhoneBotSafety.isApproval('  YES  '), isTrue);
      expect(PhoneBotSafety.isApproval('Ok'), isTrue);
    });
  });

  group('isDestructiveShellCommand — delete, remove, stop, reboot, set', () {
    test('destructive commands ask first', () {
      for (final command in [
        'rm -rf /sdcard/Download/x',
        'rm file.txt',
        'sudo rm -rf /data/x',
        'ls; rm x',
        'pm uninstall com.example.app',
        'pm clear com.example.app',
        'am force-stop com.example.app',
        'reboot',
        'sudo reboot',
        'settings put global airplane_mode_on 1',
        'settings delete global foo',
      ]) {
        expect(
          PhoneBotSafety.isDestructiveShellCommand(command),
          isTrue,
          reason: command,
        );
      }
    });

    test('read-only commands run directly', () {
      for (final command in [
        'ls /sdcard',
        'getprop ro.build.version.sdk',
        'pm list packages',
        'settings list global',
        'echo rm',
        'dumpsys activity',
      ]) {
        expect(
          PhoneBotSafety.isDestructiveShellCommand(command),
          isFalse,
          reason: command,
        );
      }
    });
  });

  group('tapTools — input injection waits for an idle phone', () {
    test('typeText, scroll and openApp are tap-class', () {
      for (final tool in ['typeText', 'scroll', 'openApp']) {
        expect(PhoneBotSafety.tapTools, contains(tool), reason: tool);
      }
      // No-service one-shots do not inject input or yank an app
      // into the foreground: they are not tap-class.
      for (final tool in ['copyText', 'setAlarm', 'createReminder']) {
        expect(PhoneBotSafety.tapTools, isNot(contains(tool)),
            reason: tool);
      }
    });
  });

  group('isDangerousClickLabel — send/pay/buy/delete ask first', () {
    test('English dangerous labels ask', () {
      for (final label in [
        'Send',
        'Send message',
        'Pay',
        'Pay now',
        'Buy',
        'Buy now',
        'Delete',
        'Delete account',
        'Purchase',
        'Confirm order',
        'Place order',
        'Checkout',
      ]) {
        expect(PhoneBotSafety.isDangerousClickLabel(label), isTrue,
            reason: label);
      }
    });

    test('Arabic dangerous labels ask', () {
      for (final label in [
        'إرسال',
        'أرسل',
        'دفع',
        'شراء',
        'حذف',
        'تأكيد الطلب',
      ]) {
        expect(PhoneBotSafety.isDangerousClickLabel(label), isTrue,
            reason: label);
      }
    });

    test('ordinary labels do not ask', () {
      for (final label in [
        'Settings',
        'Sender',
        'Payment methods',
        'Search',
        'Back',
        'الرسائل',
        '',
      ]) {
        expect(PhoneBotSafety.isDangerousClickLabel(label), isFalse,
            reason: label);
      }
    });
  });
}
