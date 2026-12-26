import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/image_generation.dart';
import 'package:phase/data/models/media_generation.dart';
import 'package:phase/data/repositories/image_generation_repository.dart';
import 'package:phase/data/repositories/media_generation_repository.dart';
import 'package:phase/features/image_generation/image_generation_tool.dart';
import 'package:phase/features/tools/tool.dart';

/// 1x1 有效 PNG 字节（带合法 IHDR）。
final _samplePng = Uint8List.fromList(const [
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

class _StubImageRepository implements ImageGenerationRepository {
  _StubImageRepository(this.onGenerate);

  final Future<ImageGenerationResult> Function(
    MediaGenerationBinding binding,
    ImageGenerationRequest request,
  )
  onGenerate;

  @override
  Future<ImageGenerationResult> generate({
    required MediaGenerationBinding binding,
    required ImageGenerationRequest request,
    required Future<void> cancellation,
    required void Function() checkCancellation,
    String? expectedCatalogRevision,
    void Function(String)? onProgress,
  }) => onGenerate(binding, request);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeStorage implements ToolStorage {
  final List<Attachment> items = [];

  @override
  Future<List<Attachment>> attachments(String conversationId) async => items;

  @override
  String artifactsDirectory(String conversationId) => '/tmp';

  @override
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  }) => throw UnimplementedError();

  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) async {
    final att = Attachment(
      id: 'img-${items.length + 1}',
      conversationId: conversationId,
      kind: AttachmentKind.image,
      name: name,
      mimeType: mimeType,
      size: bytes.length,
      localPath: '/tmp/$name',
      width: 1024,
      height: 768,
      createdAt: DateTime.now(),
    );
    items.add(att);
    return att;
  }
}

