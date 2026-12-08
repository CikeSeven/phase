import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/image_generation.dart';
import 'package:phase/data/repositories/image_generation_repository.dart';
import 'package:phase/data/repositories/media_generation_repository.dart';
import 'package:phase/features/image_generation/image_generation_tool.dart';
import 'package:phase/features/tools/tool.dart';

class _StubImageRepository implements ImageGenerationRepository {
  _StubImageRepository(this.onGenerate);

  final Future<GeneratedImage> Function(ImageGenerationRequest request)
  onGenerate;

  @override
  Future<GeneratedImage> generate({
    required MediaGenerationBinding binding,
    required ImageGenerationRequest request,
    required Future<void> cancellation,
    required void Function() checkCancellation,
  }) => onGenerate(request);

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
      createdAt: DateTime.now(),
    );
    items.add(att);
    return att;
  }
}

void main() {
  final binding = (
    target: (profileId: 'p1', modelId: 'gpt-image-1'),
    endpoint: Uri.parse('https://api.example.com/v1/images/generations'),
    requiresKey: true,
    video: null,
    revision: 'rev-1',
  );

  test('校验空提示词、未知字段、非法尺寸及透明背景配 JPEG 冲突', () {
    final tool = ImageGenerationTool(
      _StubImageRepository((_) => throw UnimplementedError()),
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
      tool.validateArguments(const {
        'prompt': '水墨山水',
        'size': '1536x1024',
        'quality': 'high',
        'background': 'transparent',
        'output_format': 'png',
      }),
      isNull,
    );
  });

  test('生图成功登记图片附件，取消与服务失败分别映射到对应 ToolOutcome', () async {
    final storage = _FakeStorage();
    final ctx = ToolContext(
      conversationId: 'c1',
      runId: 'r1',
      toolCallId: 'tc-img',
      storage: storage,
      attachments: const [],
    );

    final okTool = ImageGenerationTool(
      _StubImageRepository((req) async {
        expect(req.prompt, '一轮明月');
        return (
          bytes: Uint8List.fromList([137, 80, 78, 71]),
          mimeType: 'image/png',
          extension: 'png',
        );
      }),
      binding,
    );
    final ok = await okTool.execute(
      const {'prompt': '  一轮明月  '},
      ctx,
      RunCancellation(),
    );
    expect(ok.ok, isTrue);
    expect(ok.artifacts, ['img-1']);
    expect(storage.items.single.mimeType, 'image/png');

    final cancelledTool = ImageGenerationTool(
      _StubImageRepository((_) async => throw const CancelledFailure('已取消')),
      binding,
    );
    final cancelled = await cancelledTool.execute(
      const {'prompt': '月'},
      ctx,
      RunCancellation(),
    );
    expect(cancelled.cancelled, isTrue);

    final failTool = ImageGenerationTool(
      _StubImageRepository((_) async => throw const OperationFailure('配额不足')),
      binding,
    );
    final fail = await failTool.execute(
      const {'prompt': '月'},
      ctx,
      RunCancellation(),
    );
    expect(fail.ok, isFalse);
    expect(fail.errorCode, 'imageGenerationFailed');
    expect(fail.content, contains('配额不足'));
  });
}
