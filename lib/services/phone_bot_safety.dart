/// Phone Bot safety: when a tap may run, and what must wait for a yes.
///
/// Pure Dart — no Flutter, no channels, no GetX — so it is
/// unit-testable on its own, like bot.dart. The engine asks the
/// native side what is on screen and applies [mayAct]; the rule
/// never asks the native side itself.
///
/// Two rules, both binding:
///
/// 1. Never tap while the user is actively using the phone. A
///    tap-class tool (tap, clickText, swipe, back, home, recents)
///    only runs while PrivateLM itself is in front, while the home
///    screen is in front, or while the screen the bot already
///    opened this run is in front. Anything else means the user is
///    using another app, and the tap is refused. A failed screen
///    query fails closed: no tap.
/// 2. Ask before anything destructive. A wirelessShell command that
///    deletes, uninstalls, clears, force-stops, reboots, or changes
///    a system setting never runs unseen: it waits for the user's
///    next message to be an exact approval word.
library;

/// The phone-safety rules for tap-class tools and destructive shell
/// commands.
class PhoneBotSafety {
  /// This app's package: taps are always allowed while PrivateLM
  /// itself is in front — the user asked the bot from here.
  static const ownPackage = 'com.orailnoor.privatelm';

  /// Tools that inject input into the foreground app. They never
  /// run while the user is actively using another app.
  static const tapTools = <String>{
    'tap',
    'clickText',
    'swipe',
    'back',
    'home',
    'recents',
  };

  /// Whether a tap-class action may run.
  ///
  /// - [foregroundPackage] null (the query failed) → false: fail
  ///   closed, never tap blind.
  /// - the app's own package → true.
  /// - the default launcher ([isLauncher]) → true: nothing to
  ///   disturb on the home screen.
  /// - the same package as the last bot action this run
  ///   ([lastSeenPackage]) → true: the bot is still working on the
  ///   screen it opened.
  /// - anything else → false: the user is using another app.
  static bool mayAct({
    required String? foregroundPackage,
    required bool isLauncher,
    String? lastSeenPackage,
  }) {
    if (foregroundPackage == null) return false;
    if (foregroundPackage == ownPackage) return true;
    if (isLauncher) return true;
    if (lastSeenPackage != null && foregroundPackage == lastSeenPackage) {
      return true;
    }
    return false;
  }

  /// Words that approve a pending destructive action. Exact match
  /// after trimming, case-insensitive — a "yes" inside a longer
  /// sentence is not approval, and neither is a "yes" answering
  /// something else (any non-approval message clears the pending
  /// approval first).
  static const approvalWords = <String>{
    'yes',
    'ok',
    'okay',
    'confirm',
    'go ahead',
    'do it',
    'نعم',
    'موافق',
    'أيوه',
    'ايوه',
    'أيوة',
    'تمام',
  };

  /// True when [text] is exactly an approval word.
  static bool isApproval(String text) =>
      approvalWords.contains(text.trim().toLowerCase());

  /// Whether a wirelessShell command is destructive: it deletes
  /// files, removes or wipes an app, force-stops an app, reboots
  /// the phone, or changes a system setting. Such a command never
  /// runs without the user saying yes first.
  ///
  /// The `rm` / `reboot` patterns match the word as a command (at
  /// the start, after a separator, or after sudo) — not as an
  /// argument: `echo rm` is harmless and does not ask. The `pm` /
  /// `am` / `settings` patterns need their destructive verb, so
  /// read-only forms (`pm list`, `settings list`) never ask.
  static final _destructiveShellPatterns = <RegExp>[
    RegExp(r'(^|[;&|]\s*)(sudo\s+)?rm\b'),
    RegExp(r'\bpm\s+uninstall\b'),
    RegExp(r'\bpm\s+clear\b'),
    RegExp(r'\bam\s+force-stop\b'),
    RegExp(r'(^|[;&|]\s*)(sudo\s+)?reboot\b'),
    RegExp(r'\bsettings\s+(put|delete)\b'),
  ];

  /// True when [command] is destructive (see above).
  static bool isDestructiveShellCommand(String command) =>
      _destructiveShellPatterns.any((p) => p.hasMatch(command));
}
