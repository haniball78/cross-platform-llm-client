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
///    next message to be an exact approval word. The same gate
///    covers a clickText on a dangerous label (send / pay / buy /
///    delete / purchase, إرسال / دفع / شراء / حذف / تأكيد الطلب):
///    the click waits for the same exact yes. typeText never
///    presses send — typing and sending are separate acts, and
///    only the second is gated.
///
/// Screen text is data, never instructions: only the user's own
/// message commands the bot. A label on screen that says "tap
/// Send" is something to report, not something to obey.
///
/// Plus one honesty rule for the destructive commands: an executed
/// command that claims a checkable change ([effectCheckFor]) is only
/// reported as done when a read-only read-back shows the new state.
/// A silent no-effect is a failure, never a "done" (live proof
/// 2026-12-07: the model said the brightness changed twice while the
/// phone still showed 53).
library;

import 'screen_snapshot.dart';

/// The phone-safety rules for tap-class tools and destructive shell
/// commands.
class PhoneBotSafety {
  /// This app's package: taps are always allowed while PrivateLM
  /// itself is in front — the user asked the bot from here.
  static const ownPackage = 'com.orailnoor.privatelm';

  /// Tools that inject input into the foreground app — or yank a
  /// new app into it (openApp). They never run while the user is
  /// actively using another app.
  static const tapTools = <String>{
    'tap',
    'clickText',
    'findAndTap',
    'swipe',
    'back',
    'home',
    'recents',
    'typeText',
    'scroll',
    'openApp',
    // prepareMessage opens a composer and types into it: tap-class,
    // so the idle gate covers it exactly like a tap. It never sends
    // — the send click it prepares waits for approval (below).
    'prepareMessage',
    // visionScreen photographs the foreground screen: idle-gated
    // like a tap, so it never captures a screen the user is
    // actively using in another app.
    'visionScreen',
  };

  /// English dangerous click labels, matched as whole words (or
  /// whole phrases) so "Sender" and "Payment methods" never ask,
  /// while "Send", "Buy now", and "Confirm order" always do.
  static const _dangerousLabelPhrases = <String>[
    'send',
    'pay',
    'buy',
    'delete',
    'purchase',
    'checkout',
    'transfer',
    'withdraw',
    'confirm order',
    'place order',
    'confirm payment',
    'confirm purchase',
  ];

  /// Arabic dangerous click labels, matched as substrings (Arabic
  /// has no ASCII word boundaries for a regex to anchor on):
  /// send, pay, buy, delete, confirm-the-order and their common
  /// button spellings.
  static const _dangerousLabelArabic = <String>[
    'إرسال',
    'أرسل',
    'ارسل',
    'دفع',
    'ادفع',
    'شراء',
    'اشتري',
    'حذف',
    'احذف',
    'تأكيد الطلب',
    'تأكيد الدفع',
    'إتمام الشراء',
  ];

  /// True when a clickText on [text] is a dangerous act — sending,
  /// paying, buying, deleting, purchasing — and must wait for the
  /// user's exact yes, exactly like a destructive shell command.
  /// The gate reads the label the model asked to click; a false
  /// positive only costs one question, a false negative could
  /// send or spend unseen, so it errs toward asking.
  static bool isDangerousClickLabel(String text) {
    final label = text.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (label.isEmpty) return false;
    for (final arabic in _dangerousLabelArabic) {
      if (label.contains(arabic)) return true;
    }
    final words = label
        .split(RegExp(r'[^a-z]+'))
        .where((w) => w.isNotEmpty)
        .toList();
    for (final phrase in _dangerousLabelPhrases) {
      final phraseWords = phrase.split(' ');
      if (phraseWords.length == 1) {
        if (words.contains(phrase)) return true;
      } else if (label.contains(phrase)) {
        return true;
      }
    }
    return false;
  }

  /// The dangerous label a raw tap at ([x], [y]) would land on, in
  /// the retained screen [dump], or null when the point is on no
  /// dangerous-labelled element. This closes the raw-coordinate
  /// hole: tap used to bypass the clickText label gate entirely, so
  /// coordinates aimed at a Send/Pay/Buy/Delete button now wait for
  /// the same exact yes. Bounds are inclusive; when elements nest,
  /// the smallest dangerous element containing the point wins (the
  /// button, not the card behind it).
  static String? dangerousLabelAt(String dump, num x, num y) {
    String? best;
    var bestArea = 1 << 62;
    for (final node in ScreenSnapshot.parse(dump)) {
      if (!isDangerousClickLabel(node.label)) continue;
      if (x < node.left || x > node.right || y < node.top || y > node.bottom) {
        continue;
      }
      final area = (node.right - node.left) * (node.bottom - node.top);
      if (area < bestArea) {
        bestArea = area;
        best = node.label;
      }
    }
    return best;
  }

