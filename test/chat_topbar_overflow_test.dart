import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final chat = File('lib/views/chat_view.dart').readAsStringSync();
  final bubble = File(
          'android/app/src/main/kotlin/com/orailnoor/privatelm/BubbleService.kt')
      .readAsStringSync();

  test('chat top bar keeps only new-chat + overflow actions', () {
    final actions = chat.substring(
        chat.indexOf('      actions: ['), chat.indexOf('_showChatOverflow'));
    expect(actions, contains('Icons.edit_square'));
    expect(actions, contains('Icons.more_vert_rounded'));
    expect(actions, isNot(contains('Icons.folder_outlined')));
    expect(actions, isNot(contains('Icons.ios_share_rounded')));
  });

  test('overflow sheet keeps every moved action reachable', () {
    for (final s in [
      'ابحث في المحادثة',
      'تصدير المحادثة',
      "'ui_files'.loc",
      "'ui_agent_activity'.loc",
      'السياق والموديل',
      '_showExportSheet(context)',
      '_showFilesSheet(context)',
      'showAgentInspector(context)',
      '_showModelSheet(context)',
    ]) {
      expect(chat, contains(s), reason: s);
    }
  });

  test('bubble snaps to edge with smooth press/expand motion', () {
    expect(bubble, contains('snapToEdge()'));
    expect(bubble, contains('DecelerateInterpolator'));
    expect(bubble, contains('GradientDrawable.Orientation.TL_BR'));
  });
}
