import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/services/agent_service.dart';
import 'package:privatelm/services/guest_docx.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/inference_service.dart';

/// Scripted brain: returns the queued replies in order and records
/// every prompt it was asked, so the prompts the loop builds (the
/// missing-args retry) can be asserted on — not just the final answer.
class _ScriptedBrain extends InferenceService {
  _ScriptedBrain(this.replies);

  final List<String> replies;
  final prompts = <String>[];
  var _next = 0;

  @override
  Future<String> generate({
    required String prompt,
    String? systemPrompt,
    List<Map<String, String>>? conversationHistory,
    String source = 'chat',
    String? imagePath,
    String? audioPath,
    int? maxTokens,
    List<String> stopSequences = const [],
    void Function(String token)? onToken,
  }) async {
    prompts.add(prompt);
    if (_next >= replies.length) return 'Done.';
    return replies[_next++];
  }
}

/// The exact 04:39 raw reply from the live run (chat d498babf,
/// 2026-12-04): the LAST assistant message, stored raw as the chat
/// text — no final answer, run dead. `tool_call` as the tool-name
/// key, a `parameters` envelope, and content only: no `path` at all.
const _live0439Reply = '```json\n'
    '{\n'
    '  "tool_call": "guestWriteDocx",\n'
    '  "parameters": {\n'
    '    "content": "AI Report\\n\\nIntroduction to Artificial '
    'Intelligence: Defining AI and its scope.\\n\\nKey Pillars of AI: '
    'Machine Learning, Deep Learning, and Natural Language '
    'Processing.\\n\\nEthical Implications of AI: Bias, Job '
    'Displacement and Governance.\\n\\nFuture Trends in AI: Generative '
    'AI, Quantum Computing and AGI.\\n\\nConclusion: The transformative '
    'impact of AI on society and the path forward."\n'
    '  }\n'
    '}\n'
    '```';

