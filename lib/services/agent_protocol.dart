/// Joyride-style protocol discipline on MindLoca's own systems.
///
/// Pure Dart — generation stamps, receipts, forbidden windows and
/// editor brakes, unit-testable without a phone. The screen tree
/// stays the eye and element taps stay the hand; this layer only
/// decides whether an act is fresh, allowed, and honestly reported.
library;

import 'screen_snapshot.dart';

/// Outcome of one agent act, Joyride-style: every act ends with a
/// receipt, never silence.
enum ReceiptStatus { succeeded, skipped, failed }

/// One-line receipt appended to a tool result.
String receipt(ReceiptStatus status, String reason) =>
    'receipt: ${status.name} — $reason';

/// A screen read stamped with the native window generation at read
/// time. An act based on an older generation than the current
/// window is stale: the screen changed since the model looked, so
/// the act is skipped, never executed blind.
class ScreenStamp {
  final int generation;
  final String? packageName;
  const ScreenStamp(this.generation, this.packageName);

  bool isStaleAgainst(ScreenStamp? current) =>
      current == null || current.generation != generation;
}

/// Windows the agent must never tap in, whatever the model asks:
/// permission grants, package installers, and the lock screen.
/// Granting a permission or installing is the user's own finger.
bool isForbiddenWindow({String? packageName, String? className}) {
  final pkg = (packageName ?? '').toLowerCase();
  final cls = (className ?? '').toLowerCase();
  const forbiddenPackages = {
    'com.google.android.permissioncontroller',
    'com.android.permissioncontroller',
    'com.android.packageinstaller',
    'com.google.android.packageinstaller',
    'com.samsung.android.packageinstaller',
  };
  if (forbiddenPackages.contains(pkg)) return true;
  if (cls.contains('grantpermissions') ||
      cls.contains('packageinstaller') ||
      cls.contains('keyguard')) {
    return true;
  }
  // SystemUI only when it is the lock screen, not the shade.
  if (pkg == 'com.android.systemui' && cls.contains('keyguard')) {
    return true;
  }
  return false;
}

/// Editor brake: text typed by the agent can never submit. Enter
/// and Tab become spaces (navigation only, never send), so a
/// newline in model text cannot fire a send/confirm action.
/// Returns the safe text and whether anything was neutralised.
({String text, bool neutralised}) sanitizeTypeText(String text) {
  final safe = text.replaceAll(RegExp(r'[\r\n\t]'), ' ');
  return (text: safe, neutralised: safe != text);
}

/// The node a clickText would land on in [dump], for cursor/ink
/// and password checks. Exact label first, then contains,
/// case-insensitive — mirroring the native find.
ScreenNode? nodeForLabel(String dump, String text) {
  final nodes = ScreenSnapshot.parse(dump);
  final needle = text.trim().toLowerCase();
  if (needle.isEmpty) return null;
  for (final n in nodes) {
    if (n.label.trim().toLowerCase() == needle) return n;
  }
  for (final n in nodes) {
    if (n.label.toLowerCase().contains(needle)) return n;
  }
  return null;
}

/// True when the focused editable in [dump] is a password field:
/// typing into it is refused entirely, whatever the text.
bool focusedFieldIsPassword(String dump) {
  for (final n in ScreenSnapshot.parse(dump)) {
    if (n.editable && n.focused && n.password) return true;
  }
  return false;
}
