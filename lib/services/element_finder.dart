/// Finding a screen element by NAME — the way a person would.
///
/// The user gives a simple natural command ("افتح المنبهات",
/// "اضغط على الإعدادات"); the agent must find the thing itself.
/// Coordinates are an internal detail of the final tap, never
/// something the user (or ideally the model) supplies. This pure
/// matcher scores dump labels against the requested name with
/// Arabic-aware normalisation, so "الاعدادات" finds "الإعدادات",
/// "منبه" finds "المنبهات", and word order does not matter.
library;

import 'screen_snapshot.dart';

/// Normalises Arabic/Latin text for matching: strips diacritics
/// and tatweel, unifies ة/ه, ى/ي, إ/أ/آ/ا, ؤ/و, ئ/ي, lowercases,
/// and drops punctuation.
String normalizeForMatch(String s) {
  var out = s.toLowerCase();
  out = out.replaceAll(RegExp(r'[ً-ٰٟـ]'), '');
  out = out
      .replaceAll(RegExp(r'[إأآ]'), 'ا')
      .replaceAll('ة', 'ه')
      .replaceAll('ى', 'ي')
      .replaceAll('ؤ', 'و')
      .replaceAll('ئ', 'ي');
  out = out.replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ');
  return out.replaceAll(RegExp(r'\s+'), ' ').trim();
}

List<String> _tokens(String s) =>
    normalizeForMatch(s).split(' ').where((t) => t.isNotEmpty).toList();

/// Strips the Arabic definite article for token comparison, so
/// "منبه" and "المنبه" compare equal at the stem level.
String _stem(String token) =>
    token.startsWith('ال') && token.length > 3 ? token.substring(2) : token;

/// Match score of [label] against [query]: 100 exact, 90 label
/// contains query, 80 query contains label, then token overlap
/// (stem-aware, prefix-aware) scaled to 70. 0 = no match.
int elementMatchScore(String label, String query) {
  final l = normalizeForMatch(label);
  final q = normalizeForMatch(query);
  if (l.isEmpty || q.isEmpty) return 0;
  if (l == q) return 100;
  if (l.contains(q)) return 90;
  if (q.contains(l) && l.length >= 3) return 80;
  final lt = _tokens(label).map(_stem).toList();
  final qt = _tokens(query).map(_stem).toList();
  if (qt.isEmpty) return 0;
  var hits = 0;
  for (final token in qt) {
    final hit = lt.any((t) =>
        t == token ||
        (token.length >= 3 && t.startsWith(token)) ||
        (t.length >= 3 && token.startsWith(t)));
    if (hit) hits++;
  }
  if (hits == 0) return 0;
  return (70 * hits / qt.length).round();
}

/// Best node for [query] in [dump], or null below [minScore].
/// Clickable nodes win ties — the agent taps things, and a
/// non-clickable label usually sits inside a clickable parent
/// whose own label may be empty; the caller taps the label's
/// centre internally either way.
ScreenNode? bestElementMatch(String dump, String query,
    {int minScore = 40}) {
  final queries = [query, ...elementAliasesFor(query)];
  ScreenNode? best;
  var bestScore = 0;
  for (final node in ScreenSnapshot.parse(dump)) {
    if (node.label.isEmpty || node.password) continue;
    var score = 0;
    for (final q in queries) {
      final s = elementMatchScore(node.label, q);
      if (s > score) score = s;
    }
    if (score == 0) continue;
    if (node.clickable) score += 5;
    if (score > bestScore) {
      bestScore = score;
      best = node;
    }
  }
  return bestScore >= minScore ? best : null;
}

