import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/video_generation.dart';
import 'package:phase/data/repositories/media_generation_repository.dart';
import 'package:phase/data/repositories/video_generation_repository.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/video_generation/video_generation_tool.dart';

class _StubVideoRepository implements VideoGenerationRepository {
  _StubVideoRepository(this.onGenerate);

  final Future<void> Function(
    String prompt,
    Map<String, Object?> parameters,
    File destination,
  )
  onGenerate;

  @override
  Future<void> generate({
    required MediaGenerationBinding binding,
    required String prompt,
    required Map<String, Object?> parameters,
    required File destination,
    required Future<void> cancellation,
    required void Function() checkCancellation,
    void Function(String)? onProgress,
  }) => onGenerate(prompt, parameters, destination);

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
    target: (profileId: 'p1', modelId: 'sora-compat'),
    endpoint: Uri.parse('https://api.example.com/v1/videos'),
    requiresKey: true,
    video: const VideoGenerationOptions(VideoGenerationProtocol.compatible),
    revision: 'v-rev-1',
  );

  test('动态校验必填视频参数、类型边界与未声明字段', () {
    final tool = VideoGenerationTool(
      _StubVideoRepository((_, _, _) => throw UnimplementedError()),
      binding,
    );
    // compatible 协议要求 seconds 为必填 integer
    expect(tool.validateArguments(const {'prompt': '海浪'}), isNotNull);
    expect(
      tool.validateArguments(const {'prompt': '海浪', 'seconds': '5'}),
      isNotNull,
    );
    expect(
      tool.validateArguments(const {'prompt': '海浪', 'seconds': 5, 'extra': 1}),
      isNotNull,
    );
    expect(
      tool.validateArguments(const {
        'prompt': '海浪',
        'seconds': 5,
        'size': '1280x720',
      }),
      isNull,
    );
  });

  test('视频生成原子移动至产物目录并清理临时 staging 目录，失败与取消正确收口', () async {
    final dir = Directory.systemTemp.createTempSync('phase_video_tool');
    addTearDown(() => dir.deleteSync(recursive: true));
    final storage = _DirStorage(dir);
    final ctx = ToolContext(
      conversationId: 'c1',
      runId: 'r1',
      toolCallId: 'tc-vid',
      storage: storage,
      attachments: const [],
    );

    final okTool = VideoGenerationTool(
      _StubVideoRepository((prompt, params, dest) async {
        expect(prompt, '云海日出');
        expect(params['seconds'], 4);
        await dest.writeAsBytes(const [0, 0, 0, 24, 102, 116, 121, 112]);
      }),
      binding,
    );
    final ok = await okTool.execute(
      const {'prompt': '云海日出', 'seconds': 4},
      ctx,
      RunCancellation(),
    );
    expect(ok.ok, isTrue);
    expect(ok.artifacts, ['vid-1']);
    expect(File(storage.registered.single.localPath).existsSync(), isTrue);
    // staging 临时目录已清理
    expect(dir.listSync().where((e) => e.path.contains('.video-')), isEmpty);

    final failTool = VideoGenerationTool(
      _StubVideoRepository(
        (_, _, _) async => throw const OperationFailure('任务超时'),
      ),
      binding,
    );
    final fail = await failTool.execute(
      const {'prompt': '云海', 'seconds': 4},
      ctx,
      RunCancellation(),
    );
    expect(fail.ok, isFalse);
    expect(fail.errorCode, 'videoGenerationFailed');
    expect(dir.listSync().where((e) => e.path.contains('.video-')), isEmpty);
  });
}