void main() {
  final binding = (
    target: (profileId: 'p1', modelId: 'gpt-image-1'),
    baseUri: Uri.parse('https://api.example.com/v1/'),
    endpoint: Uri.parse('https://api.example.com/v1/images/generations'),
    apiProtocol: ApiProtocol.openaiCompletions,
    requiresKey: true,
    image: const ImageGenerationOptions(
      ImageGenerationProtocol.openaiImages,
      defaultAspectRatio: '16:9',
      defaultQuality: 'high',
      custom: {
        'style': MediaParameter(
          'string',
          '画面风格',
          allowed: ['vivid', 'natural'],
        ),
      },
    ),
    video: null,
    revision: 'rev-1',
  );

  test('校验空提示词、未知字段、非法尺寸、透明背景配 JPEG、蒙版缺少原图、16张参考图上限及自定义参数', () {
    final tool = ImageGenerationTool(
      _StubImageRepository((_, _) => throw UnimplementedError()),
      binding,
    );
    expect(tool.validateArguments(const {'prompt': '   '}), isNotNull);
    expect(
      tool.validateArguments(const {'prompt': '猫', 'unknown': 1}),
      isNotNull,
    );
    expect(
      tool.validateArguments(const {'prompt': '猫', 'size': '0x100'}),
      isNotNull,
    );
    expect(
      tool.validateArguments(const {
        'prompt': '猫',
        'background': 'transparent',
        'output_format': 'jpeg',
      }),
      isNotNull,
    );
    expect(
      tool.validateArguments(const {'prompt': '猫', 'mask_image': 'mask.png'}),
      isNotNull,
    );
    expect(
      tool.validateArguments(const {'prompt': '猫', 'count': 5}),
      isNotNull,
    );
    expect(
      tool.validateArguments(const {'prompt': '猫', 'style': 'anime'}),
      isNotNull,
    );
    expect(
      tool.validateArguments({
        'prompt': '猫',
        'reference_images': [for (var i = 1; i <= 16; i++) 'ref-$i.png'],
      }),
      isNull,
    );
    expect(
      tool.validateArguments({
        'prompt': '猫',
        'reference_images': [for (var i = 1; i <= 17; i++) 'ref-$i.png'],
      }),
      isNotNull,
    );
    expect(
      tool.validateArguments(const {
        'prompt': '水墨山水',
        'aspect_ratio': '16:9',
        'size': '1536x1024',
        'quality': 'high',
        'background': 'transparent',
        'output_format': 'png',
        'count': 2,
        'reference_images': ['ref.png'],
        'mask_image': 'mask.png',
        'style': 'natural',
      }),
      isNull,
    );
  });

  test('支持多图生成、参考图改图、默认偏好继承及结构化成功/失败/取消回执', () async {
    final tempDir = Directory.systemTemp.createTempSync('phase_img_tool_ref_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final refFile = File('${tempDir.path}/source.png')
      ..writeAsBytesSync(_samplePng);
    final refAttachment = Attachment(
      id: 'att-ref-1',
      conversationId: 'c1',
      kind: AttachmentKind.image,
      name: 'source.png',
      mimeType: 'image/png',
      size: _samplePng.length,
      localPath: refFile.path,
      createdAt: DateTime.now(),
    );

    final storage = _FakeStorage();
    final ctx = ToolContext(
      conversationId: 'c1',
      runId: 'r1',
      toolCallId: 'tc-img',
      storage: storage,
      attachments: [refAttachment],
    );

    final okTool = ImageGenerationTool(
      _StubImageRepository((_, req) async {
        expect(req.prompt, '把背景换成雪山日出');
        expect(req.aspectRatio, '16:9');
        expect(req.quality, 'high');
        expect(req.count, 2);
        expect(req.referenceImages.length, 1);
        expect(req.referenceImages.single.mimeType, 'image/png');
        return ImageGenerationResult(
          images: [
            (
              bytes: _samplePng,
              mimeType: 'image/png',
              extension: 'png',
              width: 1024,
              height: 768,
            ),
            (
              bytes: _samplePng,
              mimeType: 'image/png',
              extension: 'png',
              width: 1024,
              height: 768,
            ),
          ],
          revisedPrompt: 'Sunrise over snowy peaks with original subject',
        );
      }),
      binding,
    );
    final ok = await okTool.execute(
      const {
        'prompt': '  把背景换成雪山日出  ',
        'count': 2,
        'reference_images': ['source.png'],
      },
      ctx,
      RunCancellation(),
    );
    expect(ok.ok, isTrue);
    expect(ok.artifacts, ['img-1', 'img-2']);
    expect(okTool.description, contains('![说明](attachment:<ID>)'));
    final payload = jsonDecode(ok.content) as Map<String, dynamic>;
    expect(payload['kind'], 'generate_image');
    expect(payload['mode'], 'edit');
    final images = payload['images'] as List;
    expect(images.length, 2);
    expect((images[0] as Map)['attachment'], 'attachment:img-1');
    expect((images[1] as Map)['attachment'], 'attachment:img-2');
    expect(payload['revisedPrompt'], contains('Sunrise'));

    final cancelledTool = ImageGenerationTool(
      _StubImageRepository((_, _) async => throw const CancelledFailure('已取消')),
      binding,
    );
    final cancelled = await cancelledTool.execute(
      const {'prompt': '月'},
      ctx,
      RunCancellation(),
    );
    expect(cancelled.cancelled, isTrue);

    final failTool = ImageGenerationTool(
      _StubImageRepository(
        (_, _) async => throw const MediaApiFailure(
          '生图请求失败（HTTP 400）：invalid size',
          statusCode: 400,
        ),
      ),
      binding,
    );
    final fail = await failTool.execute(
      const {'prompt': '月'},
      ctx,
      RunCancellation(),
    );
    expect(fail.ok, isFalse);
    expect(fail.errorCode, 'imageGenerationFailed');
    final errJson = jsonDecode(fail.content) as Map<String, dynamic>;
    expect(errJson['statusCode'], 400);
    expect(errJson['error'], contains('invalid size'));
  });

  test('按附件 ID 引用参考图返回可读文件名，同名优先最新，找不到时列出可用图片附件', () async {
    final tempDir = Directory.systemTemp.createTempSync('phase_img_ref_id_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final firstFile = File('${tempDir.path}/first.png')
      ..writeAsBytesSync(_samplePng);
    final secondPng = Uint8List.fromList(_samplePng)..[19] = 0x05;
    final secondFile = File('${tempDir.path}/second.png')
      ..writeAsBytesSync(secondPng);

    final older = Attachment(
      id: 'att-old-1',
      conversationId: 'c1',
      kind: AttachmentKind.image,
      name: 'photo.png',
      mimeType: 'image/png',
      size: _samplePng.length,
      localPath: firstFile.path,
      createdAt: DateTime(2026, 1, 1, 10),
    );
    final newer = Attachment(
      id: 'att-new-2',
      conversationId: 'c1',
      kind: AttachmentKind.image,
      name: 'photo.png',
      mimeType: 'image/png',
      size: secondPng.length,
      localPath: secondFile.path,
      createdAt: DateTime(2026, 1, 1, 11),
    );
    final ctx = ToolContext(
      conversationId: 'c1',
      runId: 'r1',
      toolCallId: 'tc-ref-id',
      storage: _FakeStorage(),
      attachments: [older, newer],
    );

    // 1. 按 ID 精确命中旧附件，回执记录友好文件名而非原始 ID。
    Uint8List? seenBytes;
    final byIdTool = ImageGenerationTool(
      _StubImageRepository((_, req) async {
        seenBytes = req.referenceImages.single.bytes;
        return ImageGenerationResult(
          images: [
            (
              bytes: _samplePng,
              mimeType: 'image/png',
              extension: 'png',
              width: 1024,
              height: 768,
            ),
          ],
        );
      }),
      binding,
    );
    final byId = await byIdTool.execute(
      const {
        'prompt': '改画风',
        'reference_images': ['att-old-1'],
      },
      ctx,
      RunCancellation(),
    );
    expect(byId.ok, isTrue);
    expect(seenBytes, _samplePng);
    final byIdPayload = jsonDecode(byId.content) as Map<String, dynamic>;
    expect(byIdPayload['referenceImages'], ['photo.png']);

    // 2. 同名引用优先命中最新附件。
    final byName = await byIdTool.execute(
      const {
        'prompt': '改画风',
        'reference_images': ['photo.png'],
      },
      ctx,
      RunCancellation(),
    );
    expect(byName.ok, isTrue);
    expect(seenBytes, secondPng);

    // 3. 传入不存在的参考图（如模型猜测的 attachment:1）时，报错列出可用图片附件供立即纠错。
    final missing = await byIdTool.execute(
      const {
        'prompt': '改画风',
        'reference_images': ['attachment:1'],
      },
      ctx,
      RunCancellation(),
    );
    expect(missing.ok, isFalse);
    final errJson = jsonDecode(missing.content) as Map<String, dynamic>;
    expect(errJson['error'], contains('attachment:1'));
    expect(errJson['error'], contains('photo.png'));
    expect(errJson['error'], contains('att-new-2'));
    expect(errJson['error'], contains('att-old-1'));
  });

  test('支持多生图模型配置与 AI 按 model 参数手动切换及协议能力校验', () async {
    final geminiBinding = (
      target: (profileId: 'p-google', modelId: 'gemini-3-pro-image-preview'),
      baseUri: Uri.parse('https://generativelanguage.googleapis.com/'),
      endpoint: Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-3-pro-image-preview:generateContent',
      ),
      apiProtocol: ApiProtocol.googleGenerativeAi,
      requiresKey: true,
      image: const ImageGenerationOptions(ImageGenerationProtocol.geminiNative),
      video: null,
      revision: 'rev-gemini',
    );
    final defaultChoice = ImageGenerationModelChoice(
      selectorKey: 'gpt-image-1',
      profileName: 'OpenAI',
      binding: binding,
      isDefault: true,
    );
    final geminiChoice = ImageGenerationModelChoice(
      selectorKey: 'gemini-3-pro-image-preview',
      profileName: 'Google',
      binding: geminiBinding,
      note: '擅长中文排版',
    );
    final catalog = ImageGenerationCatalogBinding(
      defaultChoice: defaultChoice,
      choices: [defaultChoice, geminiChoice],
      revision: 'cat-rev-1',
    );

    MediaGenerationBinding? usedBinding;
    final tool = ImageGenerationTool(
      _StubImageRepository((selectedBinding, _) async {
        usedBinding = selectedBinding;
        return ImageGenerationResult(
          images: [
            (
              bytes: _samplePng,
              mimeType: 'image/png',
              extension: 'png',
              width: 1024,
              height: 1024,
            ),
          ],
        );
      }),
      binding,
      catalog: catalog,
    );

    // 1. Schema 暴露 model 枚举及备注
    final props = tool.inputSchema['properties'] as Map<String, dynamic>;
    final modelSchema = props['model'] as Map<String, dynamic>;
    expect(modelSchema['enum'], ['gpt-image-1', 'gemini-3-pro-image-preview']);
    expect(modelSchema['description'], contains('擅长中文排版'));
    expect(tool.description, contains('gpt-image-1'));
    expect(tool.description, contains('gemini-3-pro-image-preview'));

    // 2. 传不支持的参数给备选模型（Gemini 不支持 mask_image）时精准报错
    expect(
      tool.validateArguments(const {
        'prompt': '改背景',
        'model': 'gemini-3-pro-image-preview',
        'reference_images': ['a.png'],
        'mask_image': 'm.png',
      }),
      contains('mask_image'),
    );

    // 3. 传不存在的模型返回可用列表
    final unknownErr = tool.validateArguments(const {
      'prompt': '画猫',
      'model': 'nonexistent-model',
    });
    expect(unknownErr, contains('gpt-image-1'));
    expect(unknownErr, contains('gemini-3-pro-image-preview'));

    final ctx = ToolContext(
      conversationId: 'c1',
      runId: 'r1',
      toolCallId: 'tc-multi-model',
      storage: _FakeStorage(),
      attachments: const [],
    );

    // 4. 省略 model 走默认模型
    final defaultRes = await tool.execute(
      const {'prompt': '水墨竹林'},
      ctx,
      RunCancellation(),
    );
    expect(defaultRes.ok, isTrue);
    expect(usedBinding?.target.modelId, 'gpt-image-1');

    // 5. 指定 model 切换到备选模型并在回执记录实际模型与协议
    final switchedRes = await tool.execute(
      const {
        'prompt': '中文海报设计',
        'model': 'gemini-3-pro-image-preview',
        'aspect_ratio': '3:4',
        'size': '2K',
      },
      ctx,
      RunCancellation(),
    );
    expect(switchedRes.ok, isTrue);
    expect(usedBinding?.target.profileId, 'p-google');
    expect(usedBinding?.target.modelId, 'gemini-3-pro-image-preview');
    final switchedJson =
        jsonDecode(switchedRes.content) as Map<String, dynamic>;
    expect(switchedJson['model'], 'gemini-3-pro-image-preview');
    expect(switchedJson['protocol'], 'geminiNative');
    expect(
      tool.describeAction(const {
        'prompt': '中文海报设计',
        'model': 'gemini-3-pro-image-preview',
      }),
      startsWith('gemini-3-pro-image-preview'),
    );
  });
}
