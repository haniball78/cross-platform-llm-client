import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/tool_availability.dart';
import 'package:privatelm/utils/file_marker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  group('AgentService guestShare', () {
    late AgentService service;

    setUp(() {
      service = AgentService();
      service.guestSetupState.value = 'ready';
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, null);
    });

    test('shares a text file: marker carries name, size, path, preview',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        switch (call.method) {
          case 'agentGuestShare':
            return {
              'name': 'notes.md',
              'phonePath':
                  '/storage/emulated/0/Download/PrivateLM/notes.md',
              'size': 480,
              'uri': 'content://media/external/downloads/123',
            };
          case 'agentGuestRead':
            return 'Hello world\nsecond line';
          default:
            return null;
        }
      });
      final result = await service.executeTool(
        {'tool': 'guestShare', 'path': 'notes.md'},
        availability: const ToolAvailability(guestReady: true),
      );
      expect(result, contains('Shared notes.md (480 B)'));
      expect(result,
          contains('/storage/emulated/0/Download/PrivateLM/notes.md'));
      final files = parseFileMarkers(result);
      expect(files.length, 1);
      expect(files.single.name, 'notes.md');
      expect(files.single.size, 480);
      expect(files.single.uri, 'content://media/external/downloads/123');
      expect(files.single.preview, 'Hello world second line');
    });

    test('a binary file gets a marker but no preview', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        if (call.method == 'agentGuestShare') {
          return {
            'name': 'report.docx',
            'phonePath':
                '/storage/emulated/0/Download/PrivateLM/report.docx',
            'size': 1234,
            'uri': '',
          };
        }
        return null;
      });
      final share = await service.executeTool(
        {'tool': 'guestShare', 'path': 'report.docx'},
        availability: const ToolAvailability(guestReady: true),
      );
      expect(share, contains('Shared report.docx'));
      final files = parseFileMarkers(share);
      expect(files.length, 1);
      expect(files.single.name, 'report.docx');
      expect(files.single.preview, '');
    });

    test('a missing guest file reports the native error, no marker',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        if (call.method == 'agentGuestShare') {
          return {'error': 'guestShare failed: not found (nope.md)'};
        }
        return null;
      });
      final result = await service.executeTool(
        {'tool': 'guestShare', 'path': 'nope.md'},
        availability: const ToolAvailability(guestReady: true),
      );
      expect(result, 'guestShare failed: not found (nope.md)');
      expect(parseFileMarkers(result), isEmpty);
    });

    test('an escaping path is rejected before any channel call', () async {
      var called = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        called = true;
        return null;
      });
      // From /home/agent this climbs above the guest root.
      final result = await service.executeTool(
        {'tool': 'guestShare', 'path': '../../../etc/passwd'},
        availability: const ToolAvailability(guestReady: true),
      );
      expect(result, contains('escapes the guest'));
      expect(called, isFalse);
    });
  });

  group('AgentService guestWriteDocx', () {
    late AgentService service;
    late List<int> sentBytes;

    setUp(() {
      service = AgentService();
      service.guestSetupState.value = 'ready';
      sentBytes = [];
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, null);
    });

    Future<void> mockWriteBytes() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(agentChannel, (call) async {
        if (call.method == 'agentGuestWriteBytes') {
          sentBytes = base64Decode(call.arguments['contentBase64'] as String);
          return 'wrote ${sentBytes.length} bytes to ${call.arguments['path']}';
        }
        return null;
      });
    }

    test('writes a valid docx through the native byte writer', () async {
      await mockWriteBytes();
      final result = await service.executeTool(
        {
          'tool': 'guestWriteDocx',
          'path': 'report.docx',
          'title': 'My Report',
          'paragraphs': ['First para', 'Second para'],
        },
        availability: const ToolAvailability(guestReady: true),
      );
      expect(result, startsWith('wrote '));
      expect(result, contains('report.docx'));
      final archive = ZipDecoder().decodeBytes(sentBytes);
      final names = archive.files.map((f) => f.name).toList();
      expect(names, contains('word/document.xml'));
      final doc = archive.files
          .firstWhere((f) => f.name == 'word/document.xml');
      final xml = utf8.decode(doc.content as List<int>);
      expect(xml, contains('My Report'));
      expect(xml, contains('First para'));
    });

    test('a path without .docx is rejected', () async {
      await mockWriteBytes();
      final result = await service.executeTool(
        {
          'tool': 'guestWriteDocx',
          'path': 'report.txt',
          'title': 'T',
          'paragraphs': ['a'],
        },
        availability: const ToolAvailability(guestReady: true),
      );
      expect(result, contains('must end with .docx'));
      expect(sentBytes, isEmpty);
    });

    test('empty title and paragraphs are rejected', () async {
      await mockWriteBytes();
      final result = await service.executeTool(
        {
          'tool': 'guestWriteDocx',
          'path': 'report.docx',
          'title': '',
          'paragraphs': [],
        },
        availability: const ToolAvailability(guestReady: true),
      );
      expect(result, contains('title or paragraphs are required'));
      expect(sentBytes, isEmpty);
    });

    test('a write outside the allowed roots is rejected', () async {
      await mockWriteBytes();
      final result = await service.executeTool(
        {
          'tool': 'guestWriteDocx',
          'path': '/etc/report.docx',
          'title': 'T',
          'paragraphs': ['a'],
        },
        availability: const ToolAvailability(guestReady: true),
      );
      expect(result, contains('only allowed under'));
      expect(sentBytes, isEmpty);
    });
  });
}
