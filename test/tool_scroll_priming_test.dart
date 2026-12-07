import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/tool_registry.dart';

/// Scroll-direction priming: the examples the model copies must show
/// the common case (scroll down to see more below), and the
/// descriptions must name both directions.
///
/// Browser test #5: the agent copied the old guestBrowserScroll
/// example dy:-600 and scrolled up when it meant to scroll down.
/// The implementation proves the sign: guestBrowserScroll sends dy
/// straight through as a CDP mouseWheel deltaY (positive scrolls
/// down, negative up — see GuestBrowserService.scrollBy and the
/// terminal drag handler, which negates an upward drag into a
/// positive dy), and the native swipe dispatches the (x1,y1)->(x2,y2)
/// path as given, so a finger-up swipe (y2 < y1) scrolls content
/// down.
void main() {
  ToolDefinition byName(String name) =>
      ToolRegistry.all.firstWhere((t) => t.name == name);

  test('guestBrowserScroll example scrolls down (positive dy)', () {
    final scroll = byName('guestBrowserScroll');
    expect(scroll.example, contains('"dy":600'));
    expect(scroll.example, isNot(contains('"dy":-600')));
    expect(scroll.description, contains('positive'));
    expect(scroll.description, contains('down'));
    expect(scroll.description, contains('negative'));
    expect(scroll.description, contains('up'));
  });

  test('swipe example is a finger-up gesture (scrolls down)', () {
    final swipe = byName('swipe');
    expect(swipe.example, contains('"y1":600'));
    expect(swipe.example, contains('"y2":200'));
    expect(swipe.description, contains('up'));
    expect(swipe.description, contains('down'));
  });
}
