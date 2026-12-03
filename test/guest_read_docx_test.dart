import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_plan.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/guest_docx.dart';
import 'package:privatelm/services/hive_service.dart';

/// guestRead on a .docx must return the document's real text, never
/// the raw ZIP bytes — live proof 2026-12-02: guestRead returned
/// "[Content_Types].xml" + binary garbage, the agent could not use
/// it, and the step was still marked "done". The byte path
/// (agentGuestReadBytes → GuestDocx.extractText) replaces it, and a
/// document with no readable text fails the read instead of
/// succeeding with garbage.
/// Mimics android.util.Base64.encodeToString(bytes, Base64.DEFAULT):
/// a newline every 76 characters plus a trailing newline.
String _androidDefaultBase64(List<int> bytes) {
  final flat = base64Encode(bytes);
  final out = StringBuffer();
  for (var i = 0; i < flat.length; i += 76) {
    final end = (i + 76 < flat.length) ? i + 76 : flat.length;
    out.write(flat.substring(i, end));
    out.write('\n');
  }
  return out.toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  late Directory dir;
  late AgentService agent;
  final calls = <String>[];

  final docxBytes = GuestDocx.buildDocxBytes(
    title: 'AI Report',
    paragraphs: ['First paragraph', 'Second paragraph'],
  );
  final garbageBytes = Uint8List.fromList(
      utf8.encode('this is not a zip archive at all'));

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('guest_read_docx_test');
    Hive.init(dir.path);
    final hive = await HiveService().init();
    Get.put(hive);
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'agentGuestSetupStatus':
          return {'state': 'ready', 'packagesInstalled': true};
        case 'agentGuestRead':
          return '# Notes\n- apples\n- bread\n';
        case 'agentGuestReadBytes':
          final path = '${(call.arguments as Map)['path'] ?? ''}';
          if (path.endsWith('garbage.docx')) {
            return base64Encode(garbageBytes);
          }
          if (path.endsWith('wrapped.docx')) {
            // Exactly what Android's Base64.DEFAULT produces: a '\n'
            // every 76 chars plus a trailing newline. Live proof
            // 2026-12-03: the real phone returns this, and Dart's
            // base64Decode throws on the newlines.
            return _androidDefaultBase64(docxBytes);
          }
          return base64Encode(docxBytes);
        default:
          return null;
      }
    });
    agent = AgentService();
    await agent.refreshGuestSetup();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, null);
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
  });

  test('a .docx reads back as its extracted text, not ZIP bytes',
      () async {
    final text = await agent.guestRead('report.docx');
    expect(text, 'AI Report\nFirst paragraph\nSecond paragraph');
    expect(text, isNot(contains('[Content_Types]')));
    // The byte path ran; the text path did not.
    expect(calls, contains('agentGuestReadBytes'));
    expect(calls, isNot(contains('agentGuestRead')));
  });

  test('the .docx extension check is case-insensitive', () async {
    final text = await agent.guestRead('REPORT.DOCX');
    expect(text, contains('AI Report'));
    expect(calls, contains('agentGuestReadBytes'));
  });

  test('a .docx with no readable text fails the read instead of '
      'succeeding with garbage', () async {
    final result = await agent.guestRead('garbage.docx');
    expect(result, startsWith('guestRead failed:'));
    expect(result, contains('no readable text'));
    // looksFailed must catch it: the step is failed, never "done".
    expect(AgentPlan.looksFailed(result), isTrue);
  });

  test('a .docx returned as Android-DEFAULT wrapped base64 still reads',
      () async {
    final text = await agent.guestRead('wrapped.docx');
    expect(text, 'AI Report\nFirst paragraph\nSecond paragraph');
    expect(text, isNot(contains('guestRead failed')));
  });

  test('a plain text file still uses the text path unchanged',
      () async {
    final text = await agent.guestRead('notes.md');
    expect(text, '# Notes\n- apples\n- bread\n');
    expect(calls, contains('agentGuestRead'));
    expect(calls, isNot(contains('agentGuestReadBytes')));
  });
}