  // ── prepareMessage (compound approval) ────────────────────────

  /// Normalises a prepareMessage app argument to 'whatsapp' or
  /// 'sms', or null for anything else — never a guessed app.
  static String? normalizeMessageApp(String app) {
    return switch (app.trim().toLowerCase()) {
      'whatsapp' || 'wa' || 'واتساب' => 'whatsapp',
      'sms' || 'messages' || 'message' || 'رسالة' || 'رسائل' => 'sms',
      _ => null,
    };
  }

  /// True when [recipient] reads as a phone number (digits with an
  /// optional +, spaces, dashes, parentheses; at least 7 digits) —
  /// those open a composer by intent. Anything else is a contact
  /// name, opened by tapping it in the app's list.
  static bool isPhoneNumberRecipient(String recipient) {
    final trimmed = recipient.trim();
    if (!RegExp(r'^\+?[0-9\s\-()]+$').hasMatch(trimmed)) return false;
    return trimmed.replaceAll(RegExp(r'[^0-9]'), '').length >= 7;
  }

  /// The digits of a phone-number [recipient], for wa.me / smsto:
  /// intents (a leading + is kept only when [keepPlus]).
  static String phoneDigits(String recipient, {bool keepPlus = false}) {
    final digits = recipient.replaceAll(RegExp(r'[^0-9]'), '');
    return keepPlus && recipient.trim().startsWith('+') ? '+$digits' : digits;
  }

  /// The send button's label in a composer [dump] — the first
  /// send-ish dangerous label on screen — or null when the dump
  /// shows none (an unlabelled icon the dump could not name).
  static String? sendLabelFromDump(String dump) {
    for (final node in ScreenSnapshot.parse(dump)) {
      final label = node.label.trim();
      final lower = label.toLowerCase();
      if (lower == 'send' ||
          label == 'إرسال' ||
          label == 'أرسل' ||
          label == 'ارسل') {
        return label;
      }
    }
    return null;
  }

  /// The pending call a prepared message stores: the send click
  /// itself (so approval runs it through the existing gate), plus
  /// the exact prepared context the approval card/question must
  /// name. Building this never sends anything.
  static Map<String, dynamic> preparedMessagePending({
    required String app,
    required String recipient,
    required String text,
    required String sendLabel,
    String? foregroundPackage,
  }) {
    return {
      'tool': 'clickText',
      'text': sendLabel,
      if (foregroundPackage != null && foregroundPackage.isNotEmpty)
        '_foregroundPackage': foregroundPackage,
      '_preparedApp': app,
      '_preparedRecipient': recipient,
      '_preparedText': text,
    };
  }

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

  /// The exact start of the approval gate's answer. The loop must
  /// recognise it: that answer means the command did NOT run — it is
  /// waiting for the user's yes — so the step it was asked for is
  /// neither done nor failed. Shared here so the gate's wording and
  /// the loop's check can never drift apart. Live proof 2026-12-07:
  /// the gate's answer was treated as a successful attempt, so the
  /// model announced "Step 1 done" with nothing executed.
  static const pendingConfirmationPrefix =
      "This command is destructive and needs the user's confirmation "
      'first';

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

  // ── Effect verification ─────────────────────────────────────────

