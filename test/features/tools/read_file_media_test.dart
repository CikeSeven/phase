import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/artifact_storage.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/features/mcp/mcp_tool.dart';
import 'package:phase/features/tools/file_tools.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_output_presentation.dart';
import 'package:phase/features/tools/video_read_tools.dart';

Uint8List _wavBytes({int durationSeconds = 2}) {
  const sampleRate = 8000;
  final dataLen = sampleRate * durationSeconds * 2;
  final bytes = Uint8List(44 + dataLen);
  final view = ByteData.sublistView(bytes);
  bytes.setAll(0, ascii.encode('RIFF'));
  view.setUint32(4, bytes.length - 8, Endian.little);
  bytes.setAll(8, ascii.encode('WAVE'));
  bytes.setAll(12, ascii.encode('fmt '));
  view.setUint32(16, 16, Endian.little);
  view.setUint16(20, 1, Endian.little);
  view.setUint16(22, 1, Endian.little);
  view.setUint32(24, sampleRate, Endian.little);
  view.setUint32(28, sampleRate * 2, Endian.little);
  view.setUint16(32, 2, Endian.little);
  view.setUint16(34, 16, Endian.little);
  bytes.setAll(36, ascii.encode('data'));
  view.setUint32(40, dataLen, Endian.little);
  return bytes;
}

Uint8List _mp4Bytes() {
  final bytes = Uint8List(32);
  final view = ByteData.sublistView(bytes);
  view.setUint32(0, 24, Endian.big);
  bytes.setAll(4, ascii.encode('ftyp'));
  bytes.setAll(8, ascii.encode('isom'));
  view.setUint32(12, 512, Endian.big);
  bytes.setAll(16, ascii.encode('isom'));
  bytes.setAll(20, ascii.encode('mp41'));
  return bytes;
}