/// The content string the 04:39 reply carries, as the model sent it
/// (real newlines): the paragraphs the executed call must write.
const _live0439Content = 'AI Report\n\n'
    'Introduction to Artificial Intelligence: Defining AI and its scope.\n\n'
    'Key Pillars of AI: Machine Learning, Deep Learning, and Natural '
    'Language Processing.\n\n'
    'Ethical Implications of AI: Bias, Job Displacement and Governance.\n\n'
    'Future Trends in AI: Generative AI, Quantum Computing and AGI.\n\n'
    'Conclusion: The transformative impact of AI on society and the path '
    'forward.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const agentChannel = MethodChannel('com.orailnoor.privatelm/agent');

  late Directory dir;
  late List<String> sharedPaths;
  late List<String> readPaths;
  late List<String> shellCommands;
  late List<String> writeBytesPaths;
  late List<String> writtenDocxXml;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('toolcall_shape_test');
    Hive.init(dir.path);
    final hive = await HiveService().init();
    Get.put(hive);
    sharedPaths = [];
    readPaths = [];
    shellCommands = [];
    writeBytesPaths = [];
    writtenDocxXml = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, (call) async {
      switch (call.method) {
        case 'agentGuestSetupStatus':
          return {'state': 'ready', 'packagesInstalled': true};
        case 'agentAccessibilityEnabled':
          return false;
        case 'agentWirelessStatus':
          return {
            'wirelessDebugging': false,
            'adbTcpPort': 0,
            'paired': false,
            'guid': '',
          };
        case 'agentGuestRead':
          readPaths.add('${(call.arguments as Map)['path'] ?? ''}');
          return 'AI Report outline: definition, pillars, ethics, trends.';
        case 'agentGuestReadBytes':
          // A .docx read goes through the byte path, not the text
          // path: return a real docx's base64, as the phone does.
          readPaths.add('${(call.arguments as Map)['path'] ?? ''}');
          return base64Encode(GuestDocx.buildDocxBytes(
            title: 'AI Report',
            paragraphs: [
              'Introduction to Artificial Intelligence.',
              'Key Pillars of AI.',
            ],
          ));
        case 'agentGuestShell':
          shellCommands.add('${(call.arguments as Map)['command'] ?? ''}');
          return 'exit=0\nok';
        case 'agentGuestShare':
          final path = '${(call.arguments as Map)['path'] ?? 'file'}';
          sharedPaths.add(path);
          final name = path.split('/').last;
          return {
            'name': name,
            'phonePath': '/storage/emulated/0/Download/PrivateLM/$name',
            'size': 18,
            'uri': 'content://media/$name',
          };
        case 'agentGuestWriteBytes':
          final args = call.arguments as Map;
          writeBytesPaths.add('${args['path'] ?? ''}');
          final bytes = base64Decode('${args['contentBase64'] ?? ''}');
          final archive = ZipDecoder().decodeBytes(bytes);
          final doc = archive.files
              .firstWhere((f) => f.name == 'word/document.xml');
          writtenDocxXml.add(utf8.decode(doc.content as List<int>));
          return 'Wrote ${args['path'] ?? ''}';
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(agentChannel, null);
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
  });

  Future<ToolLoopResult> runWith(List<String> replies, String request) async {
    final brain = _ScriptedBrain(replies);
    brain.isModelLoaded.value = true;
    Get.put<InferenceService>(brain);
    final agent = AgentService();
    final result = await agent.runToolLoop(
      history: const [
        {'role': 'user', 'content': 'request'},
      ],
      lastUserText: request,
      systemPrompt: 'sys',
    );
    _capturedPrompts = brain.prompts;
    return result;
  }

  group('AgentService.looksLikeToolCall — tool_call key (2026-12-04)', () {
    test('the exact 04:39 reply is detected as a tool call', () {
      expect(AgentService.looksLikeToolCall(_live0439Reply), isTrue);
    });

    test('tool_call key detected for other tools too', () {
      expect(
          AgentService.looksLikeToolCall(
              '{"tool_call": "guestShell", "command": "echo hi"}'),
          isTrue);
      expect(
          AgentService.looksLikeToolCall(
              '{"tool_call": "guestShare", "path": "notes.md"}'),
          isTrue);
    });

    test('toolNameFromRaw names the tool in a tool_call reply', () {
      expect(AgentService.toolNameFromRaw(_live0439Reply),
          'guestWriteDocx');
      expect(
          AgentService.toolNameFromRaw(
              '{"tool_call": "guestShell", "command": "echo hi"}'),
          'guestShell');
    });

    test('plain text still not detected (regression)', () {
      expect(AgentService.looksLikeToolCall('Just answer me.'), isFalse);
      expect(
          AgentService.looksLikeToolCall(
              'The tool_call feature is documented.'),
          isFalse);
    });
  });

  group('AgentService.normalizeToolCall — tool_call key', () {
    test('tool_call + parameters envelope normalizes to an '
        'executable call', () {
      final call = AgentService.normalizeToolCall({
        'tool_call': 'guestWriteDocx',
        'parameters': {'content': _live0439Content},
      });
      expect(call['tool'], 'guestWriteDocx');
      expect(call.containsKey('tool_call'), isFalse);
      expect(call.containsKey('parameters'), isFalse);
      expect(call['paragraphs'], [_live0439Content]);
    });

    test('tool_call + flat siblings normalizes', () {
      final shell = AgentService.normalizeToolCall(
          {'tool_call': 'guestShell', 'command': 'echo hi'});
      expect(shell, {'tool': 'guestShell', 'command': 'echo hi'});
      final share = AgentService.normalizeToolCall(
          {'tool_call': 'guestShare', 'path': 'notes.md'});
      expect(share['tool'], 'guestShare');
      expect(share['path'], 'notes.md');
      expect(AgentService.missingToolArgs(share), isNull);
    });

    test('envelope wins on conflict, unchanged rule (regression)', () {
      final call = AgentService.normalizeToolCall({
        'tool_call': 'guestShell',
        'command': 'echo top-level',
        'parameters': {'command': 'echo nested-wins'},
      });
      expect(call['command'], 'echo nested-wins');
    });

    test('an existing tool name wins over tool_call', () {
      final call = AgentService.normalizeToolCall({
        'tool': 'guestShare',
        'tool_call': 'guestShell',
        'path': 'notes.md',
      });
      expect(call['tool'], 'guestShare');
      expect(call.containsKey('tool_call'), isFalse);
    });

    test('strips a leading tool_ prefix (live proof 2026-12-08, t25)', () {
      expect(
        AgentService.normalizeToolCall({'tool': 'tool_dumpScreen'})['tool'],
        'dumpScreen',
      );
      // Combined with the local. prefix, both strips apply.
      expect(
        AgentService.normalizeToolCall({'tool': 'local.tool_tap'})['tool'],
        'tap',
      );
      // A bare tool_ (empty remainder) is left alone.
      expect(
        AgentService.normalizeToolCall({'tool': 'tool_'})['tool'],
        'tool_',
      );
      // An unprefixed name is untouched.
      expect(
        AgentService.normalizeToolCall({'tool': 'dumpScreen'})['tool'],
        'dumpScreen',
      );
    });
  });

  group('AgentService.fillMissingPathFromEditTarget', () {
    test('fills a missing path for guestWriteDocx', () {
      final call = <String, dynamic>{
        'tool': 'guestWriteDocx',
        'paragraphs': ['Report text.'],
      };
      expect(
          AgentService.fillMissingPathFromEditTarget(
              call, 'random_info.docx'),
          isTrue);
      expect(call['path'], 'random_info.docx');
      expect(AgentService.missingToolArgs(call), isNull);
    });

    test('fills a missing path for guestWrite', () {
      final call = <String, dynamic>{
        'tool': 'guestWrite',
        'content': 'hi',
      };
      expect(
          AgentService.fillMissingPathFromEditTarget(call, 'notes.md'),
          isTrue);
      expect(call['path'], 'notes.md');
    });

    test('fills a missing path for guestShare (fill, not rewrite)', () {
      // The share step targets the same single file as the write;
      // filling an ABSENT path cannot redirect a share the user
      // directed elsewhere, because there is no path to redirect.
      final call = <String, dynamic>{'tool': 'guestShare'};
      expect(
          AgentService.fillMissingPathFromEditTarget(
              call, 'random_info.docx'),
          isTrue);
      expect(call['path'], 'random_info.docx');
    });

    test('does NOT fill guestRead: a pathless read stays a retry', () {
      final call = <String, dynamic>{'tool': 'guestRead'};
      expect(
          AgentService.fillMissingPathFromEditTarget(
              call, 'random_info.docx'),
          isFalse);
      expect(call.containsKey('path'), isFalse);
    });

    test('does NOT fill other tools', () {
      final call = <String, dynamic>{
        'tool': 'guestShell',
        'command': 'echo hi',
      };
      expect(
          AgentService.fillMissingPathFromEditTarget(
              call, 'random_info.docx'),
          isFalse);
      expect(call.containsKey('path'), isFalse);
    });

    test('a present path is NEVER overwritten by the fill', () {
      for (final tool in ['guestWriteDocx', 'guestWrite', 'guestShare']) {
        final call = <String, dynamic>{'tool': tool, 'path': 'other.docx'};
        expect(
            AgentService.fillMissingPathFromEditTarget(
                call, 'random_info.docx'),
            isFalse,
            reason: tool);
        expect(call['path'], 'other.docx', reason: tool);
      }
    });

    test('an empty-string path counts as missing and is filled', () {
      final call = <String, dynamic>{
        'tool': 'guestWriteDocx',
        'path': '',
        'paragraphs': ['x'],
      };
      expect(
          AgentService.fillMissingPathFromEditTarget(
              call, 'random_info.docx'),
          isTrue);
      expect(call['path'], 'random_info.docx');
    });

    test('nothing is filled without a single-file edit target', () {
      final call = <String, dynamic>{
        'tool': 'guestWriteDocx',
        'paragraphs': ['x'],
      };
      expect(
          AgentService.fillMissingPathFromEditTarget(call, null), isFalse);
      expect(
          AgentService.fillMissingPathFromEditTarget(call, ''), isFalse);
      expect(call.containsKey('path'), isFalse);
    });

    test('an unnormalized tool_call map fills too', () {
      final call = <String, dynamic>{
        'tool_call': 'guestWriteDocx',
        'paragraphs': ['x'],
      };
      expect(
          AgentService.fillMissingPathFromEditTarget(
              call, 'random_info.docx'),
          isTrue);
      expect(call['path'], 'random_info.docx');
    });
  });

  group('end to end through runToolLoop — tool_call shape', () {
    test('ACCEPTANCE: the exact 04:39 reply executes and writes '
        'random_info.docx with the content as paragraphs', () async {
      const plan =
          '{"goal": "Turn random_info.docx into a 3-page report about '
          'Artificial Intelligence", "steps": [{"id": 1, "title": "Read '
          'random_info.docx", "doneWhen": "outline read", "toolHint": '
          '"guestRead"}, {"id": 2, "title": "Write the AI report into '
          'random_info.docx", "doneWhen": "report written", "toolHint": '
          '"guestWriteDocx"}]}';
      final result = await runWith(
        [
          plan,
          '{"tool":"guestRead","path":"random_info.docx"}',
          _live0439Reply,
          'Done — wrote the AI report into random_info.docx.',
        ],
        'Edit random_info.docx to turn it into a 3-page report about '
            'Artificial Intelligence',
      );
      expect(result.hitLimit, isFalse);
      expect(readPaths, ['/home/agent/random_info.docx']);
      expect(writeBytesPaths, ['/home/agent/random_info.docx']);
      expect(result.toolUses.join('\n'), contains('guestWriteDocx'));
      expect(result.finalText, contains('Done'));
      // The fill ran before validation: no missing-args retry was
      // ever sent for this run.
      expect(
          _capturedPrompts
              .any((p) => p.contains('missing required arguments')),
          isFalse);
      // The written docx carries the reply's content string as its
      // paragraphs — not the read outline, not an empty document.
      expect(writtenDocxXml, hasLength(1));
      expect(writtenDocxXml.single,
          contains('Introduction to Artificial Intelligence'));
      expect(
          writtenDocxXml.single, contains('Key Pillars of AI'));
      expect(writtenDocxXml.single, contains('Future Trends in AI'));
      expect(writtenDocxXml.single,
          contains('Conclusion: The transformative impact'));
    });

    test('tool_call guestShell runs with flat siblings', () async {
      final result = await runWith(
        [
          '{"tool_call": "guestShell", "command": "echo hi"}',
          'Done — ran the shell.',
        ],
        'Run echo hi',
      );
      expect(shellCommands, ['echo hi']);
      expect(result.toolUses.join('\n'), contains('guestShell'));
      expect(result.finalText, contains('Done'));
    });

    test('tool_call guestShare runs with a parameters envelope', () async {
      final result = await runWith(
        [
          '{"tool_call": "guestShare", "parameters": {"path": "notes.md"}}',
          'Done — shared notes.md.',
        ],
        'Share notes.md in the chat',
      );
      expect(sharedPaths, ['/home/agent/notes.md']);
      expect(result.toolUses.join('\n'), contains('guestShare'));
      expect(result.finalText, contains('Done'));
    });

    test('tool_call guestShare runs with a tool_args envelope', () async {
      // `tool_args` is unwrapped by the JSON parser, not by
      // normalizeToolCall (which unwraps input/args/arguments/
      // parameters) — so this shape is covered through the loop.
      final result = await runWith(
        [
          '{"tool_call": "guestShare", "tool_args": {"path": "notes.md"}}',
          'Done — shared notes.md.',
        ],
        'Share notes.md in the chat',
      );
      expect(sharedPaths, ['/home/agent/notes.md']);
      expect(result.toolUses.join('\n'), contains('guestShare'));
      expect(result.finalText, contains('Done'));
    });

    test('tool_call guestShare with no path is filled from the '
        'plan target', () async {
      final result = await runWith(
        [
          '{"tool_call": "guestShare"}',
          'Done — shared random_info.docx.',
        ],
        'Edit random_info.docx and share it in the chat',
      );
      expect(sharedPaths, ['/home/agent/random_info.docx']);
      expect(result.toolUses.join('\n'), contains('guestShare'));
      expect(result.finalText, contains('Done'));
    });

    test('a present share path is never overwritten by the fill',
        () async {
      // The request names exactly one file, so the edit target IS
      // random_info.docx — and the share still goes to notes.md.
      final result = await runWith(
        [
          '{"tool_call": "guestShare", "path": "notes.md"}',
          'Done — shared notes.md.',
        ],
        'Edit random_info.docx to fix the typos',
      );
      expect(sharedPaths, ['/home/agent/notes.md']);
      expect(result.finalText, contains('Done'));
    });

    test('multi-file plan does NOT fill: the missing-args retry fires '
        'and its prompt carries the registry example', () async {
      final result = await runWith(
        [
          // No path, and the request names two files, so there is no
          // single edit target to fill from.
          '{"tool":"guestWriteDocx","content":"Report text."}',
          '{"tool":"guestWriteDocx","path":"report.docx",'
              '"title":"T","paragraphs":["p"]}',
          'Done — wrote the report.',
        ],
        'Edit random_info.docx and notes.md into one report',
      );
      expect(result.hitLimit, isFalse);
      // The retry's own path executed — nothing was filled to
      // random_info.docx.
      expect(writeBytesPaths, ['/home/agent/report.docx']);
      expect(result.finalText, contains('Done'));
      final retryPrompt = _capturedPrompts.firstWhere(
        (p) => p.contains('missing required arguments'),
        orElse: () => '',
      );
      expect(retryPrompt, isNotEmpty);
      expect(
          retryPrompt,
          contains(
              '{"tool":"guestWriteDocx","path":"report.docx","title":"..."'
              ',"paragraphs":["...","..."]}'));
    });
  });
}

List<String> _capturedPrompts = [];