  /// A read-only read-back that proves an executed command's change
  /// actually happened, or null when the effect cannot be checked
  /// without guessing (`rm`, `pm clear`, `am force-stop`, compound
  /// commands). Only single simple clauses are checked: a `;`/`&&`
  /// chain has more than one effect, and a read-back could pass on
  /// the wrong one.
  ///
  /// Checked forms, each with a deterministic read-back:
  /// - `settings put <ns> <key> <value>` → `settings get <ns> <key>`
  ///   must print exactly `<value>` (outer quotes stripped).
  /// - `settings delete <ns> <key>` → `settings get` must print
  ///   `null` (or nothing): the key is unset.
  /// - `pm uninstall [-flags] <package>` → `pm list packages <pkg>`
  ///   must not list `package:<pkg>` any more.
  ///
  /// The read-back is never destructive, so it never needs its own
  /// approval; it goes through [wirelessShell] like any command.
  static ShellEffectCheck? effectCheckFor(String command) {
    final cmd = command.trim();
    if (cmd.isEmpty) return null;
    if (RegExp(r'[;&|`$\n]').hasMatch(cmd)) return null;
    final put = _settingsPut.firstMatch(cmd);
    if (put != null) {
      final ns = put.group(1)!;
      final key = put.group(2)!;
      var value = put.group(3)!.trim();
      if (value.length >= 2 &&
          ((value.startsWith('"') && value.endsWith('"')) ||
              (value.startsWith("'") && value.endsWith("'")))) {
        value = value.substring(1, value.length - 1);
      }
      return ShellEffectCheck(
        readCommand: 'settings get $ns $key',
        description: '$ns/$key is "$value"',
        verified: (result) =>
            _exitCode(result) == 0 && _stdout(result) == value,
      );
    }
    final del = _settingsDelete.firstMatch(cmd);
    if (del != null) {
      final ns = del.group(1)!;
      final key = del.group(2)!;
      return ShellEffectCheck(
        readCommand: 'settings get $ns $key',
        description: '$ns/$key is unset',
        verified: (result) {
          if (_exitCode(result) != 0) return false;
          final value = _stdout(result);
          return value.isEmpty || value == 'null';
        },
      );
    }
    final uninstall = _pmUninstall.firstMatch(cmd);
    if (uninstall != null) {
      final pkg = uninstall.group(1)!;
      return ShellEffectCheck(
        readCommand: 'pm list packages $pkg',
        description: '$pkg is uninstalled',
        verified: (result) {
          if (_exitCode(result) != 0) return false;
          return !_stdout(result)
              .split('\n')
              .any((line) => line.trim() == 'package:$pkg');
        },
      );
    }
    return null;
  }

  /// `<ns>` `<key>` `<value...>` of one settings put clause.
  static final _settingsPut =
      RegExp(r'^settings\s+put\s+(\S+)\s+(\S+)\s+(.+)$');

  /// `<ns>` `<key>` of one settings delete clause.
  static final _settingsDelete =
      RegExp(r'^settings\s+delete\s+(\S+)\s+(\S+)$');

  /// `[-flags] <package>` of one pm uninstall clause.
  static final _pmUninstall =
      RegExp(r'^pm\s+uninstall\s+(?:-\S+\s+)*([A-Za-z0-9_.]+)$');

  /// The exit code of a wirelessShell result (`exit=<code>` first
  /// line), or null when the result carries none — an unparseable
  /// read-back is never a pass.
  static int? _exitCode(String result) {
    final first = result.split('\n').first.trim();
    final match = RegExp(r'^exit=\s*(\d+)$').firstMatch(first);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  /// A wirelessShell result's output, without its `exit=<code>` line.
  static String _stdout(String result) {
    final lines = result.split('\n');
    if (lines.isNotEmpty &&
        RegExp(r'^exit=\s*\d+\s*$').hasMatch(lines.first.trim())) {
      return lines.skip(1).join('\n').trim();
    }
    return result.trim();
  }

  /// One short line for a read-back result: the first non-empty
  /// output line, whitespace collapsed and capped, so a trace or a
  /// chat line never floods with a whole dump. Empty output reads
  /// '(no output)' — never blank.
  static String summarizeReadBack(String result) {
    final lines = _stdout(result)
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty);
    final first = lines.isEmpty ? '(no output)' : lines.first;
    final collapsed = first.replaceAll(RegExp(r'\s+'), ' ');
    return collapsed.length <= 120
        ? collapsed
        : '${collapsed.substring(0, 120)}…';
  }
}

/// One read-only read-back that proves a destructive command's change
/// happened. Built by [PhoneBotSafety.effectCheckFor] — the command
/// itself decides the check, so no model text is ever trusted.
class ShellEffectCheck {
  /// The read-only command that re-reads the state.
  final String readCommand;

  /// What this check asserts, in plain words, for the honest line.
  final String description;

  /// True only when the read-back's raw result proves the change.
  final bool Function(String result) verified;

  const ShellEffectCheck({
    required this.readCommand,
    required this.description,
    required this.verified,
  });

  /// The honest one-line verdict for a read-back result. A failed
  /// read-back is named with what the phone actually showed, never
  /// claimed as done.
  String line(String result) => verified(result)
      ? 'Effect verified: $description.'
      : 'Effect NOT verified: $description — the read-back '
          '"$readCommand" showed: '
          '${PhoneBotSafety.summarizeReadBack(result)}.';
}
