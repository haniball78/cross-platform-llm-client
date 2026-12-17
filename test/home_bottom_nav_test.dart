import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:privatelm/views/home_view.dart';

/// Bottom-nav overflow regression (device-proven 2026-12-12): the
/// elegance pass widened the active pill's horizontal padding to
/// 18, leaving ~46dp for the label in an ~82dp tab at phone
/// width — "Terminal"/"Settings" wrapped, clipped, and overflowed
/// the bar's 66dp height by 5px ("BOTTOM OVERFLOWED BY 5.0
/// PIXELS" debug stripes on the phone). The pill padding is 11
/// now and the label is single-line in a scale-down FittedBox.
void main() {
  setUp(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  Future<void> pumpNav(WidgetTester tester,
      {required double width, required int current}) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        bottomNavigationBar: HomeBottomNav(current: current, onTap: (_) {}),
      ),
    ));
    await tester.pump();
  }

  for (final width in [411.0, 360.0]) {
    for (var current = 0; current < 5; current++) {
      testWidgets(
          'no overflow and full labels at ${width}dp, tab $current active',
          (tester) async {
        await pumpNav(tester, width: width, current: current);
        expect(tester.takeException(), isNull,
            reason: 'bottom nav must not overflow at ${width}dp');
        for (final label in [
          'الدردشة',
          'الموديلات',
          'الوكيل',
          'المطوّر',
          'الإعدادات'
        ]) {
          expect(find.text(label), findsOneWidget,
              reason: 'label $label must render in full');
        }
      });
    }
  }

  testWidgets('tapping a tab reports its index', (tester) async {
    int? tapped;
    tester.view.physicalSize = const Size(411, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        bottomNavigationBar:
            HomeBottomNav(current: 0, onTap: (i) => tapped = i),
      ),
    ));
    await tester.tap(find.text('الإعدادات'));
    expect(tapped, 4);
  });
}
