import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/element_finder.dart';

void main() {
  group('normalizeForMatch', () {
    test('unifies Arabic variants', () {
      expect(normalizeForMatch('الإعدادات'), 'الاعدادات');
      expect(normalizeForMatch('المدرسة'), 'المدرسه');
      expect(normalizeForMatch('موسى'), 'موسي');
    });
  });

  group('elementMatchScore', () {
    test('exact and contains', () {
      expect(elementMatchScore('المنبهات', 'المنبهات'), 100);
      expect(elementMatchScore('قائمة المنبهات', 'المنبهات'), 90);
    });
    test('hamza-insensitive', () {
      expect(elementMatchScore('الإعدادات', 'الاعدادات'), 100);
    });
    test('stem/prefix: منبه finds المنبهات', () {
      expect(elementMatchScore('المنبهات', 'منبه'), greaterThanOrEqualTo(40));
    });
    test('no match is zero', () {
      expect(elementMatchScore('الكاميرا', 'المنبهات'), 0);
    });
  });

  group('bestElementMatch', () {
    const dump = 'الساعة [0,0,100,50]* Button\n'
        'المنبهات [0,60,100,110]* Button\n'
        'المؤقت [0,120,100,170] TextView\n';
    test('finds by approximate Arabic name', () {
      expect(bestElementMatch(dump, 'منبه')?.label, 'المنبهات');
    });
    test('returns null when absent', () {
      expect(bestElementMatch(dump, 'الطقس'), isNull);
    });
    test('cross-language: About phone finds حول الهاتف', () {
      const settingsDump = 'الاتصالات [0,0,100,50]* Button\n'
          'حول الهاتف [0,60,100,110]* Button\n';
      expect(bestElementMatch(settingsDump, 'About phone')?.label,
          'حول الهاتف');
      expect(bestElementMatch(dump, 'Alarms')?.label, 'المنبهات');
    });
  });

  group('appAliasFor', () {
    test('alarm names resolve to clock', () {
      expect(appAliasFor('Alarm'), 'clock');
      expect(appAliasFor('المنبه'), 'clock');
      expect(appAliasFor('الإعدادات'), 'settings');
      expect(appAliasFor('WhatsApp'), isNull);
    });
  });
}
