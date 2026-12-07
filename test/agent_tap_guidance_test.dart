import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/tool_availability.dart';
import 'package:privatelm/services/tool_registry.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Test #19 S4b (2026-12-07): the model could not turn a dumpScreen
  // result into a tap — one tap with no args, one request for
  // coordinates it already had from the dump, two replies cut off.
  // The service was fine; the model simply was never told that the
  // [left,top,right,bottom] bounds ARE the tap coordinates. These
  // descriptions are what the model reads, so they must teach it.
  group('Tap guidance — turning a dump into a tap', () {
    test('tap description names dumpScreen and the bounds center', () {
      final tap = ToolRegistry.byName('tap')!;
      expect(tap.description, contains('dumpScreen'));
      expect(tap.description, contains('CENTER'));
      expect(tap.description, contains('(left+right)/2'));
      expect(tap.description, contains('never guess'));
    });

    test('clickText description prefers the exact dump text over tap', () {
      final clickText = ToolRegistry.byName('clickText')!;
      expect(clickText.description, contains('exact text'));
      expect(clickText.description, contains('dumpScreen'));
      expect(clickText.description, contains('prefer this over tap'));
    });

    test('dumpScreen description points at the tap center and clickText',
        () {
      final dump = ToolRegistry.byName('dumpScreen')!;
      expect(dump.description, contains('center'));
      expect(dump.description, contains('clickText'));
    });

    test('rendered list carries the guidance to the model', () {
      final rendered = ToolRegistry.render(ToolAvailability.all());
      expect(rendered, contains('CENTER'));
      expect(rendered, contains('prefer this over tap'));
    });
  });
}
