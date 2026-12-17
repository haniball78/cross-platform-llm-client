import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/core/ui.dart';
import 'package:privatelm/views/home_view.dart';

void main() {
  testWidgets('segmented thumb sits under selected item in RTL and taps hit it',
      (tester) async {
    String selected = 'a';
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: StatefulBuilder(builder: (context, setState) {
            return AppSegmented<String>(
              items: const [('a', 'أ'), ('b', 'ب'), ('c', 'ج')],
              selected: selected,
              onChanged: (v) => setState(() => selected = v),
            );
          }),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    // In RTL item 'a' is rightmost; its centre must be right of 'c'.
    final a = tester.getCenter(find.text('أ'));
    final c = tester.getCenter(find.text('ج'));
    expect(a.dx, greaterThan(c.dx));
    // Tapping the visual position of each label selects that label.
    await tester.tap(find.text('ج'));
    await tester.pumpAndSettle();
    expect(selected, 'c');
    await tester.tap(find.text('أ'));
    await tester.pumpAndSettle();
    expect(selected, 'a');
  });

  testWidgets('bottom nav tap selects the tapped tab in RTL', (tester) async {
    int tapped = -1;
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          bottomNavigationBar:
              HomeBottomNav(current: 0, onTap: (i) => tapped = i),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final size = tester.getSize(find.byType(HomeBottomNav));
    // RTL: first tab rightmost. Tap far right -> tab 0, far left -> tab 4.
    final origin = tester.getTopLeft(find.byType(HomeBottomNav));
    await tester.tapAt(origin + Offset(size.width - 20, 30));
    expect(tapped, 0);
    await tester.tapAt(origin + const Offset(20, 30));
    expect(tapped, 4);
  });
}
