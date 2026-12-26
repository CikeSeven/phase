import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/media_generation.dart';
import 'package:phase/data/models/video_generation.dart';
import 'package:phase/data/repositories/media_generation_repository.dart';
import 'package:phase/data/repositories/video_generation_repository.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/video_generation/video_generation_tool.dart';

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
  0x02,
  0x00,
  0x00,
  0x00,
  0x02,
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

class _StubVideoRepository implements VideoGenerationRepository {
  _StubVideoRepository(this.onGenerate);

  final Future<VideoGenerationResult> Function(
    VideoGenerationRequest request,
    File destination,
  )
  onGenerate;

  @override
  Future<VideoGenerationResult> generate({
    required MediaGenerationBinding binding,
    required VideoGenerationRequest request,
    required File destination,
    required Future<void> cancellation,
    required void Function() checkCancellation,
    void Function(String)? onProgress,
  }) => onGenerate(request, destination);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DirStorage implements ToolStorage {
  _DirStorage(this.dir);

  final Directory dir;
  final List<Attachment> registered = [];

  @override
  Future<List<Attachment>> attachments(String conversationId) async =>
      registered;

  @override
  String artifactsDirectory(String conversationId) => '${dir.path}/artifacts';

  @override
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  }) async {
    final att = Attachment(
      id: 'vid-${registered.length + 1}',
      conversationId: conversationId,
      kind: AttachmentKind.video,
      name: name,
      mimeType: 'video/mp4',
      size: File(path).lengthSync(),
      localPath: path,
      createdAt: DateTime.now(),
    );
    registered.add(att);
    return att;
  }

  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) => throw UnimplementedError();
}

void main() {
  final binding = (
    target: (profileId: 'p1', modelId: 'seedance-2-0'),
    baseUri: Uri.parse('https://ark.cn-beijing.volces.com/api/v3/'),
    endpoint: Uri.parse(
      'https://ark.cn-beijing.volces.com/api/v3/contents/generations/tasks',
    ),
    apiProtocol: ApiProtocol.openaiCompletions,
    requiresKey: true,
    image: null,
    video: const VideoGenerationOptions(
      VideoGenerationProtocol.seedance,
      custom: {
        'camera_fixed': MediaParameter('boolean', '固定机位', required: true),
      },
    ),
    revision: 'v-rev-1',
  );

  test('动态校验必填参数、首尾帧前置条件、参考图互斥与断点续查跳过 prompt', () {
    final tool = VideoGenerationTool(
      _StubVideoRepository((_, _) => throw UnimplementedError()),
      binding,
    );
    // 既无 prompt 也无 resume_task_id
    expect(tool.validateArguments(const {'camera_fixed': true}), isNotNull);
    // 缺少必填自定义参数 camera_fixed
    expect(tool.validateArguments(const {'prompt': '海浪'}), isNotNull);
    // 类型不符
    expect(
      tool.validateArguments(const {
        'prompt': '海浪',
        'duration': '5',
        'camera_fixed': false,
      }),
      isNotNull,
    );
    // 仅尾帧无首帧
    expect(
      tool.validateArguments(const {
        'prompt': '海浪',
        'last_frame': 'end.png',
        'camera_fixed': false,
      }),
      isNotNull,
    );
    // 首帧与 reference_images 互斥
    expect(
      tool.validateArguments(const {
        'prompt': '海浪',
        'first_frame': 'start.png',
        'reference_images': ['char.png'],
        'camera_fixed': false,
      }),
      isNotNull,
    );
    // 合法首尾帧
    expect(
      tool.validateArguments(const {
        'prompt': '镜头缓缓推近',
        'first_frame': 'start.png',
        'last_frame': 'end.png',
        'duration': 5,
        'camera_fixed': false,
      }),
      isNull,
    );
    // 断点续查可不填 prompt 和其他必填参数
    expect(
      tool.validateArguments(const {'resume_task_id': 'cgt-20261226-001'}),
      isNull,
    );
  });

  test('视频生成支持首尾帧、原子落盘清理临时目录、任务续查与可恢复失败诊断', () async {
    final dir = Directory.systemTemp.createTempSync('phase_video_tool_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final startFile = File('${dir.path}/start.png')
      ..writeAsBytesSync(_samplePng);
    final endFile = File('${dir.path}/end.png')..writeAsBytesSync(_samplePng);

    final storage = _DirStorage(dir);
    final ctx = ToolContext(
      conversationId: 'c1',
      runId: 'r1',
      toolCallId: 'tc-vid',
      storage: storage,
      attachments: [
        Attachment(
          id: 'att-start',
          conversationId: 'c1',
          kind: AttachmentKind.image,
          name: 'start.png',
          mimeType: 'image/png',
          size: _samplePng.length,
          localPath: startFile.path,
          createdAt: DateTime.now(),
        ),
        Attachment(
          id: 'att-end',
          conversationId: 'c1',
          kind: AttachmentKind.image,
          name: 'end.png',
          mimeType: 'image/png',
          size: _samplePng.length,
          localPath: endFile.path,
          createdAt: DateTime.now(),
        ),
      ],
    );

    final okTool = VideoGenerationTool(
      _StubVideoRepository((req, dest) async {
        expect(req.prompt, '云海日出');
        expect(req.mode, 'first_last_frame');
        expect(req.firstFrame?.fileName, 'start.png');
        expect(req.lastFrame?.fileName, 'end.png');
        expect(req.parameters['duration'], 5);
        await dest.writeAsBytes(const [
          0,
          0,
          0,
          24,
          102,
          116,
          121,
          112,
          0,
          0,
          0,
          0,
        ]);
        return const VideoGenerationResult(
          taskId: 'cgt-ok-1',
          remoteDurationSeconds: 5,
          remoteResolution: '1080p',
        );
      }),
      binding,
    );
    final ok = await okTool.execute(
      const {
        'prompt': '云海日出',
        'first_frame': 'start.png',
        'last_frame': 'end.png',
        'duration': 5,
        'camera_fixed': false,
      },
      ctx,
      RunCancellation(),
    );
    expect(ok.ok, isTrue);
    expect(ok.artifacts, ['vid-1']);
    expect(okTool.description, contains('![说明](attachment:<ID>)'));
    expect(File(storage.registered.single.localPath).existsSync(), isTrue);
    expect(dir.listSync().where((e) => e.path.contains('.video-')), isEmpty);
    final okJson = jsonDecode(ok.content) as Map<String, dynamic>;
    expect(okJson['kind'], 'generate_video');
    expect(okJson['mode'], 'first_last_frame');
    expect(okJson['taskId'], 'cgt-ok-1');
    expect(okJson['durationSeconds'], 5);
    expect((okJson['video'] as Map)['attachment'], 'attachment:vid-1');

    // 超时失败保留 taskId 与 resumable 标记，供后续续查
    final failTool = VideoGenerationTool(
      _StubVideoRepository(
        (_, _) async =>
            throw const MediaApiFailure('等待视频任务超时', taskId: 'cgt-timeout-99'),
      ),
      binding,
    );
    final fail = await failTool.execute(
      const {'prompt': '云海', 'duration': 5, 'camera_fixed': false},
      ctx,
      RunCancellation(),
    );
    expect(fail.ok, isFalse);
    expect(fail.errorCode, 'videoGenerationFailed');
    final errJson = jsonDecode(fail.content) as Map<String, dynamic>;
    expect(errJson['taskId'], 'cgt-timeout-99');
    expect(errJson['resumable'], isTrue);
    expect(dir.listSync().where((e) => e.path.contains('.video-')), isEmpty);
  });
}
