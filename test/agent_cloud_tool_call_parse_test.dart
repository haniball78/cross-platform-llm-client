import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/agent_service.dart';

void main() {
  group('cloud tool_call name/arguments normalization', () {
    test('promotes name to tool and strips local. prefix', () {
      final out = AgentService.normalizeToolCall({
        'name': 'local.dumpScreen',
        'arguments': {'action': 'dumpScreen'},
      });
      expect(out['tool'], 'dumpScreen');
      expect(out['action'], 'dumpScreen');
      expect(out.containsKey('name'), isFalse);
      expect(out.containsKey('arguments'), isFalse);
    });

    test('keeps non-local name and promotes it', () {
      final out = AgentService.normalizeToolCall({
        'name': 'now',
        'arguments': <String, dynamic>{},
      });
      expect(out['tool'], 'now');
    });
  });
}
