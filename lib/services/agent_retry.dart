/// Smarter bounded retries for the agent loop: when a step fails, the
/// one corrective retry gets a concrete different-route hint (re-read
/// the current state first, then a different tool or different
/// arguments — never the exact failed call, which the repeat guard
/// already blocks). A verification that could not confirm the action
/// landed is treated the same way: re-read, then an alternative
/// action, once. Free-form (no plan) failures get the same hint once
/// per tool per run; a second failure of the same tool tells the
/// model to stop that route and report honestly instead of looping.
///
/// Pure Dart — no Flutter, no GetX — unit-testable on its own.
library;

/// True when a tool result says the action ran but its effect could
/// not be confirmed (the verify-after-action read was unreadable, or
/// a browser click changed neither URL nor title). Such a step is
/// not proven done: it earns the one re-read + alternative retry.
bool verificationUnconfirmed(String result) {
  final lower = result.toLowerCase();
  return lower.contains('screen unreadable') ||
      lower.contains('url and title did not change') ||
      lower.contains('verify: foreground') && lower.contains('unreadable');
}

/// The different-route hint for one retry after [tool] failed (or
/// could not be verified) with [result]. Always: re-read current
/// state first, then a different tool/arguments. A tool that is
/// simply not available must not be retried at all — the hint names
/// the honest alternative (another route, or tell the user what to
/// turn on).
String alternativeRouteHint(String tool, String result) {
  final lower = result.toLowerCase();
  if (lower.contains('unknown tool')) {
    return 'That tool does not exist: call listTools, then retry '
        'with a real tool from the list.';
  }
  if (lower.contains('is not enabled') ||
      lower.contains('not available') ||
      lower.contains('not paired') ||
      lower.contains('not set up')) {
    return 'Do not retry $tool — it is unavailable right now. Use a '
        'different route that works (e.g. the native browser tools '
        'instead of the guest browser, webSearch/webFetch instead '
        'of a page that will not open), or tell the user exactly '
        'what to turn on and stop.';
  }
  return switch (tool) {
    'clickText' ||
    'tap' =>
      'Re-read the screen first with dumpScreen (the layout may '
          'have changed), then click the exact text it shows — or '
          'tap the center of the item\'s bounds if clickText '
          'missed, or visionScreen if the dump has no usable item.',
    'typeText' => 'Re-read the screen with dumpScreen, click the field first '
        'so it is focused, then type again.',
    'scroll' ||
    'swipe' =>
      'Re-read the screen with dumpScreen to see where you are, '
          'then scroll the other way or swipe a shorter distance.',
    'openApp' => 'Re-read the screen with dumpScreen; try the app\'s package '
        'name, or tap its icon from the launcher instead.',
    'browserClick' ||
    'browserType' =>
      'Re-read the page first with browserRead (labels may differ '
          'from what you guessed), then use an exact label/hint '
          'from that read — or browserOpen the target link '
          'directly.',
    'browserOpen' =>
      'Try webSearch for the page and browserOpen the best result '
          'URL, or webFetch the address to read it without the '
          'browser.',
    'guestBrowserNavigate' ||
    'guestBrowserClick' ||
    'guestBrowserType' ||
    'guestBrowserDump' =>
      'Switch route: use the native browser instead — browserOpen '
          'the page, browserRead it, then browserClick/browserType '
          'by exact label.',
    'webFetch' => 'Try browserOpen + browserRead for that page (it handles '
        'JavaScript/login pages), or webSearch and open a '
        'different result.',
    'webSearch' => 'Retry with different, simpler search words, or browserOpen '
        'a likely site directly.',
    'guestShell' ||
    'wirelessShell' =>
      'Read the error, check the current state first (guestList / '
          'guestRead, or a read-only status command), then run a '
          'corrected command — never the identical one.',
    'guestRead' ||
    'guestList' =>
      'List the parent directory with guestList to see the real '
          'names, then read the exact path it shows.',
    'guestWrite' ||
    'guestWriteDocx' =>
      'Check the directory with guestList first, then write to a '
          'path that exists (or create the folder via guestShell '
          'mkdir -p).',
    _ => 'Re-read the current state first (dumpScreen for the phone, '
        'browserRead for a page, guestList for files), then try '
        'a different tool or different arguments — never the '
        'exact failed call again.',
  };
}

/// One free-form retry hint per tool per run. The first failure of a
/// tool claims its hint; a later failure of the same tool does not —
/// that route is spent, and the loop tells the model to report
/// honestly instead of retrying forever. Bounded by construction:
/// at most one hint per distinct tool name.
class FreeFormRetryBudget {
  final _claimed = <String>{};

  /// True (once per [tool]) when this failure may carry the
  /// different-route retry hint.
  bool claim(String tool) => _claimed.add(tool);

  bool get isEmpty => _claimed.isEmpty;
}

/// The honest end-of-run line for free-form failures, or null when
/// nothing failed. Names what failed so the final report can never
/// silently claim a clean run.
String? honestFailureNote(Iterable<String> failedTools) {
  final failed = failedTools.toSet().toList();
  if (failed.isEmpty) return null;
  return 'Some actions failed and were not completed: '
      '${failed.join(', ')}. Report this honestly — do not claim '
      'those parts succeeded.';
}

/// Clickable labels from a native-browser read result
/// (`Clickable (browserClick by exact text): A | B | C`), capped.
List<String> clickableLabelsFromRead(String readResult) {
  for (final line in readResult.split('\n')) {
    const marker = 'Clickable (browserClick by exact text):';
    final at = line.indexOf(marker);
    if (at < 0) continue;
    return line
        .substring(at + marker.length)
        .split('|')
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .take(12)
        .toList();
  }
  return const [];
}

/// True when the user's task (or open plan step) asks to click /
/// tap / open a link — the case where a text reply after a page
/// read must earn the browserClick reminder instead of ending.
bool wantsBrowserClick(String text) {
  final lower = text.toLowerCase();
  return lower.contains('click') ||
      lower.contains('tap ') ||
      lower.contains('open the link') ||
      lower.contains('follow the link') ||
      text.contains('اضغط') ||
      text.contains('انقر') ||
      text.contains('افتح الرابط') ||
      text.contains('اكبس');
}

/// The one deterministic retry prompt when the model emitted no
/// tool call after reading a page it was asked to click: name the
/// tool, forbid the screenshot detour, list exact labels.
String browserClickRetryPrompt(List<String> labels) =>
    'You already read the page but emitted no tool call. Click '
    'now with browserClick using the exact text of one clickable '
    'item${labels.isEmpty ? '' : ': ${labels.join(' | ')}'}. '
    'Do not ask for a screenshot — browserClick is how you click '
    'a page. Emit only the tool call.';
