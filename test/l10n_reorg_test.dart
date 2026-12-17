import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/core/l10n.dart';

void main() {
  test('10 languages, every key translated in every locale', () {
    expect(L10n.supported.length, 10);
    expect(L10n.supported.keys,
        containsAll(['ar', 'en', 'es', 'fr', 'de', 'tr', 'ru', 'pt', 'hi', 'zh']));
    final coverage = L10n.coverage();
    for (final e in coverage.entries) {
      expect(e.value, L10n.keys.length + L10n.extraKeys.length,
          reason: '${e.key} must cover all keys');
    }
  });

  test('nav labels per language + RTL only for Arabic', () {
    L10n.code.value = 'ar';
    expect('nav_chat'.loc, 'الدردشة');
    expect('nav_agent'.loc, 'الوكيل');
    expect('nav_developer'.loc, 'المطوّر');
    expect(L10n.direction, TextDirection.rtl);
    L10n.code.value = 'en';
    expect('nav_settings'.loc, 'Settings');
    expect(L10n.direction, TextDirection.ltr);
    L10n.code.value = 'tr';
    expect('nav_models'.loc, 'Modeller');
    expect('language'.loc, 'Dil');
    L10n.code.value = 'zh';
    expect('nav_agent'.loc, '智能体');
    L10n.code.value = 'ar';
  });

  test('expanded UI strings switch ar/en/tr', () {
    L10n.code.value = 'ar';
    final ar = 'ui_cancel'.loc;
    L10n.code.value = 'en';
    expect('ui_cancel'.loc, 'Cancel');
    L10n.code.value = 'tr';
    expect('ui_cancel'.loc, 'İptal');
    expect(ar, isNot('Cancel'));
    expect(L10n.extraKeys.length, greaterThan(300));
    L10n.code.value = 'ar';
  });

  test('unknown key falls back to itself, never crashes', () {
    expect('no_such_key'.loc, 'no_such_key');
  });
}
