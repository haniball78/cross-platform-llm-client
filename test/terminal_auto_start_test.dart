import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/terminal_service.dart';

void main() {
  group('AutoStartGuard', () {
    test('first take succeeds, later takes fail', () {
      final guard = AutoStartGuard();
      expect(guard.take(), isTrue);
      expect(guard.take(), isFalse);
      expect(guard.take(), isFalse);
    });

    test('guards are independent', () {
      final a = AutoStartGuard();
      final b = AutoStartGuard();
      expect(a.take(), isTrue);
      expect(b.take(), isTrue);
      expect(a.take(), isFalse);
    });
  });
}
