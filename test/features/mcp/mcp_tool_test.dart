import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/mcp_server_profile.dart';
import 'package:phase/features/mcp/mcp_tool.dart';
import 'package:phase/features/tools/tool.dart';

import 'mcp_memory_transport.dart';

class _Storage implements ToolStorage {
  final saved = <List<int>>[];
  Object? failure;
  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) async {
    if (failure != null) throw failure!;
    saved.add(bytes);
    return Attachment(
      id: 'artifact-${saved.length}',
      conversationId: conversationId,
      kind: AttachmentKind.artifact,
      name: name,
      mimeType: mimeType,
      size: bytes.length,
      localPath: '/unused/$name',
      createdAt: DateTime(2026),
    );
  }

  @override
  Future<List<Attachment>> attachments(String conversationId) async => [];
  @override
  String artifactsDirectory(String conversationId) => '/unused';
  @override
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  }) => throw UnimplementedError();
}

void main() {
  late _Storage storage;
  late ToolContext context;
  final fixture = McpMemoryTransport();
  setUp(() {
    storage = _Storage();
    context = ToolContext(
      conversationId: 'c',
      runId: 'r',
      toolCallId: 't',
      storage: storage,
      attachments: [],
    );
  });
  McpTool tool(
    Map<String, dynamic> result, {
    bool images = false,
    bool audio = false,
    bool video = false,
  }) => McpTool(
    definition: mcpToolSnapshot(fixture.profile(), fixture.tool()),
    serverName: '样本',
    supportsImages: images,
    supportsAudio: audio,
    supportsVideo: video,
    invoke: (_, _, _) async => result,
  );

  test('大结果保存完整 UTF-8 产物，引用位于有界预览开头', () async {
    final text = '月相🌙' * 5000;
    final outcome = await tool({
      'content': [
        {'type': 'text', 'text': text},
      ],
      'structuredContent': {'pages': 2},
      'isError': true,
    }).execute({}, context, RunCancellation());
    expect(outcome.ok, isFalse);
    expect(outcome.errorCode, 'mcpToolError');
    expect(outcome.artifacts, ['artifact-1']);
    expect(outcome.content, startsWith('[内容已截断'));
    expect(utf8.encode(outcome.content).length, lessThan(8 * 1024));
    expect(outcome.content, isNot(contains('\uFFFD')));
    expect(utf8.decode(storage.saved.single), contains(text));
    expect(utf8.decode(storage.saved.single), contains('"pages":2'));
  });

  test('关闭多模态能力不解码无效媒体；资源链接不作为本机文件读取', () async {
    final outcome = await tool({
      'content': [
        {'type': 'image', 'mimeType': 'image/png', 'data': 'not-base64'},
        {'type': 'audio', 'mimeType': 'audio/wav', 'data': 'not-base64'},
        {'type': 'video', 'mimeType': 'video/mp4', 'data': 'not-base64'},
        {
          'type': 'resource_link',
          'uri': 'file:///private/secret',
          'name': 'external',
        },
        {'type': 'model_3d', 'data': 'unsupported'},
      ],
    }).execute({}, context, RunCancellation());
    expect(outcome.ok, isTrue);
    expect(storage.saved, isEmpty);
    expect(outcome.content, contains('当前模型已关闭图片能力'));
    expect(outcome.content, contains('当前模型未开启音频能力'));
    expect(outcome.content, contains('当前模型未开启视频能力'));
    expect(outcome.content, contains('未下载'));
    expect(outcome.content, contains('未支持的 MCP 内容类型'));
  });

  test('开启音视频能力时解码 MCP audio 与 video 内容块（支持 data URL 与裸 base64）', () async {
    final wavBytes = [0x52, 0x49, 0x46, 0x46, 0x24, 0x00, 0x00, 0x00];
    final mp4Bytes = [0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70];
    final outcome = await tool(
      {
        'content': [
          {
            'type': 'audio',
            'data': 'data:audio/x-wav;base64,${base64Encode(wavBytes)}',
          },
          {
            'type': 'video',
            'mimeType': 'video/mp4',
            'data': base64Encode(mp4Bytes),
          },
        ],
      },
      audio: true,
      video: true,
    ).execute({}, context, RunCancellation());

    expect(outcome.ok, isTrue);
    expect(outcome.artifacts, ['artifact-1', 'artifact-2']);
    expect(storage.saved, [wavBytes, mp4Bytes]);
    expect(outcome.content, contains('音频：mcp-t-0.wav（attachment:artifact-1）'));
    expect(outcome.content, contains('视频：mcp-t-1.mp4（attachment:artifact-2）'));

    final imgOutcome = await tool({
      'content': [
        {
          'type': 'image',
          'mimeType': 'image/png',
          'data': base64Encode([137, 80, 78, 71]),
        },
      ],
    }, images: true).execute({}, context, RunCancellation());
    expect(imgOutcome.ok, isTrue);
    expect(
      imgOutcome.content,
      contains('图片：mcp-t-0.png（attachment:artifact-3）'),
    );
  });

  test('工具文件失败保留具体操作错误，应用状态写入失败仍向上传递', () async {
    final image = {
      'content': [
        {
          'type': 'image',
          'mimeType': 'image/png',
          'data': base64Encode([1, 2]),
        },
      ],
    };
    storage.failure = const OperationFailure('无法保存这份图片文件');
    await expectLater(
      tool(image, images: true).execute({}, context, RunCancellation()),
      throwsA(isA<OperationFailure>()),
    );
    storage.failure = const StorageFailure('附件记录失败');
    await expectLater(
      tool(image, images: true).execute({}, context, RunCancellation()),
      throwsA(isA<StorageFailure>()),
    );
  });
}
