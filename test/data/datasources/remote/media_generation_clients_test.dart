import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/core/media/media_image_header.dart';
import 'package:phase/data/datasources/local/artifact_storage.dart';
import 'package:phase/data/datasources/remote/image_generation_client.dart';
import 'package:phase/data/datasources/remote/media_http_support.dart';
import 'package:phase/data/datasources/remote/video_generation_client.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/image_generation.dart';
import 'package:phase/data/models/video_generation.dart';

/// 合法 1024x768 PNG 文件头字节。
final _pngBytes = Uint8List.fromList(const [
  0x89,
  0x50,
  0x4e,
  0x47,
  0x0d,
  0x0a,
  0x1a,
  0x0a,
  0x00,
  0x00,
  0x00,
  0x0d,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x04,
  0x00,
  0x00,
  0x00,
  0x03,
  0x00,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
]);

/// 合法 MP4 ftyp 文件头字节。
final _mp4Bytes = Uint8List.fromList(const [
  0x00, 0x00, 0x00, 0x18,
  0x66, 0x74, 0x79, 0x70, // ftyp
  0x69, 0x73, 0x6f, 0x6d, // isom
  0x00, 0x00, 0x02, 0x00,
]);

void main() {
  test('probeImageHeader 与 ArtifactStorage 自动探测图片真实宽高', () async {
    final info = probeImageHeader(_pngBytes);
    expect(info, isNotNull);
    expect(info!.mimeType, 'image/png');
    expect(info.width, 1024);
    expect(info.height, 768);

    final dir = Directory.systemTemp.createTempSync('phase_art_dims_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final saved = <Attachment>[];
    final storage = ArtifactStorage(
      root: dir,
      loadAttachments: (_) async => saved,
      saveAttachment: (a) async => saved.add(a),
    );
    final att = await storage.registerBytes(
      conversationId: 'c1',
      name: 'gen.png',
      mimeType: 'image/png',
      bytes: _pngBytes,
    );
    expect(att.width, 1024);
    expect(att.height, 768);
  });

  test('端点规范化与服务商报错正文脱敏透传', () {
    expect(
      resolveDashScopeApiBaseUri(
        Uri.parse('https://dashscope.aliyuncs.com/compatible-mode/v1'),
      ).toString(),
      'https://dashscope.aliyuncs.com/api/v1/',
    );
    expect(
      resolveGoogleApiBaseUri(
        Uri.parse('https://generativelanguage.googleapis.com'),
      ).toString(),
      'https://generativelanguage.googleapis.com/v1beta/',
    );
    final sanitized = sanitizeProviderErrorText(
      'Invalid token Bearer sk-secret1234567890 at https://api.example.com/v1/img?key=topsecret',
    );
    expect(sanitized, isNot(contains('sk-secret1234567890')));
    expect(sanitized, isNot(contains('key=topsecret')));
    expect(sanitized, contains('https://api.example.com/v1/img'));
  });

  group('ImageGenerationClient 多协议真实 HTTP 闭环', () {
    late HttpServer server;
    late Uri baseUri;
    final recorded =
        <
          ({
            String method,
            String path,
            Map<String, String> headers,
            String body,
          })
        >[];

    setUp(() async {
      recorded.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUri = Uri.parse('http://127.0.0.1:${server.port}/v1/');
    });

    tearDown(() async => server.close(force: true));

    test('Gemini 原生生图携带 x-goog-api-key、参考图 inlineData 并返回多图与文本', () async {
      server.listen((req) async {
        final body = await utf8.decoder.bind(req).join();
        recorded.add((
          method: req.method,
          path: req.uri.path,
          headers: {
            'x-goog-api-key': req.headers.value('x-goog-api-key') ?? '',
          },
          body: body,
        ));
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': '已按要求融合参考图'},
                    {
                      'inlineData': {
                        'mimeType': 'image/png',
                        'data': base64Encode(_pngBytes),
                      },
                    },
                  ],
                },
              },
            ],
          }),
        );
        await req.response.close();
      });

      const client = ImageGenerationClient();
      final result = await client.generate(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}/'),
        protocol: ImageGenerationProtocol.geminiNative,
        modelId: 'gemini-2.5-flash-image',
        apiKey: 'goog-test-key',
        request: ImageGenerationRequest(
          prompt: '将参考图转为工笔水墨',
          aspectRatio: '16:9',
          size: '2K',
          referenceImages: [
            MediaInputImage(
              bytes: _pngBytes,
              mimeType: 'image/png',
              fileName: 'ref.png',
            ),
          ],
        ),
        cancellation: Future<void>.delayed(const Duration(minutes: 1)),
      );

      expect(result.images.length, 1);
      expect(result.images.single.width, 1024);
      expect(result.text, '已按要求融合参考图');
      expect(
        recorded.single.path,
        '/v1beta/models/gemini-2.5-flash-image:generateContent',
      );
      expect(recorded.single.headers['x-goog-api-key'], 'goog-test-key');
      final sent = jsonDecode(recorded.single.body) as Map<String, dynamic>;
      expect(
        ((sent['generationConfig'] as Map)['imageConfig']
            as Map)['aspectRatio'],
        '16:9',
      );
      expect(
        ((sent['generationConfig'] as Map)['imageConfig'] as Map)['imageSize'],
        '2K',
      );
    });

    test('OpenRouter 对话生图、OpenAI multipart 改图与 400 错误详情透传', () async {
      server.listen((req) async {
        final bytes = await req.fold<List<int>>([], (a, b) => a..addAll(b));
        final text = utf8.decode(bytes, allowMalformed: true);
        recorded.add((
          method: req.method,
          path: req.uri.path,
          headers: {'content-type': req.headers.contentType?.mimeType ?? ''},
          body: text,
        ));
        if (req.uri.path.endsWith('/chat/completions')) {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': 'Done',
                    'images': [
                      {
                        'type': 'image_url',
                        'image_url': {
                          'url':
                              'data:image/png;base64,${base64Encode(_pngBytes)}',
                        },
                      },
                    ],
                  },
                },
              ],
            }),
          );
        } else if (req.uri.path.endsWith('/images/edits')) {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'data': [
                {'b64_json': base64Encode(_pngBytes)},
              ],
            }),
          );
        } else {
          req.response.statusCode = 400;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'error': {'message': 'Prompt rejected by safety filter'},
            }),
          );
        }
        await req.response.close();
      });

      const client = ImageGenerationClient();
      final orResult = await client.generate(
        baseUri: baseUri,
        protocol: ImageGenerationProtocol.openRouterChat,
        modelId: 'google/gemini-2.5-flash-image',
        apiKey: 'or-key',
        request: const ImageGenerationRequest(
          prompt: '夕阳竹林',
          aspectRatio: '4:3',
          size: '2K',
        ),
        cancellation: Future<void>.delayed(const Duration(minutes: 1)),
      );
      expect(orResult.images.length, 1);

      final editResult = await client.generate(
        baseUri: baseUri,
        protocol: ImageGenerationProtocol.openaiImages,
        modelId: 'gpt-image-1',
        apiKey: 'oa-key',
        request: ImageGenerationRequest(
          prompt: '给画面加一轮圆月',
          referenceImages: [
            MediaInputImage(
              bytes: _pngBytes,
              mimeType: 'image/png',
              fileName: 'orig.png',
            ),
          ],
        ),
        cancellation: Future<void>.delayed(const Duration(minutes: 1)),
      );
      expect(editResult.images.length, 1);
      expect(recorded[1].path, '/v1/images/edits');
      expect(recorded[1].headers['content-type'], 'multipart/form-data');

      await expectLater(
        client.generate(
          baseUri: baseUri,
          protocol: ImageGenerationProtocol.openaiImages,
          modelId: 'gpt-image-1',
          apiKey: 'oa-key',
          request: const ImageGenerationRequest(prompt: 'blocked'),
          cancellation: Future<void>.delayed(const Duration(minutes: 1)),
        ),
        throwsA(
          isA<MediaApiFailure>()
              .having((e) => e.statusCode, 'statusCode', 400)
              .having(
                (e) => e.userMessage,
                'userMessage',
                contains('Prompt rejected by safety filter'),
              ),
        ),
      );
    });

    test('xAI 多参考图编辑发送 images 数组且 OpenAI size 自动归一化', () async {
      final payloads = <Map<String, dynamic>>[];
      server.listen((req) async {
        final raw = await utf8.decoder.bind(req).join();
        payloads.add(jsonDecode(raw) as Map<String, dynamic>);
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode({
            'data': [
              {'b64_json': base64Encode(_pngBytes)},
            ],
          }),
        );
        await req.response.close();
      });

      final baseUri = Uri.parse('http://127.0.0.1:${server.port}/v1/');
      const client = ImageGenerationClient();
      final xaiRes = await client.generate(
        baseUri: baseUri,
        protocol: ImageGenerationProtocol.xaiImages,
        modelId: 'grok-imagine-image-2.0',
        apiKey: 'xai-key',
        request: ImageGenerationRequest(
          prompt: '融合两张图的角色',
          referenceImages: [
            MediaInputImage(
              bytes: _pngBytes,
              mimeType: 'image/png',
              fileName: 'a.png',
            ),
            MediaInputImage(
              bytes: _pngBytes,
              mimeType: 'image/png',
              fileName: 'b.png',
            ),
          ],
        ),
        cancellation: Future<void>.delayed(const Duration(minutes: 1)),
      );
      expect(xaiRes.images, hasLength(1));
      expect(payloads[0].containsKey('image'), isFalse);
      expect((payloads[0]['images'] as List), hasLength(2));

      final oaRes = await client.generate(
        baseUri: baseUri,
        protocol: ImageGenerationProtocol.openaiImages,
        modelId: 'gpt-image-1',
        apiKey: 'oa-key',
        request: const ImageGenerationRequest(
          prompt: '山岚晨雾',
          size: '1536*1024',
        ),
        cancellation: Future<void>.delayed(const Duration(minutes: 1)),
      );
      expect(oaRes.images, hasLength(1));
      expect(payloads[1]['size'], '1536x1024');
      expect(payloads[1].containsKey('negative_prompt'), isFalse);
    });
  });

  group('VideoGenerationClient 多协议真实 HTTP 闭环', () {
    late HttpServer server;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    });

    tearDown(() async => server.close(force: true));

    test('Google Veo 首尾帧提交、轮询、x-goog-api-key 下载与断点续查', () async {
      var pollCount = 0;
      var submitCount = 0;
      server.listen((req) async {
        final path = req.uri.path;
        if (req.method == 'POST' && path.endsWith(':predictLongRunning')) {
          submitCount++;
          final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
          final inst = (body['instances'] as List).first as Map;
          expect(inst['image'], isA<Map>());
          expect(inst['lastFrame'], isA<Map>());
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({'name': 'models/veo-3.1/operations/op-123'}),
          );
        } else if (req.method == 'GET' &&
            path.endsWith('/models/veo-3.1/operations/op-123')) {
          pollCount++;
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode(
              pollCount == 1
                  ? {'name': 'models/veo-3.1/operations/op-123', 'done': false}
                  : {
                      'name': 'models/veo-3.1/operations/op-123',
                      'done': true,
                      'response': {
                        'generateVideoResponse': {
                          'generatedSamples': [
                            {
                              'video': {
                                'uri':
                                    'http://127.0.0.1:${server.port}/v1beta/files/v1:download',
                              },
                            },
                          ],
                        },
                      },
                    },
            ),
          );
        } else if (path.endsWith('/files/v1:download')) {
          expect(req.headers.value('x-goog-api-key'), 'veo-key');
          req.response.statusCode = 200;
          req.response.add(_mp4Bytes);
        }
        await req.response.close();
      });

      final tempDir = Directory.systemTemp.createTempSync('phase_veo_test_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final out1 = File('${tempDir.path}/out1.mp4');

      const client = VideoGenerationClient();
      final res = await client.generate(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}/'),
        protocol: VideoGenerationProtocol.googleVeo,
        apiKey: 'veo-key',
        modelId: 'veo-3.1',
        request: VideoGenerationRequest(
          prompt: '镜头推近',
          parameters: const {'aspect_ratio': '16:9', 'duration': 8},
          firstFrame: MediaInputImage(
            bytes: _pngBytes,
            mimeType: 'image/png',
            fileName: 'a.png',
          ),
          lastFrame: MediaInputImage(
            bytes: _pngBytes,
            mimeType: 'image/png',
            fileName: 'b.png',
          ),
        ),
        destination: out1,
        cancellation: Future<void>.delayed(const Duration(minutes: 1)),
        pollInterval: const Duration(milliseconds: 20),
      );
      expect(res.taskId, 'models/veo-3.1/operations/op-123');
      expect(out1.readAsBytesSync(), _mp4Bytes);
      expect(submitCount, 1);

      // 断点续查直接走 GET 轮询而不重复提交 POST
      final out2 = File('${tempDir.path}/out2.mp4');
      await client.generate(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}/'),
        protocol: VideoGenerationProtocol.googleVeo,
        apiKey: 'veo-key',
        modelId: 'veo-3.1',
        request: const VideoGenerationRequest(
          prompt: '',
          resumeTaskId: 'models/veo-3.1/operations/op-123',
        ),
        destination: out2,
        cancellation: Future<void>.delayed(const Duration(minutes: 1)),
        pollInterval: const Duration(milliseconds: 20),
      );
      expect(submitCount, 1);
      expect(out2.readAsBytesSync(), _mp4Bytes);
    });

    test('Seedance 任务失败时完整透传服务端 error.message 而非吞掉原因', () async {
      server.listen((req) async {
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        if (req.method == 'POST') {
          req.response.write(
            jsonEncode({'id': 'cgt-fail-1', 'status': 'queued'}),
          );
        } else {
          req.response.write(
            jsonEncode({
              'id': 'cgt-fail-1',
              'status': 'failed',
              'error': {'message': 'Input image aspect ratio out of range'},
            }),
          );
        }
        await req.response.close();
      });

      final tempDir = Directory.systemTemp.createTempSync(
        'phase_seedance_fail_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));
      const client = VideoGenerationClient();
      await expectLater(
        client.generate(
          baseUri: Uri.parse('http://127.0.0.1:${server.port}/api/v3/'),
          protocol: VideoGenerationProtocol.seedance,
          apiKey: 'ark-key',
          modelId: 'seedance-2',
          request: const VideoGenerationRequest(prompt: '海浪'),
          destination: File('${tempDir.path}/fail.mp4'),
          cancellation: Future<void>.delayed(const Duration(minutes: 1)),
          pollInterval: const Duration(milliseconds: 20),
        ),
        throwsA(
          isA<MediaApiFailure>()
              .having((e) => e.taskId, 'taskId', 'cgt-fail-1')
              .having(
                (e) => e.userMessage,
                'userMessage',
                contains('Input image aspect ratio out of range'),
              ),
        ),
      );
    });
  });
}
