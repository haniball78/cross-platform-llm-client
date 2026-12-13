import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/sd_isolate_processor.dart';

void main() {
  group('generationThreadCount leaves cores for the UI', () {
    test('8-core phone uses at most 4', () {
      expect(generationThreadCount(8), 4);
    });
    test('6 cores uses 4, 4 cores uses 2', () {
      expect(generationThreadCount(6), 4);
      expect(generationThreadCount(4), 2);
    });
    test('tiny devices still generate', () {
      expect(generationThreadCount(2), 1);
      expect(generationThreadCount(1), 1);
    });
  });

  group('UiUpdateThrottle', () {
    test('allows first, blocks inside interval, allows after', () {
      final throttle = UiUpdateThrottle();
      final t0 = DateTime(2026, 12, 13, 14, 49);
      expect(throttle.allow(t0), isTrue);
      expect(throttle.allow(t0.add(const Duration(milliseconds: 100))),
          isFalse);
      expect(throttle.allow(t0.add(const Duration(milliseconds: 250))),
          isTrue);
    });

    test('force always passes (final step / errors)', () {
      final throttle = UiUpdateThrottle();
      final t0 = DateTime(2026, 12, 13, 14, 49);
      expect(throttle.allow(t0), isTrue);
      expect(
          throttle.allow(t0.add(const Duration(milliseconds: 10)),
              force: true),
          isTrue);
    });
  });
}