void main() {
  group('ReadFileTool 原生音频 / 视频读取', () {
    late Directory root;
    late Directory workspace;
    late ArtifactStorage storage;
    late Map<String, Attachment> attachments;
    late RunCancellation cancellation;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('phase_read_media_');
      workspace = await Directory(p.join(root.path, 'workspace')).create();
      attachments = {};
      storage = ArtifactStorage(
        root: root,
        loadAttachments: (_) async => attachments.values.toList(),
        saveAttachment: (attachment) async =>
            attachments[attachment.id] = attachment,
      );
      cancellation = RunCancellation();
    });

    tearDown(() => root.delete(recursive: true));

    ToolContext makeContext([List<Attachment> extra = const []]) => ToolContext(
      conversationId: 'conv-1',
      runId: 'run-1',
      toolCallId: 'call-1',
      storage: storage,
      attachments: extra,
      workspaceDirectory: workspace.path,
    );

    test('开启音视频能力时可读取工作区 WAV 音乐与 MP4 视频并登记产物', () async {
      final wav = _wavBytes(durationSeconds: 3);
      final mp4 = _mp4Bytes();
      await File(p.join(workspace.path, 'bgm.wav')).writeAsBytes(wav);
      await File(p.join(workspace.path, 'demo.mp4')).writeAsBytes(mp4);

      const tool = ReadFileTool(supportsAudio: true, supportsVideo: true);
      final audioOut = await tool.execute(
        {'path': 'bgm.wav'},
        makeContext(),
        cancellation,
      );
      expect(audioOut.ok, isTrue);
      expect(audioOut.artifacts, hasLength(1));
      final audioJson = jsonDecode(audioOut.content) as Map<String, dynamic>;
      expect(audioJson['type'], 'audio');
      expect(audioJson['mimeType'], 'audio/wav');
      expect(audioJson['durationSeconds'], 3.0);
      expect(attachments[audioOut.artifacts.single]!.isAudio, isTrue);

      final videoOut = await tool.execute(
        {'path': 'demo.mp4'},
        makeContext(),
        cancellation,
      );
      expect(videoOut.ok, isTrue);
      expect(videoOut.artifacts, hasLength(1));
      final videoJson = jsonDecode(videoOut.content) as Map<String, dynamic>;
      expect(videoJson['type'], 'video');
      expect(videoJson['mimeType'], 'video/mp4');
      expect(attachments[videoOut.artifacts.single]!.isVideo, isTrue);
    });

    test('未开启模型音频/视频能力时返回明确错误码而不是 UTF-8 文本错误', () async {
      await File(p.join(workspace.path, 'bgm.wav')).writeAsBytes(_wavBytes());
      await File(p.join(workspace.path, 'demo.mp4')).writeAsBytes(_mp4Bytes());

      const tool = ReadFileTool(supportsAudio: false, supportsVideo: false);
      final audioOut = await tool.execute(
        {'path': 'bgm.wav'},
        makeContext(),
        cancellation,
      );
      expect(audioOut.ok, isFalse);
      expect(audioOut.errorCode, 'audioNotSupported');

      final videoOut = await tool.execute(
        {'path': 'demo.mp4'},
        makeContext(),
        cancellation,
      );
      expect(videoOut.ok, isFalse);
      expect(videoOut.errorCode, 'videoNotSupported');
    });

    test('支持按 attachment:<ID> 读取用户附加的音频与视频', () async {
      final audioFile = await File(p.join(root.path, 'voice.wav'))
          .writeAsBytes(_wavBytes(durationSeconds: 1));
      final att = Attachment(
        id: 'att-voice',
        kind: AttachmentKind.audio,
        name: 'voice.wav',
        mimeType: 'audio/wav',
        size: await audioFile.length(),
        localPath: audioFile.path,
        createdAt: DateTime(2026),
      );
      const tool = ReadFileTool(supportsAudio: true);
      final out = await tool.execute(
        {'path': 'attachment:att-voice'},
        makeContext([att]),
        cancellation,
      );
      expect(out.ok, isTrue);
      expect(out.artifacts, hasLength(1));
    });

    test('按当前协议能力裁剪工具描述：OpenAI Responses 支持音频与视频，Anthropic 拒绝音视频读取', () async {
      await File(p.join(workspace.path, 'bgm.wav')).writeAsBytes(_wavBytes());
      await File(p.join(workspace.path, 'demo.mp4')).writeAsBytes(_mp4Bytes());

      // OpenAI Responses 支持原生音频与客户端 video_read 视频读取（零拷贝登记 videoId）。
      const responsesTool = ReadFileTool(
        supportsAudio: true,
        supportsVideo: true,
        protocol: ApiProtocol.openaiResponses,
      );
      expect(responsesTool.description, contains('音频'));
      expect(responsesTool.description, contains('视频'));
      expect(responsesTool.promptGuidelines.single, contains('音频'));
      expect(responsesTool.promptGuidelines.single, contains('视频'));

      final respVideo = await responsesTool.execute(
        {'path': 'demo.mp4'},
        makeContext(),
        cancellation,
      );
      expect(respVideo.ok, isTrue);
      expect(respVideo.artifacts, hasLength(1));
      final respVideoJson =
          jsonDecode(respVideo.content) as Map<String, dynamic>;
      expect(respVideoJson['type'], 'video');
      expect(respVideoJson['videoId'], respVideo.artifacts.single);

      final respAudio = await responsesTool.execute(
        {'path': 'bgm.wav'},
        makeContext(),
        cancellation,
      );
      expect(respAudio.ok, isTrue);
      expect(respAudio.artifacts, hasLength(1));

      // Anthropic Messages 同时不支持原生音频与原生视频内联。
      const anthropicTool = ReadFileTool(
        supportsAudio: true,
        supportsVideo: true,
        protocol: ApiProtocol.anthropicMessages,
      );
      expect(anthropicTool.description, isNot(contains('音频')));
      expect(anthropicTool.description, isNot(contains('视频')));

      final anthAudio = await anthropicTool.execute(
        {'path': 'bgm.wav'},
        makeContext(),
        cancellation,
      );
      expect(anthAudio.ok, isFalse);
      expect(anthAudio.errorCode, 'audioProtocolNotSupported');
      expect(anthAudio.artifacts, isEmpty);

      final anthVideo = await anthropicTool.execute(
        {'path': 'demo.mp4'},
        makeContext(),
        cancellation,
      );
      expect(anthVideo.ok, isFalse);
      expect(anthVideo.errorCode, 'videoProtocolNotSupported');
      expect(anthVideo.artifacts, isEmpty);
    });

    test(
      'VideoMetadataTool 与 VideoReadTool 对真实合成 MP4 完成元数据探测、抽帧与抽音闭环',
      () async {
        final clipPath = p.join(workspace.path, 'synth.mp4');
        final gen = await Process.run('ffmpeg', [
          '-v',
          'error',
          '-y',
          '-f',
          'lavfi',
          '-i',
          'color=c=red:s=320x240:d=2:r=10',
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=440:duration=2',
          '-c:v',
          'libx264',
          '-pix_fmt',
          'yuv420p',
          '-c:a',
          'aac',
          clipPath,
        ]);
        expect(
          gen.exitCode,
          0,
          reason: 'ffmpeg synthetic clip failed: ${gen.stderr}',
        );
        final clipFile = File(clipPath);
        final videoAtt = Attachment(
          id: 'att-video-synth',
          kind: AttachmentKind.video,
          name: 'synth.mp4',
          mimeType: 'video/mp4',
          size: await clipFile.length(),
          localPath: clipPath,
          createdAt: DateTime(2026),
        );
        attachments[videoAtt.id] = videoAtt;

        const metaTool = VideoMetadataTool();
        final metaOut = await metaTool.execute(
          {'video_id': 'att-video-synth', 'execution': 'client'},
          makeContext([videoAtt]),
          cancellation,
        );
        expect(metaOut.ok, isTrue);
        final metaJson = jsonDecode(metaOut.content) as Map<String, dynamic>;
        expect(metaJson['type'], 'video_metadata_result');
        expect(metaJson['width'], 320);
        expect(metaJson['height'], 240);
        expect(metaJson['has_audio'], isTrue);
        expect(
          (metaJson['duration_seconds'] as num).toDouble(),
          closeTo(2.0, 0.3),
        );

        const readTool = VideoReadTool();
        final readOut = await readTool.execute(
          {
            'video_id': 'att-video-synth',
            'execution': 'client',
            'start_seconds': 0.0,
            'end_seconds': 1.5,
            'modalities': ['frames', 'audio'],
            'frames': {
              'fps': 2.0,
              'crop': {'x': 10, 'y': 10, 'width': 200, 'height': 150},
              'size': {'width': 160, 'height': 120},
            },
          },
          makeContext([videoAtt]),
          cancellation,
        );
        expect(readOut.ok, isTrue, reason: readOut.content);
        final readJson = jsonDecode(readOut.content) as Map<String, dynamic>;
        expect(readJson['type'], 'video_read_result');
        expect(readJson['frameCount'], greaterThanOrEqualTo(2));
        expect(readJson['hasAudio'], isTrue);
        expect(readOut.artifacts.length, greaterThanOrEqualTo(3));
        expect(attachments[readOut.artifacts.first]!.isImage, isTrue);
        expect(attachments[readOut.artifacts.last]!.isAudio, isTrue);

        // 异常路径：未知 video_id 绝不打开模型任意路径，返回明确错误。
        final badId = await readTool.execute(
          {
            'video_id': '/etc/passwd',
            'start_seconds': 0.0,
            'end_seconds': 1.0,
            'modalities': ['frames'],
          },
          makeContext([videoAtt]),
          cancellation,
        );
        expect(badId.ok, isFalse);
        expect(badId.errorCode, 'videoNotFound');
      },
    );
  });

  group('McpTool 音频与视频内容块接入（对齐 Codex）', () {
    late Directory root;
    late ArtifactStorage storage;
    late Map<String, Attachment> attachments;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('phase_mcp_media_');
      attachments = {};
      storage = ArtifactStorage(
        root: root,
        loadAttachments: (_) async => attachments.values.toList(),
        saveAttachment: (attachment) async =>
            attachments[attachment.id] = attachment,
      );
    });

    tearDown(() => root.delete(recursive: true));

    ToolSnapshot snapshot() => ToolSnapshot(
      name: 'mcp_media',
      description: 'Return media',
      inputSchema: const {'type': 'object'},
      source: const ToolSource(
        kind: ToolSourceKind.mcp,
        id: 'srv',
        originalName: 'get_media',
        definitionRevision: 'rev1',
      ),
    );

    ToolContext ctx() => ToolContext(
      conversationId: 'c1',
      runId: 'r1',
      toolCallId: 'tc1',
      storage: storage,
      attachments: const [],
    );

    test('支持 MCP audio（裸 base64 与 data URL）与 video 块并按能力门控', () async {
      final wavB64 = base64Encode(_wavBytes(durationSeconds: 1));
      final mp4B64 = base64Encode(_mp4Bytes());

      final enabledTool = McpTool(
        definition: snapshot(),
        serverName: 'MediaServer',
        supportsAudio: true,
        supportsVideo: true,
        invoke: (_, _, _) async => {
          'content': [
            {'type': 'audio', 'data': 'data:audio/x-wav;base64,$wavB64'},
            {'type': 'video', 'mimeType': 'video/mp4', 'data': mp4B64},
          ],
        },
      );
      final okRes = await enabledTool.execute({}, ctx(), RunCancellation());
      expect(okRes.ok, isTrue);
      expect(okRes.artifacts, hasLength(2));
      expect(attachments[okRes.artifacts[0]]!.mimeType, 'audio/wav');
      expect(attachments[okRes.artifacts[1]]!.mimeType, 'video/mp4');

      // 未开启能力时不落盘字节并给出清晰占位文案。
      final disabledTool = McpTool(
        definition: snapshot(),
        serverName: 'MediaServer',
        supportsAudio: false,
        supportsVideo: false,
        invoke: (_, _, _) async => {
          'content': [
            {'type': 'audio', 'mimeType': 'audio/wav', 'data': wavB64},
            {'type': 'video', 'mimeType': 'video/mp4', 'data': mp4B64},
          ],
        },
      );
      final blockedRes = await disabledTool.execute(
        {},
        ctx(),
        RunCancellation(),
      );
      expect(blockedRes.ok, isTrue);
      expect(blockedRes.artifacts, isEmpty);
      expect(blockedRes.content, contains('当前模型未开启音频能力'));
      expect(blockedRes.content, contains('当前模型未开启视频能力'));
    });
  });

  group('read_file 音视频巧月工具卡片（浅色/深色与 320dp 窄屏）', () {
    ToolCallRecord audioRecord({
      String id = 'tc-audio',
      ToolCallStatus status = ToolCallStatus.succeeded,
    }) => ToolCallRecord(
      id: id,
      runId: 'run-1',
      assistantMessageId: 'msg-1',
      toolName: 'read_file',
      arguments: const {'path': 'assets/bgm_long_filename_sample.wav'},
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.allow,
      status: status,
      result: status == ToolCallStatus.failed
          ? '当前模型未开启音频输入能力，无法直接读取音频文件'
          : jsonEncode({
              'type': 'audio',
              'name': 'bgm_long_filename_sample.wav',
              'mimeType': 'audio/wav',
              'size': 1536000,
              'durationSeconds': 42.0,
            }),
      artifacts: status == ToolCallStatus.succeeded
          ? const ['att-1']
          : const [],
      createdAt: DateTime(2026),
    );

    final audioAttachment = Attachment(
      id: 'att-1',
      kind: AttachmentKind.artifact,
      name: 'bgm_long_filename_sample.wav',
      mimeType: 'audio/wav',
      size: 1536000,
      localPath: '/tmp/bgm_long_filename_sample.wav',
      createdAt: DateTime(2026),
    );

    test('presentToolOutput 解包音视频 JSON 回执而不暴露原始 JSON 键名', () {
      final record = audioRecord();
      final presented = presentToolOutput(record, record.result!);
      expect(presented, contains('已读取音频'));
      expect(presented, contains('bgm_long_filename_sample.wav'));
      expect(presented, contains('00:42'));
      expect(presented, isNot(contains('"durationSeconds"')));
      expect(presented, isNot(contains('"mimeType"')));
    });

    for (final dark in [false, true]) {
      testWidgets(
        'ToolCard 在${dark ? '深色' : '浅色'} 320dp 窄屏正确展示折叠摘要、展开音视频面板与失败态',
        (tester) async {
          tester.view.physicalSize = const Size(320, 800);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          Attachment? opened;
          final record = audioRecord();
          await tester.pumpWidget(
            MaterialApp(
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  disableAnimations: true,
                  textScaler: const TextScaler.linear(1.5),
                ),
                child: child!,
              ),
              home: Scaffold(
                body: ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    ToolCard(
                      record: record,
                      artifacts: [audioAttachment],
                      onOpenArtifact: (att) => opened = att,
                    ),
                    ToolCard(
                      record: audioRecord(
                        id: 'tc-audio-failed',
                        status: ToolCallStatus.failed,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.pump();

          // 折叠态右侧摘要展示时长且无溢出。
          expect(find.text('音频 · 00:42'), findsOneWidget);

          // 展开后展示结构化巧月音频面板，无原始 JSON。
          await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('tool-read-media-tc-audio')),
            findsOneWidget,
          );
          expect(find.textContaining('"mimeType"'), findsNothing);
          expect(find.textContaining('audio/wav'), findsOneWidget);

          await tester.tap(find.byKey(const ValueKey('tool-artifact-att-1')));
          await tester.pump();
          expect(opened?.id, 'att-1');

          expect(tester.takeException(), isNull);
        },
      );
    }

    for (final dark in [false, true]) {
      testWidgets(
        'video_metadata 与 video_read 工具卡片在${dark ? '深色' : '浅色'} 320dp 窄屏展示折叠摘要、展开结构化面板、待确认与失败态',
        (tester) async {
          tester.view.physicalSize = const Size(320, 800);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final metaRecord = ToolCallRecord(
            id: 'tc-vmeta',
            runId: 'run-1',
            assistantMessageId: 'msg-1',
            toolName: 'video_metadata',
            arguments: const {'video_id': 'att-v1', 'execution': 'client'},
            channel: ExecutionChannel.app,
            defaultPolicy: ToolPolicy.allow,
            status: ToolCallStatus.succeeded,
            result: jsonEncode({
              'type': 'video_metadata_result',
              'videoId': 'att-v1',
              'name': 'demo.mp4',
              'duration_seconds': 12.4,
              'width': 720,
              'height': 1280,
              'source_fps': 30.0,
              'has_audio': true,
            }),
            createdAt: DateTime(2026),
          );
          final readRecord = ToolCallRecord(
            id: 'tc-vread',
            runId: 'run-1',
            assistantMessageId: 'msg-1',
            toolName: 'video_read',
            arguments: const {
              'video_id': 'att-v1',
              'start_seconds': 0.0,
              'end_seconds': 4.0,
              'modalities': ['frames', 'audio'],
              'frames': {'fps': 1.0},
            },
            channel: ExecutionChannel.app,
            defaultPolicy: ToolPolicy.allow,
            status: ToolCallStatus.succeeded,
            result: jsonEncode({
              'type': 'video_read_result',
              'videoId': 'att-v1',
              'name': 'demo.mp4',
              'start_seconds': 0.0,
              'end_seconds': 4.0,
              'frameCount': 4,
              'hasAudio': true,
              'frames': const [],
            }),
            createdAt: DateTime(2026),
          );
          final awaitingRead = ToolCallRecord(
            id: 'tc-vread-await',
            runId: 'run-1',
            assistantMessageId: 'msg-1',
            toolName: 'video_read',
            arguments: const {
              'video_id': 'att-v1',
              'start_seconds': 4.0,
              'end_seconds': 8.0,
              'modalities': ['frames'],
              'frames': {'fps': 2.0},
            },
            channel: ExecutionChannel.app,
            defaultPolicy: ToolPolicy.ask,
            status: ToolCallStatus.awaitingConfirmation,
            createdAt: DateTime(2026),
          );
          final failedRead = ToolCallRecord(
            id: 'tc-vread-fail',
            runId: 'run-1',
            assistantMessageId: 'msg-1',
            toolName: 'video_read',
            arguments: const {'video_id': 'att-v1'},
            channel: ExecutionChannel.app,
            defaultPolicy: ToolPolicy.allow,
            status: ToolCallStatus.failed,
            result: 'This video has no audio track.',
            createdAt: DateTime(2026),
          );

          await tester.pumpWidget(
            MaterialApp(
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  disableAnimations: true,
                  textScaler: const TextScaler.linear(1.5),
                ),
                child: child!,
              ),
              home: Scaffold(
                body: ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    ToolCard(record: metaRecord),
                    ToolCard(record: readRecord),
                    ToolCard(record: awaitingRead),
                    ToolCard(record: failedRead),
                  ],
                ),
              ),
            ),
          );
          await tester.pump();

          expect(find.text('00:12 · 720×1280'), findsOneWidget);
          expect(find.text('4 帧 · 含音频'), findsOneWidget);

          await tester.tap(find.byKey(const ValueKey('tool-toggle-tc-vmeta')));
          await tester.tap(find.byKey(const ValueKey('tool-toggle-tc-vread')));
          await tester.pumpAndSettle();

          expect(
            find.byKey(const ValueKey('tool-video-read-tc-vmeta')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('tool-video-read-tc-vread')),
            findsOneWidget,
          );
          expect(find.textContaining('duration_seconds'), findsNothing);
          expect(find.textContaining('video_read_result'), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
