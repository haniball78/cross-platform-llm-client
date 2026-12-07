/// The read-only clock behind the `now` tool.
///
/// 2026-12-07 device test: asked "what is the current time on the
/// phone?", the agent guessed `tap` coordinates, tapped the clock
/// area, and answered with an invented time — no clock tool existed,
/// and `date` is not on the wirelessShell allow-list. This tool
/// answers from the phone's own clock: no channel call, no shell, no
/// side effect, no approval.
///
/// Pure Dart — no Flutter, no GetX — so the format is unit-testable
/// on its own and the same value is produced under test and on the
/// device.
library;

/// Formats the current time for the `now` tool: ISO 8601 with the
/// local offset, a human line, and the time zone.
class ClockTools {
  static const List<String> _weekdays = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  static const List<String> _months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  /// The tool result: `Current phone time: <ISO 8601> (<human>,
  /// timezone <offset>)`. [at] defaults to now; a test passes a fixed
  /// time to pin the format.
  static String nowReport({DateTime? at}) {
    final local = at ?? DateTime.now();
    return 'Current phone time: ${iso8601(local)} '
        '(${human(local)}, timezone ${offset(local)})';
  }

  /// `2026-12-07T01:35:12+03:00` — wall-clock time with its offset.
  static String iso8601(DateTime at) =>
      '${_date(at)}T${_clock(at)}${offset(at)}';

  /// `Monday, 7 December 2026, 01:35:12`.
  static String human(DateTime at) =>
      '${_weekdays[at.weekday - 1]}, ${at.day} '
      '${_months[at.month - 1]} ${at.year}, ${_clock(at)}';

  /// `+03:00` — the ISO 8601 form of the local offset.
  static String offset(DateTime at) {
    final totalMinutes = at.timeZoneOffset.inMinutes;
    final sign = totalMinutes < 0 ? '-' : '+';
    final absolute = totalMinutes.abs();
    final hours = (absolute ~/ 60).toString().padLeft(2, '0');
    final minutes = (absolute % 60).toString().padLeft(2, '0');
    return '$sign$hours:$minutes';
  }

  static String _date(DateTime at) =>
      '${at.year.toString().padLeft(4, '0')}-'
      '${at.month.toString().padLeft(2, '0')}-'
      '${at.day.toString().padLeft(2, '0')}';

  static String _clock(DateTime at) =>
      '${at.hour.toString().padLeft(2, '0')}:'
      '${at.minute.toString().padLeft(2, '0')}:'
      '${at.second.toString().padLeft(2, '0')}';
}
