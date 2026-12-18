import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/agent_protocol.dart';

void main() {
  group('generation stamp', () {
    test('same generation is fresh, changed window is stale', () {
      const read = ScreenStamp(7, 'com.example');
      expect(read.isStaleAgainst(const ScreenStamp(7, 'com.example')),
          isFalse);
      expect(read.isStaleAgainst(const ScreenStamp(8, 'com.other')),
          isTrue);
      expect(read.isStaleAgainst(null), isTrue);
    });
  });

  group('receipts', () {
    test('named outcomes', () {
      expect(receipt(ReceiptStatus.skipped, 'stale screen'),
          'receipt: skipped — stale screen');
      expect(receipt(ReceiptStatus.succeeded, 'tapped'),
          startsWith('receipt: succeeded'));
      expect(receipt(ReceiptStatus.failed, 'no field'),
          startsWith('receipt: failed'));
    });
  });

  group('forbidden windows', () {
    test('permission, installer, lock refused; normal app allowed', () {
      expect(
          isForbiddenWindow(
              packageName: 'com.google.android.permissioncontroller'),
          isTrue);
      expect(
          isForbiddenWindow(packageName: 'com.android.packageinstaller'),
          isTrue);
      expect(
          isForbiddenWindow(
              packageName: 'com.android.systemui',
              className: 'KeyguardActivity'),
          isTrue);
      expect(
          isForbiddenWindow(
              packageName: 'com.whatsapp',
              className: 'Conversation'),
          isFalse);
      expect(
          isForbiddenWindow(
              packageName: 'com.android.systemui',
              className: 'NotificationShade'),
          isFalse);
    });
  });

  group('editor brakes', () {
    test('enter and tab can never submit', () {
      final r = sanitizeTypeText('hello\nworld\t!');
      expect(r.text, 'hello world !');
      expect(r.neutralised, isTrue);
      expect(sanitizeTypeText('plain').neutralised, isFalse);
    });

    test('focused password field detected from dump', () {
      const dump = '(password field) [10,100,300,150] EditText '
          'editable focused password\n'
          'Sign in [10,200,300,250]* Button';
      expect(focusedFieldIsPassword(dump), isTrue);
      const normal = 'Message [10,100,300,150] EditText editable focused';
      expect(focusedFieldIsPassword(normal), isFalse);
    });

    test('node lookup for cursor target', () {
      const dump = 'Clock [10,100,110,200]* TextView\n'
          'Alarm clock [10,300,210,400]* TextView';
      expect(nodeForLabel(dump, 'clock')?.top, 100);
      expect(nodeForLabel(dump, 'missing'), isNull);
    });
  });
}
