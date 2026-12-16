import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/models/chat_session.dart';
import 'package:privatelm/services/cli_tools.dart';

void main() {
  group('direct opencode session continuity', () {
    test('command continues the stored session', () {
      final cmd = CliTools.buildOpencodeCommand('hi', 'k',
          sessionId: 'ses_abc123');
      expect(cmd, contains("--session 'ses_abc123'"));
      expect(cmd, contains('run '));
    });

    test('no session id means a fresh session', () {
      final cmd = CliTools.buildOpencodeCommand('hi', 'k');
      expect(cmd, isNot(contains('--session')));
      final blank = CliTools.buildOpencodeCommand('hi', 'k', sessionId: '  ');
      expect(blank, isNot(contains('--session')));
    });

    test('session id is harvested from json events', () {
      const raw = '{"type":"step_start","sessionID":"ses_xyz",'
          '"part":{"type":"step-start"}}\n'
          '{"type":"text","sessionID":"ses_xyz",'
          '"part":{"type":"text","text":"4"}}';
      expect(CliTools.parseOpencodeSessionId(raw), 'ses_xyz');
    });

    test('session id inside part is found; absent reads null', () {
      const raw = '{"type":"text","part":{"sessionID":"ses_p1",'
          '"type":"text","text":"hi"}}';
      expect(CliTools.parseOpencodeSessionId(raw), 'ses_p1');
      expect(CliTools.parseOpencodeSessionId('plain text'), isNull);
      expect(CliTools.parseOpencodeSessionId(''), isNull);
    });
  });

  group('chat session mode persistence', () {
    test('opencode mode and session round-trip', () {
      final s = ChatSession(
        id: '1',
        chatMode: 'opencode',
        opencodeSessionId: 'ses_1',
      );
      final back = ChatSession.fromMap(s.toMap());
      expect(back.chatMode, 'opencode');
      expect(back.opencodeSessionId, 'ses_1');
    });

    test('older sessions read as bot mode with no session', () {
      final back = ChatSession.fromMap({'id': '2', 'title': 'Old'});
      expect(back.chatMode, isNull);
      expect(back.opencodeSessionId, isNull);
    });

    test('copyWith keeps mode unless changed', () {
      final s = ChatSession(id: '3', chatMode: 'opencode');
      expect(s.copyWith(title: 'x').chatMode, 'opencode');
      expect(s.copyWith(chatMode: 'bot').chatMode, 'bot');
    });
  });

  group('direct reply cleanliness', () {
    test('clean output carries words, never ids', () {
      const raw = '{"type":"step_start","sessionID":"ses_secret",'
          '"part":{"id":"prt_1","type":"step-start"}}\n'
          '{"type":"text","sessionID":"ses_secret",'
          '"part":{"id":"prt_2","type":"text","text":"Done: 4"}}';
      final clean = CliTools.cleanCliOutput(raw);
      expect(clean, contains('Done: 4'));
      expect(clean, isNot(contains('ses_secret')));
      expect(clean, isNot(contains('prt_')));
    });
  });
}
