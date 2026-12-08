import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:privatelm/core/constants.dart';
import 'package:privatelm/services/app_log_service.dart';
import 'package:privatelm/services/cloud_service.dart';
import 'package:privatelm/services/hive_service.dart';

String _chunk(String token, {String? finish}) => 'data: ${jsonEncode({
      'choices': [
        {
          'delta': {'content': token},
          'finish_reason': finish,
        }
      ]
    })}\n\n';

void main() {
  late Directory dir;
  late HttpServer server;
  late CloudService cloud;
  late Map<String, dynamic>? lastRequestBody;
  // What the fake provider streams back for the next request.
  late Future<void> Function(HttpRequest req, HttpResponse res) respond;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cloud_test');
    Hive.init(dir.path);
    final hive = await HiveService().init();
    Get.put(hive);
    Get.put(AppLogService());
    lastRequestBody = null;

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      if (body.isNotEmpty) {
        try {
          lastRequestBody = jsonDecode(body) as Map<String, dynamic>;
        } catch (_) {
          lastRequestBody = null;
        }
      }
      req.response.headers.contentType =
          ContentType('text', 'event-stream', charset: 'utf-8');
      await respond(req, req.response);
    });

    await hive.setSetting(AppConstants.keyCloudProvider, 'custom');
    await hive.setSetting(
        AppConstants.keyCustomCloudBaseUrl, 'http://127.0.0.1:${server.port}');
    await hive.setSetting(AppConstants.keyCustomCloudKey, 'test-key');
    await hive.setSetting(AppConstants.keyCustomCloudModel, 'test-model');
    cloud = CloudService();
  });

  tearDown(() async {
    CloudService.streamIdleTimeout = const Duration(seconds: 60);
    CloudService.rateLimitRetryDelay = const Duration(seconds: 2);
    await server.close(force: true);
    Get.reset();
    await Hive.deleteFromDisk();
    await dir.delete(recursive: true);
  });

  Future<String> send(List<String> tokens) => cloud.sendMessage(
        messages: [
          {'role': 'user', 'content': 'hi'}
        ],
        onToken: tokens.add,
      );

  test('a complete stream returns the text', () async {
    respond = (req, res) async {
      res.write(_chunk('Hello '));
      res.write(_chunk('world', finish: 'stop'));
      res.write('data: [DONE]\n\n');
      await res.close();
    };
    final tokens = <String>[];
    expect(await send(tokens), 'Hello world');
    expect(tokens.join(), 'Hello world');
  });

  test('an error event mid-stream is reported, not shown as a reply',
      () async {
    respond = (req, res) async {
      res.write(_chunk('Partial '));
      res.write('data: ${jsonEncode({
            'error': {'message': 'Rate limit exceeded'}
          })}\n\n');
      await res.close();
    };
    final result = await send([]);
    expect(result, startsWith('Partial'));
    expect(result, contains('Rate limit exceeded'));
  });

  test('an error event before any text is an ERROR', () async {
    respond = (req, res) async {
      res.write('data: ${jsonEncode({'error': 'upstream failed'})}\n\n');
      await res.close();
    };
    expect(await send([]), startsWith('ERROR:'));
  });

  test('a stream that ends without [DONE] is marked as cut off', () async {
    respond = (req, res) async {
      res.write(_chunk('Half an answer'));
      await res.close();
    };
    final result = await send([]);
    expect(result, startsWith('Half an answer'));
    expect(result, contains('cut off'));
  });

  test('an empty stream is an ERROR, not a blank reply', () async {
    respond = (req, res) async {
      res.write('data: [DONE]\n\n');
      await res.close();
    };
    expect(await send([]), startsWith('ERROR:'));
  });

  test('a stalled stream times out instead of hanging', () async {
    CloudService.streamIdleTimeout = const Duration(milliseconds: 300);
    respond = (req, res) async {
      res.write(_chunk('Start'));
      await res.flush(); // ...then nothing more
      await Future.delayed(const Duration(seconds: 5));
    };
    final result = await send([]).timeout(const Duration(seconds: 3));
    expect(result, startsWith('ERROR:'));
    expect(result, contains("didn't respond in time"));
  });

  test('cancel() aborts the stream in progress', () async {
    respond = (req, res) async {
      res.write(_chunk('Start'));
      await res.flush();
      await Future.delayed(const Duration(seconds: 5));
    };
    final pending = send([]);
    await Future.delayed(const Duration(milliseconds: 200));
    cloud.cancel();
    expect(await pending.timeout(const Duration(seconds: 2)),
        startsWith('ERROR:'));
  });

  group('CloudService vision gate — model names', () {
    test('modelSupportsVision matches the known vision families', () {
      for (final name in [
        'gpt-4o',
        'openai/gpt-4o-mini',
        'Gemini 2.5 Flash',
        'claude-3-opus',
        'Qwen2-VL-2B-Instruct',
        'llava-13b',
        'pixtral-12b',
        'mistral-small-latest',
        'mistral-large-latest',
        'my-vision-model',
        'omni-v1',
      ]) {
        expect(CloudService.modelSupportsVision(name), isTrue,
            reason: name);
      }
      for (final name in [
        'openai/gpt-oss-120b',
        'gpt-oss-20b',
        'deepseek-v4-flash',
        'gpt-5.2',
        'meta/llama-3.1-8b-instruct',
        'kimi-k2.6',
        'test-model',
        '',
      ]) {
        expect(CloudService.modelSupportsVision(name), isFalse,
            reason: name);
      }
    });

    test('modelNameForProvider reads the saved model, else the default',
        () async {
      final hive = Get.find<HiveService>();
      // The harness sets the custom model to 'test-model'.
      expect(
        CloudService.modelNameForProvider('custom', hive),
        'test-model',
      );
      // Groq has no saved model here: the catalogue default.
      expect(
        CloudService.modelNameForProvider('groq', hive),
        'openai/gpt-oss-120b',
      );
      await hive.setSetting(AppConstants.keyGroqModel, 'gpt-4o');
      expect(
        CloudService.modelNameForProvider('groq', hive),
        'gpt-4o',
      );
      // Google's default is a vision model.
      expect(
        CloudService.modelNameForProvider('google', hive),
        'gemini-2.5-flash',
      );
    });

    test('agentCloudVisionReady is false without a key or a vision '
        'model', () async {
      final hive = Get.find<HiveService>();
      // Harness: custom provider configured with 'test-model' —
      // a provider exists but the model cannot see images.
      expect(cloud.agentCloudVisionReady, isFalse);
      // A vision model name flips it on.
      await hive.setSetting(AppConstants.keyCustomCloudModel, 'gpt-4o');
      expect(cloud.agentCloudVisionReady, isTrue);
      // No key at all: no cloud leg, never vision-ready.
      await hive.setSetting(AppConstants.keyCustomCloudKey, '');
      expect(cloud.agentCloudProvider, isNull);
      expect(cloud.agentCloudVisionReady, isFalse);
    });
  });

  group('tool calling (OpenAI-compatible)', () {
    test('buildOpenAICompatibleBody adds tools and tool_choice only when tools passed', () {
      final messages = [
        {'role': 'user', 'content': 'hi'}
      ];
      final tools = [
        {
          'type': 'function',
          'function': {
            'name': 'local.now',
            'description': 'time Example: {"tool":"now"}',
            'parameters': {'type': 'object', 'properties': <String, dynamic>{}},
          }
        }
      ];
      final withTools = CloudService.buildOpenAICompatibleBody(
        model: 'm',
        messages: messages,
        temperature: 0.7,
        maxTokens: 100,
        tools: tools,
      );
      expect(withTools['tools'], tools);
      expect(withTools['tool_choice'], 'auto');
      expect(withTools['model'], 'm');
      expect(withTools['messages'], messages);
      expect(withTools['temperature'], 0.7);
      expect(withTools['max_tokens'], 100);
      expect(withTools.containsKey('stream'), isFalse);

      final noTools = CloudService.buildOpenAICompatibleBody(
        model: 'm',
        messages: messages,
        temperature: 0.7,
        maxTokens: 100,
      );
      expect(noTools.containsKey('tools'), isFalse);
      expect(noTools.containsKey('tool_choice'), isFalse);
      expect(noTools['model'], 'm');
      expect(noTools['messages'], messages);
      expect(noTools['temperature'], 0.7);
      expect(noTools['max_tokens'], 100);
    });

    test('extractOpenAICompatibleReply converts tool_calls to agent JSON text', () {
      final reply = CloudService.extractOpenAICompatibleReply({
        'choices': [
          {
            'message': {
              'content': null,
              'tool_calls': [
                {
                  'id': 'call_1',
                  'type': 'function',
                  'function': {
                    'name': 'local.dumpScreen',
                    'arguments': '{"action":"dumpScreen"}'
                  }
                }
              ]
            }
          }
        ]
      });
      expect(
        reply,
        '{"name":"local.dumpScreen","arguments":{"action":"dumpScreen"}}',
      );
    });

    test('extractOpenAICompatibleReply keeps normal text reply unchanged', () {
      final reply = CloudService.extractOpenAICompatibleReply({
        'choices': [
          {
            'message': {'content': 'hello there', 'tool_calls': []}
          }
        ]
      });
      expect(reply, 'hello there');
    });

    test('sendMessageAs passes tools through to the OpenAI-compatible request body', () async {
      respond = (req, res) async {
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({
          'choices': [
            {
              'message': {'content': 'ok'}
            }
          ]
        }));
        await res.close();
      };
      final tools = [
        {
          'type': 'function',
          'function': {
            'name': 'local.now',
            'description': 'time',
            'parameters': {'type': 'object', 'properties': <String, dynamic>{}},
          }
        }
      ];
      final result = await cloud.sendMessageAs(
        'custom',
        messages: [
          {'role': 'user', 'content': 'hi'}
        ],
        tools: tools,
      );
      expect(result, 'ok');
      expect(lastRequestBody, isNotNull);
      expect(lastRequestBody!['tools'], tools);
      expect(lastRequestBody!['tool_choice'], 'auto');

      // No-tools path: body must not carry tools/tool_choice.
      lastRequestBody = null;
      final plain = await cloud.sendMessageAs(
        'custom',
        messages: [
          {'role': 'user', 'content': 'hi'}
        ],
      );
      expect(plain, 'ok');
      expect(lastRequestBody, isNotNull);
      expect(lastRequestBody!.containsKey('tools'), isFalse);
      expect(lastRequestBody!.containsKey('tool_choice'), isFalse);
    });

    test('non-streaming tool_calls response is converted end-to-end', () async {
      respond = (req, res) async {
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({
          'choices': [
            {
              'message': {
                'content': null,
                'tool_calls': [
                  {
                    'id': 'call_1',
                    'type': 'function',
                    'function': {
                      'name': 'local.now',
                      'arguments': '{}'
                    }
                  }
                ]
              }
            }
          ]
        }));
        await res.close();
      };
      final result = await cloud.sendMessageAs(
        'custom',
        messages: [
          {'role': 'user', 'content': 'what time is it'}
        ],
        tools: [
          {
            'type': 'function',
            'function': {
              'name': 'local.now',
              'description': 'time',
              'parameters': {'type': 'object', 'properties': <String, dynamic>{}},
            }
          }
        ],
      );
      expect(result, '{"name":"local.now","arguments":{}}');
    });
  });

  group('tool calling (OpenAI / Kimi / NVIDIA private senders)', () {
    List<Map<String, dynamic>> nowTools() => [
          {
            'type': 'function',
            'function': {
              'name': 'local.now',
              'description': 'time',
              'parameters': {
                'type': 'object',
                'properties': <String, dynamic>{}
              },
            }
          }
        ];

    setUp(() async {
      final hive = Get.find<HiveService>();
      await hive.setSetting(AppConstants.keyOpenaiKey, 'test-key');
      await hive.setSetting(AppConstants.keyKimiKey, 'test-key');
      await hive.setSetting(AppConstants.keyNvidiaKey, 'test-key');
      final local = 'http://127.0.0.1:${server.port}/v1/chat/completions';
      CloudService.testEndpointOverrides['openai'] = local;
      CloudService.testEndpointOverrides['kimi'] = local;
      CloudService.testEndpointOverrides['nvidia'] = local;
    });

    tearDown(() {
      CloudService.testEndpointOverrides.clear();
    });

    for (final provider in ['openai', 'kimi', 'nvidia']) {
      test('$provider: tools reach the request body and tool_calls convert',
          () async {
        respond = (req, res) async {
          res.headers.contentType = ContentType.json;
          res.write(jsonEncode({
            'choices': [
              {
                'message': {
                  'content': null,
                  'tool_calls': [
                    {
                      'id': 'call_1',
                      'type': 'function',
                      'function': {'name': 'local.now', 'arguments': '{}'}
                    }
                  ]
                }
              }
            ]
          }));
          await res.close();
        };
        final result = await cloud.sendMessageAs(
          provider,
          messages: [
            {'role': 'user', 'content': 'what time is it'}
          ],
          tools: nowTools(),
        );
        expect(result, '{"name":"local.now","arguments":{}}');
        expect(lastRequestBody, isNotNull);
        expect(lastRequestBody!['tools'], nowTools());
        expect(lastRequestBody!['tool_choice'], 'auto');
      });

      test('$provider: no-tools body is clean and plain text is unchanged',
          () async {
        respond = (req, res) async {
          res.headers.contentType = ContentType.json;
          res.write(jsonEncode({
            'choices': [
              {
                'message': {'content': 'ok'}
              }
            ]
          }));
          await res.close();
        };
        final result = await cloud.sendMessageAs(
          provider,
          messages: [
            {'role': 'user', 'content': 'hi'}
          ],
        );
        expect(result, 'ok');
        expect(lastRequestBody, isNotNull);
        expect(lastRequestBody!.containsKey('tools'), isFalse);
        expect(lastRequestBody!.containsKey('tool_choice'), isFalse);
      });
    }
  });
  group('rate-limit retry (429)', () {
    Future<String> sendNonStreaming() => cloud.sendMessageAs(
          'custom',
          messages: [
            {'role': 'user', 'content': 'hi'}
          ],
        );

    test('429 then 200 returns the reply and posts twice', () async {
      CloudService.rateLimitRetryDelay = Duration.zero;
      var requests = 0;
      respond = (req, res) async {
        requests++;
        res.headers.contentType = ContentType.json;
        if (requests == 1) {
          res.statusCode = 429;
          res.write(jsonEncode({
            'error': {'message': 'Rate limit reached for model'}
          }));
        } else {
          res.write(jsonEncode({
            'choices': [
              {
                'message': {'content': 'recovered'}
              }
            ]
          }));
        }
        await res.close();
      };
      expect(await sendNonStreaming(), 'recovered');
      expect(requests, 2);
      expect(lastRequestBody, isNotNull);
    });

    test('two 429s in a row return the honest error, no second retry',
        () async {
      CloudService.rateLimitRetryDelay = Duration.zero;
      var requests = 0;
      respond = (req, res) async {
        requests++;
        res.statusCode = 429;
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({
          'error': {'message': 'Rate limit reached for model'}
        }));
        await res.close();
      };
      final result = await sendNonStreaming();
      expect(result, contains('429'));
      expect(result, startsWith('ERROR:'));
      expect(requests, 2);
    });

    test('a 500 is not retried', () async {
      var requests = 0;
      respond = (req, res) async {
        requests++;
        res.statusCode = 500;
        res.headers.contentType = ContentType.json;
        res.write('internal error');
        await res.close();
      };
      final result = await sendNonStreaming();
      expect(result, contains('500'));
      expect(requests, 1);
    });

    test('streaming 429 then 200 returns the text, no duplicate tokens',
        () async {
      CloudService.rateLimitRetryDelay = Duration.zero;
      var requests = 0;
      respond = (req, res) async {
        requests++;
        if (requests == 1) {
          res.statusCode = 429;
          res.write(jsonEncode({
            'error': {'message': 'Rate limit reached for model'}
          }));
        } else {
          res.write(_chunk('Hello '));
          res.write(_chunk('world', finish: 'stop'));
          res.write('data: [DONE]\n\n');
        }
        await res.close();
      };
      final tokens = <String>[];
      expect(await send(tokens), 'Hello world');
      expect(tokens.join(), 'Hello world');
      expect(requests, 2);
    });

    test('streaming two 429s in a row return the honest error', () async {
      CloudService.rateLimitRetryDelay = Duration.zero;
      var requests = 0;
      respond = (req, res) async {
        requests++;
        res.statusCode = 429;
        res.write(jsonEncode({
          'error': {'message': 'Rate limit reached for model'}
        }));
        await res.close();
      };
      final result = await send([]);
      expect(result, contains('429'));
      expect(result, startsWith('ERROR:'));
      expect(requests, 2);
    });

    test('retryDelayFor429 honors Retry-After and clamps it', () {
      CloudService.rateLimitRetryDelay = const Duration(seconds: 2);
      expect(
        CloudService.retryDelayFor429(
            http.Response('', 429, headers: {'retry-after': '5'})),
        const Duration(seconds: 5),
      );
      expect(
        CloudService.retryDelayFor429(
            http.Response('', 429, headers: {'retry-after': '120'})),
        const Duration(seconds: 30),
      );
      expect(
        CloudService.retryDelayFor429(
            http.Response('', 429, headers: {'retry-after': 'garbage'})),
        const Duration(seconds: 2),
      );
      expect(
        CloudService.retryDelayFor429(http.Response('', 429)),
        const Duration(seconds: 2),
      );
    });
  });
}