/// Common app-name aliases the model/user may say, mapped to the
/// name the launcher/package actually carries. Live proof
/// 2026-12-19: openApp "Alarm" found nothing — the app is Clock
/// (الساعة). The agent resolves this itself; the user never
/// needs the exact app name.
const appNameAliases = <String, String>{
  'alarm': 'clock',
  'alarms': 'clock',
  'المنبه': 'clock',
  'منبه': 'clock',
  'المنبهات': 'clock',
  'الساعة': 'clock',
  'ساعة': 'clock',
  'المؤقت': 'clock',
  'الكاميرا': 'camera',
  'كاميرا': 'camera',
  'الصور': 'gallery',
  'المعرض': 'gallery',
  'الملفات': 'files',
  'الإعدادات': 'settings',
  'الاعدادات': 'settings',
  'الضبط': 'settings',
  'الرسائل': 'messages',
  'الهاتف': 'phone',
  'جهات الاتصال': 'contacts',
  'الأسماء': 'contacts',
  'الخرائط': 'maps',
  'الطقس': 'weather',
  'الآلة الحاسبة': 'calculator',
  'الحاسبة': 'calculator',
  'التقويم': 'calendar',
  'الملاحظات': 'notes',
  'واتساب': 'whatsapp',
  'واتس': 'whatsapp',
  'تلغرام': 'telegram',
  'تيليغرام': 'telegram',
  'يوتيوب': 'youtube',
  'المتصفح': 'chrome',
};

/// Common on-screen element names in English/Arabic pairs. The
/// model may ask in one language while the phone shows the other
/// (live proof 2026-12-19: findAndTap "About phone" scrolled 4
/// screens past «حول الهاتف»). Matching tries both sides.
const elementNamePairs = <(String, String)>[
  ('about phone', 'حول الهاتف'),
  ('alarms', 'المنبهات'),
  ('alarm', 'المنبه'),
  ('timer', 'المؤقت'),
  ('stopwatch', 'ساعة الإيقاف'),
  ('world clock', 'الساعة العالمية'),
  ('settings', 'الإعدادات'),
  ('connections', 'الاتصالات'),
  ('wi-fi', 'واي فاي'),
  ('bluetooth', 'البلوتوث'),
  ('display', 'الشاشة'),
  ('battery', 'البطارية'),
  ('apps', 'التطبيقات'),
  ('notifications', 'الإشعارات'),
  ('sounds and vibration', 'الأصوات والاهتزاز'),
  ('accessibility', 'إمكانية الوصول'),
  ('security and privacy', 'الأمان والخصوصية'),
  ('accounts', 'الحسابات'),
  ('language', 'اللغة'),
  ('wallpaper', 'الخلفية'),
  ('themes', 'السمات'),
  ('search', 'بحث'),
  ('save', 'حفظ'),
  ('cancel', 'إلغاء'),
  ('delete', 'حذف'),
  ('send', 'إرسال'),
  ('back', 'رجوع'),
  ('next', 'التالي'),
  ('done', 'تم'),
  ('add', 'إضافة'),
  ('edit', 'تعديل'),
  ('share', 'مشاركة'),
  ('download', 'تنزيل'),
  ('camera', 'الكاميرا'),
  ('gallery', 'المعرض'),
  ('messages', 'الرسائل'),
  ('phone', 'الهاتف'),
  ('contacts', 'جهات الاتصال'),
  ('calendar', 'التقويم'),
  ('notes', 'الملاحظات'),
  ('calculator', 'الحاسبة'),
  ('clock', 'الساعة'),
  ('weather', 'الطقس'),
  ('maps', 'الخرائط'),
  ('files', 'الملفات'),
];

/// The other-language names for [query], empty when none known.
List<String> elementAliasesFor(String query) {
  final q = normalizeForMatch(query);
  final out = <String>[];
  for (final (en, ar) in elementNamePairs) {
    if (normalizeForMatch(en) == q) out.add(ar);
    if (normalizeForMatch(ar) == q) out.add(en);
  }
  return out;
}

/// The alias target for [query], or null when none applies.
String? appAliasFor(String query) =>
    appNameAliases[query.trim().toLowerCase()] ??
    appNameAliases[normalizeForMatch(query)];
