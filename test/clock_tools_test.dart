import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/models/bot.dart';
import 'package:privatelm/models/tool_bundle.dart';
import 'package:privatelm/services/clock_tools.dart';
import 'package:privatelm/services/tool_availability.dart';
import 'package:privatelm/services/tool_registry.dart';

/// The `now` tool (live proof 2026-12-07): asked "what is the current
/// time on the phone?", the agent emitted a malformed tap, then tapped
/// (10, 0) and answered "10:30.0" — wrong, and no clock was ever read.
/// A read-only clock tool exists now, wired into the registry, the
/// availability list, both bots that act on the phone, and the Phone
/// Control tool bundle.
void main() {
  // Monday 7 December 2026, 01:35:12 local time.
  final fixed = DateTime(2026, 12, 7, 1, 35, 12);

  group('ClockTools format', () {
    test('iso8601 pins the wall time with its offset', () {
      expect(
        ClockTools.iso8601(fixed),
        '2026-12-07T01:35:12${ClockTools.offset(fixed)}',
      );
      expect(
        ClockTools.offset(fixed),
        matches(RegExp(r'^[+-]\d{2}:\d{2}$')),
      );
    });

    test('human names the weekday', () {
      expect(
        ClockTools.human(fixed),
        'Monday, 7 December 2026, 01:35:12',
      );
    });

    test('nowReport names the time once, in both forms', () {
      final report = ClockTools.nowReport(at: fixed);
      expect(report, startsWith('Current phone time: 2026-12-07T01:35:12'));
      expect(report, contains('Monday, 7 December 2026, 01:35:12'));
      expect(report, contains('timezone '));
    });

    test('nowReport() is the live clock', () {
      final report = ClockTools.nowReport();
      final match = RegExp(
        r'(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2})',
      ).firstMatch(report);
      expect(match, isNotNull);
      final reported = DateTime.parse(match!.group(1)!);
      expect(
        DateTime.now().difference(reported).abs(),
        lessThan(const Duration(seconds: 120)),
      );
    });
  });

  group('now is wired everywhere the model can reach it', () {
    test('the registry defines now as always usable', () {
      final def = ToolRegistry.all.firstWhere((d) => d.name == 'now');
      expect(def.need, ToolNeed.always);
      expect(jsonDecode(def.example), {'tool': 'now'});
    });

    test('availability lists now right after listTools', () {
      final names = ToolAvailability.all().toolNames;
      expect(names.first, 'listTools');
      expect(names, contains('now'));
    });

    test('General Bot allows now (every tool)', () {
      expect(Bot.generalBot.allowsTool('now'), isTrue);
      expect(
        Bot.generalBot.allowedFrom(['listTools', 'now', 'tap']),
        contains('now'),
      );
    });

    test('Phone Bot allows now', () {
      expect(Bot.byId(Bot.phoneBotId).allowsTool('now'), isTrue);
    });

    test('Phone Control tool bundle carries now', () {
      final toolBundle = ToolBundle.builtIns.firstWhere(
        (s) => s.name == 'Phone Control',
      );
      expect(toolBundle.allowsTool('now'), isTrue);
    });
  });
}
