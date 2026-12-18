import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/models/chat_message.dart';
import 'package:privatelm/services/app_log_service.dart';
import 'package:privatelm/services/cloud_service.dart';
import 'package:privatelm/services/hive_service.dart';
import 'package:privatelm/services/improvement_logic.dart';

void main() {
  group('fallback chain logic', () {
    test('normalize drops unknown/dupes, keeps user order', () {
      expect(
        normalizeFallbackOrder(['groq', 'anthropic', 'groq', 'bogus', 'kimi']),
        ['groq', 'anthropic', 'kimi'],
      );
      expect(normalizeFallbackOrder(null), kCloudProviderOrder);
      expect(normalizeFallbackOrder([]), isEmpty);
    });

    test('chain: primary first, configured only, disabled = primary', () {
      bool configured(String p) => p == 'groq' || p == 'kimi';
      expect(
        fallbackChain(
          primary: 'anthropic',
          ordered: ['groq', 'anthropic', 'kimi', 'openai'],
          enabled: true,
          isConfigured: configured,
        ),
        ['anthropic', 'groq', 'kimi'],
      );
      expect(
        fallbackChain(
          primary: 'anthropic',
          ordered: ['groq'],
          enabled: false,
          isConfigured: configured,
        ),
        ['anthropic'],
      );
    });

    test('move up/down clamps at the ends', () {
      expect(moveInFallbackOrder(['a', 'b', 'c'], 'b', -1), ['b', 'a', 'c']);
      expect(moveInFallbackOrder(['a', 'b', 'c'], 'b', 1), ['a', 'c', 'b']);
      expect(moveInFallbackOrder(['a', 'b'], 'a', -1), ['a', 'b']);
      expect(moveInFallbackOrder(['a', 'b'], 'b', 1), ['a', 'b']);
    });

    test('falls through on 429/outage/timeout, not on 400/401', () {
      expect(shouldFallbackOnError('ERROR: Groq returned 429 — x'), isTrue);
      expect(shouldFallbackOnError('ERROR: Kimi returned 503 — x'), isTrue);
      expect(shouldFallbackOnError("ERROR: Groq didn't respond in time"),
          isTrue);
      expect(
          shouldFallbackOnError(
              'ERROR: Cloud API request failed — SocketException: x'),
          isTrue);
      expect(shouldFallbackOnError('ERROR: Groq returned 400 — x'), isFalse);
      expect(shouldFallbackOnError('ERROR: Groq returned 401 — x'), isFalse);
      expect(shouldFallbackOnError('a fine reply'), isFalse);
    });
  });

  group('usage counter', () {
    test('records requests/tokens, estimates when unreported', () {
      var table = <String, CloudUsageEntry>{};
      table = recordUsage(table,
          provider: 'groq',
          model: 'm1',
          ok: true,
          tokensIn: 10,
          tokensOut: 5);
      table = recordUsage(table,
          provider: 'groq',
          model: 'm1',
          ok: false,
          promptText: '12345678',
          replyText: '');
      final e = table['groq|m1']!;
      expect(e.requests, 2);
      expect(e.succeeded, 1);
      expect(e.failed, 1);
      expect(e.tokensIn, 12); // 10 reported + 2 estimated
      expect(e.tokensOut, 5);
      expect(e.estimated, isTrue);
      // Round-trips through the Hive map shape.
      final back = CloudUsageEntry.fromMap(e.toMap());
      expect(back.requests, 2);
      expect(back.tokensTotal, 17);
    });

    test('sorted by requests then tokens; estimate floor', () {
      var table = <String, CloudUsageEntry>{};
      table = recordUsage(table,
          provider: 'kimi', model: 'k', ok: true, tokensIn: 1, tokensOut: 1);
      table = recordUsage(table,
          provider: 'groq', model: 'g', ok: true, tokensIn: 9, tokensOut: 9);
      table = recordUsage(table,
          provider: 'groq', model: 'g', ok: true, tokensIn: 1, tokensOut: 1);
      expect(sortedUsage(table).first.provider, 'groq');
      expect(estimateTokens(''), 0);
      expect(estimateTokens('abcd'), 1);
      expect(estimateTokens('a' * 41), 11);
    });
  });

  group('chat search + export', () {
    test('full-text search over titles and bodies, order preserved', () {
      final ids = searchChats(
        query: 'Teal',
        chatIdsNewestFirst: ['c2', 'c1', 'c3'],
        titles: {'c1': 'Colors', 'c2': 'Teal talk', 'c3': 'Other'},
        messagesByChat: {
          'c1': ['my favorite is teal'],
          'c2': ['hello'],
          'c3': ['nothing'],
        },
      );
      expect(ids, ['c2', 'c1']);
      expect(searchMessageIndices(['a teal b', 'no', 'TEAL'], 'teal'),
          [0, 2]);
      expect(searchSnippet('x' * 100 + ' teal ' + 'y' * 100, 'teal'),
          contains('teal'));
    });

    test('export is plain text with roles, source, attachment name', () {
      final text = exportConversationText(
        title: 'Colors',
        messages: [
          (
            role: 'user',
            content: 'favorite?',
            timestamp: DateTime(2026, 12, 18, 10),
            sourceLabel: null,
            attachmentName: null,
          ),
          (
            role: 'assistant',
            content: 'Teal.',
            timestamp: DateTime(2026, 12, 18, 10, 1),
            sourceLabel: 'Cloud · Groq · gpt-oss',
            attachmentName: 'photo.jpg',
          ),
        ],
      );
      expect(text, contains('Colors'));
      expect(text, contains('You'));
      expect(text, contains('Teal.'));
      expect(text, contains('Cloud · Groq · gpt-oss'));
      expect(text, contains('[Attachment: photo.jpg]'));
    });

    test('source badge label + persistence round-trip', () {
      final m = ChatMessage(
        id: '1',
        chatId: 'c',
        role: 'assistant',
        content: 'hi',
        sourceKind: 'cloud',
        sourceProvider: 'Kimi',
        sourceModel: 'kimi-k2.6',
      );
      expect(m.sourceLabel, 'Cloud · Kimi · kimi-k2.6');
      final back = ChatMessage.fromMap(m.toMap());
      expect(back.sourceLabel, 'Cloud · Kimi · kimi-k2.6');
      final local = ChatMessage(
          id: '2',
          chatId: 'c',
          role: 'assistant',
          content: 'hi',
          sourceKind: 'local',
          sourceModel: 'gemma.gguf');
      expect(local.sourceLabel, 'Local · gemma.gguf');
      final old = ChatMessage(
          id: '3', chatId: 'c', role: 'assistant', content: 'hi');
      expect(old.sourceLabel, isNull);
    });
  });

  group('model sort + settings search', () {
    test('sort by size / last used / name', () {
      final files = ['b.gguf', 'a.gguf', 'c.gguf'];
      int bytes(String f) => {'a.gguf': 300, 'b.gguf': 100, 'c.gguf': 0}[f]!;
      DateTime? used(String f) => {
            'a.gguf': DateTime(2026, 12, 1),
            'c.gguf': DateTime(2026, 12, 17),
          }[f];
      String name(String f) => f;
      expect(
          sortModelFilenames(files,
              sort: LocalModelSort.size,
              bytesOf: bytes,
              lastUsedOf: used,
              nameOf: name),
          ['b.gguf', 'a.gguf', 'c.gguf']); // unknown size last
      expect(
          sortModelFilenames(files,
              sort: LocalModelSort.lastUsed,
              bytesOf: bytes,
              lastUsedOf: used,
              nameOf: name),
          ['c.gguf', 'a.gguf', 'b.gguf']); // never used last
      expect(
          sortModelFilenames(files,
              sort: LocalModelSort.name,
              bytesOf: bytes,
              lastUsedOf: used,
              nameOf: name),
          ['a.gguf', 'b.gguf', 'c.gguf']);
      expect(LocalModelSort.size.next, LocalModelSort.lastUsed);
      expect(LocalModelSort.lastUsed.next, LocalModelSort.name);
      expect(LocalModelSort.name.next, LocalModelSort.size);
    });

    test('settings search matches title + Arabic keywords', () {
      const entries = [
        SettingsSearchEntry(
            id: 'appearance', title: 'Appearance', keywords: 'مظهر داكن'),
        SettingsSearchEntry(
            id: 'language', title: 'Language', keywords: 'لغة عربي'),
      ];
      expect(searchSettings(entries, 'داكن').single.id, 'appearance');
      expect(searchSettings(entries, 'lang').single.id, 'language');
      expect(searchSettings(entries, '').length, 2);
      expect(searchSettings(entries, 'zzz'), isEmpty);
    });
  });

  group('anthropic/gemini tool conversion', () {
    final tools = [
      {
        'type': 'function',
        'function': {
          'name': 'local.webSearch',
          'description': 'Search the web',
          'parameters': {'type': 'object', 'properties': {}},
        },
      },
    ];

    test('anthropic tools + reply extraction', () {
      final converted = CloudService.anthropicTools(tools);
      expect(converted.single['name'], 'local.webSearch');
      expect(converted.single['input_schema'], isA<Map>());
      final reply = CloudService.extractAnthropicReply({
        'content': [
          {'type': 'text', 'text': 'checking'},
          {
            'type': 'tool_use',
            'name': 'local.webSearch',
            'input': {'query': 'flutter'},
          },
        ],
      });
      expect(reply, contains('checking'));
      expect(reply, contains('"name":"local.webSearch"'));
      expect(reply, contains('flutter'));
    });

    test('gemini tools + reply extraction', () {
      final converted = CloudService.geminiTools(tools);
      final declarations =
          (converted.single['functionDeclarations'] as List).single as Map;
      expect(declarations['name'], 'local.webSearch');
      final reply = CloudService.extractGeminiReply({
        'candidates': [
          {
            'content': {
              'parts': [
                {
                  'functionCall': {
                    'name': 'local.webSearch',
                    'args': {'query': 'dart'},
                  }
                },
              ],
            },
          },
        ],
      });
      expect(reply, contains('"name":"local.webSearch"'));
      expect(reply, contains('dart'));
    });
  });

  group('cloud integration (fake providers)', () {
    late Directory dir;
    late HttpServer primary;
    late HttpServer fallback;
    late CloudService cloud;
    late Future<void> Function(HttpRequest, HttpResponse) primaryRespond;
    late Future<void> Function(HttpRequest, HttpResponse) fallbackRespond;
    Map<String, dynamic>? lastPrimaryBody;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('improve_test');
      Hive.init(dir.path);
      final hive = await HiveService().init();
      Get.put(hive);
      Get.put(AppLogService());
      CloudService.rateLimitRetryDelay = Duration.zero;

      primary = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      primary.listen((req) async {
        final body = await utf8.decoder.bind(req).join();
        if (body.isNotEmpty) {
          try {
            lastPrimaryBody = jsonDecode(body) as Map<String, dynamic>;
          } catch (_) {}
        }
        await primaryRespond(req, req.response);
      });
      fallback = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      fallback.listen((req) async {
        await utf8.decoder.bind(req).join();
        await fallbackRespond(req, req.response);
      });

      // Primary = Anthropic (fake), fallback = Kimi (fake).
      CloudService.testEndpointOverrides['anthropic'] =
          'http://127.0.0.1:${primary.port}/v1/messages';
      CloudService.testEndpointOverrides['kimi'] =
          'http://127.0.0.1:${fallback.port}/v1/chat/completions';
      CloudService.testEndpointOverrides['test:anthropic'] =
          'http://127.0.0.1:${primary.port}/v1/models';
      await hive.setSetting(AppConstants.keyCloudProvider, 'anthropic');
      await hive.setSetting(AppConstants.keyAnthropicKey, 'test-key-a');
      await hive.setSetting(AppConstants.keyKimiKey, 'test-key-k');
      await hive.setSetting(AppConstants.keyAnthropicModel, 'claude-test');
      await hive.setSetting(AppConstants.keyKimiModel, 'kimi-test');
      await hive.setSetting(
          AppConstants.keyCloudFallbackOrder, ['kimi', 'anthropic']);
      cloud = CloudService();
    });

    tearDown(() async {
      CloudService.testEndpointOverrides.clear();
      CloudService.rateLimitRetryDelay = const Duration(seconds: 2);
      await primary.close(force: true);
      await fallback.close(force: true);
      Get.reset();
      await Hive.deleteFromDisk();
      await dir.delete(recursive: true);
    });

    test('429 on primary falls through; badge + usage name the fallback',
        () async {
      primaryRespond = (req, res) async {
        res.statusCode = 429;
        res.write('{"error":"rate limited"}');
        await res.close();
      };
      fallbackRespond = (req, res) async {
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({
          'choices': [
            {
              'message': {'content': 'Kimi answered'}
            }
          ],
          'usage': {'prompt_tokens': 11, 'completion_tokens': 3},
        }));
        await res.close();
      };
      final reply = await cloud.sendMessage(messages: [
        {'role': 'user', 'content': 'hi'}
      ]);
      expect(reply, 'Kimi answered');
      expect(cloud.lastAnsweredProvider.value, 'kimi');
      expect(cloud.lastAnsweredModel.value, 'kimi-test');
      final usage = cloud.usageTable;
      expect(usage['anthropic|claude-test']!.failed, greaterThan(0));
      expect(usage['kimi|kimi-test']!.succeeded, 1);
      expect(usage['kimi|kimi-test']!.tokensIn, 11);
      expect(usage['kimi|kimi-test']!.estimated, isFalse);
    });

    test('400 does not fall through', () async {
      var fallbackHit = false;
      primaryRespond = (req, res) async {
        res.statusCode = 400;
        res.write('bad request');
        await res.close();
      };
      fallbackRespond = (req, res) async {
        fallbackHit = true;
        await res.close();
      };
      final reply = await cloud.sendMessage(messages: [
        {'role': 'user', 'content': 'hi'}
      ]);
      expect(reply, startsWith('ERROR: Anthropic returned 400'));
      expect(fallbackHit, isFalse);
    });

    test('anthropic streaming text + tool_use, tools sent in body',
        () async {
      primaryRespond = (req, res) async {
        res.headers.contentType =
            ContentType('text', 'event-stream', charset: 'utf-8');
        void event(Map<String, dynamic> data) =>
            res.write('data: ${jsonEncode(data)}\n\n');
        event({
          'type': 'message_start',
          'message': {
            'usage': {'input_tokens': 7, 'output_tokens': 1}
          },
        });
        event({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'text_delta', 'text': 'Hel'},
        });
        event({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'text_delta', 'text': 'lo'},
        });
        event({
          'type': 'content_block_start',
          'index': 1,
          'content_block': {'type': 'tool_use', 'name': 'local.webSearch'},
        });
        event({
          'type': 'content_block_delta',
          'index': 1,
          'delta': {
            'type': 'input_json_delta',
            'partial_json': '{"query":"x"}',
          },
        });
        event({'type': 'message_stop'});
        await res.close();
      };
      fallbackRespond = (req, res) => res.close();
      final tokens = <String>[];
      final reply = await cloud.sendMessage(
        messages: [
          {'role': 'user', 'content': 'hi'}
        ],
        onToken: tokens.add,
        tools: [
          {
            'type': 'function',
            'function': {
              'name': 'local.webSearch',
              'description': 'Search',
              'parameters': {'type': 'object', 'properties': {}},
            },
          },
        ],
      );
      expect(tokens.join(), 'Hello');
      expect(reply, contains('Hello'));
      expect(reply, contains('"name":"local.webSearch"'));
      expect(lastPrimaryBody!['stream'], isTrue);
      expect((lastPrimaryBody!['tools'] as List).single['name'],
          'local.webSearch');
      expect(cloud.usageTable['anthropic|claude-test']!.tokensIn, 7);
    });

    test('gemini streaming text + functionCall', () async {
      final hive = Get.find<HiveService>();
      await hive.setSetting(AppConstants.keyCloudProvider, 'google');
      await hive.setSetting(AppConstants.keyGoogleKey, 'test-key-g');
      await hive.setSetting(AppConstants.keyGoogleModel, 'gemini-test');
      await hive.setSetting(AppConstants.keyCloudFallbackEnabled, false);
      CloudService.testEndpointOverrides['google'] =
          'http://127.0.0.1:${primary.port}/stream';
      primaryRespond = (req, res) async {
        res.headers.contentType =
            ContentType('text', 'event-stream', charset: 'utf-8');
        res.write('data: ${jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': 'Gem'}
                    ]
                  }
                }
              ],
              'usageMetadata': {
                'promptTokenCount': 5,
                'candidatesTokenCount': 2,
              },
            })}\n\n');
        res.write('data: ${jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {
                        'functionCall': {
                          'name': 'local.webSearch',
                          'args': {'query': 'y'},
                        }
                      }
                    ]
                  }
                }
              ],
            })}\n\n');
        await res.close();
      };
      fallbackRespond = (req, res) => res.close();
      final tokens = <String>[];
      final reply = await cloud.sendMessage(
        messages: [
          {'role': 'system', 'content': 'be brief'},
          {'role': 'user', 'content': 'hi'},
        ],
        onToken: tokens.add,
        tools: [
          {
            'type': 'function',
            'function': {
              'name': 'local.webSearch',
              'description': 'Search',
              'parameters': {'type': 'object', 'properties': {}},
            },
          },
        ],
      );
      expect(tokens.join(), 'Gem');
      expect(reply, contains('"name":"local.webSearch"'));
      expect(lastPrimaryBody!['systemInstruction'], isNotNull);
      expect(lastPrimaryBody!['tools'], isNotNull);
      expect(cloud.usageTable['google|gemini-test']!.tokensIn, 5);
    });

    test('test-key validates via model list, never returns the key',
        () async {
      primaryRespond = (req, res) async {
        res.headers.contentType = ContentType.json;
        res.write('{"data":[]}');
        await res.close();
      };
      fallbackRespond = (req, res) => res.close();
      final ok = await cloud.testProviderKey('anthropic');
      expect(ok.ok, isTrue);
      expect(ok.detail, isNot(contains('test-key')));
      final missing = await cloud.testProviderKey('openai');
      expect(missing.ok, isFalse);
    });
  });
}
