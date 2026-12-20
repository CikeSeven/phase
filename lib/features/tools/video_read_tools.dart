import 'dart:convert';
import 'dart:io';

import '../../../core/media/local_media_extractor.dart';
import '../../../core/media/media_input_spec.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../../../providers/openai_responses/responses_replay.dart';
import 'tool.dart';

/// OpenAI Responses 原生客户端视频元数据探测工具（对应 `video_metadata_call`）。
///
/// 职责边界：
/// - 输入：服务端下发的 `video_id`（仅在当前会话已登记附件中查找，绝不打开模型任意路径）；
/// - 输出：结构化视频元数据 JSON（供 `responses_replay.dart` 还原为 `video_metadata_call_output`）；
/// - 副作用：无文件写入，仅只读探测本地视频头信息。
class VideoMetadataTool extends Tool {
  const VideoMetadataTool();

  static const toolName = responsesVideoMetadataToolName;

  @override
  String get name => toolName;

  @override
  String get description =>
      '探测会话视频附件的时长、分辨率、帧率与音轨元数据（OpenAI Responses 客户端视频协议）。';

  @override
  String? get promptSnippet => null;

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'additionalProperties': true,
  };

  @override
  ToolSource get source => ToolSource(
    kind: ToolSourceKind.builtIn,
    id: 'builtIn',
    originalName: name,
    effectClass: ToolEffectClass.readOnly,
    definitionRevision: definitionDigest([name, description, inputSchema]),
  );

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  String describeAction(Map<String, dynamic> arguments) => '读取视频元数据';

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    cancellation.throwIfCancelled();
    final videoId = (arguments['video_id'] as String?)?.trim() ?? '';
    final attachment = _resolveVideoAttachment(context.attachments, videoId);
    if (attachment == null) {
      return ToolOutcome.failure(
        'Unknown video_id "$videoId". Only videos attached in this conversation can be read.',
        errorCode: 'videoNotFound',
      );
    }
    if (!await File(attachment.localPath).exists()) {
      return const ToolOutcome.failure(
        'The referenced video file no longer exists on disk.',
        errorCode: 'videoMissing',
      );
    }
    try {
      final meta = await LocalMediaExtractor.probeVideoMetadata(
        attachment.localPath,
      );
      cancellation.throwIfCancelled();
      return ToolOutcome.success(
        jsonEncode({
          'type': 'video_metadata_result',
          'videoId': videoId,
          'name': attachment.name,
          ...meta.toOpenAiOutput(),
        }),
      );
    } on Object catch (error) {
      if (cancellation.isCancelled) rethrow;
      return ToolOutcome.failure(
        'Cannot decode video metadata: $error',
        errorCode: 'videoMetadataFailed',
      );
    }
  }
}

/// OpenAI Responses 原生客户端视频分段读取工具（对应 `video_read_call`）。
///
/// 职责边界：
/// - 输入：`video_id`、起止时间区间 `[start_seconds, end_seconds)`、`modalities`（`frames`/`audio`）及采样选项；
/// - 输出：紧凑 JSON 元数据 + 登记进 [ToolStorage] 的 JPEG 帧与 24 kHz 单声道 WAV 产物 ID；
/// - 副作用：在会话产物目录保存本次抽取的帧图与音轨切片，避免 SQLite 写入大段 base64。
class VideoReadTool extends Tool {
  const VideoReadTool();

  static const toolName = responsesVideoReadToolName;

  @override
  String get name => toolName;

  @override
  String get description =>
      '按时间区间、帧率、裁剪缩放与音轨选项从会话视频附件中抽取画面与音频（OpenAI Responses 客户端视频协议）。';

  @override
  String? get promptSnippet => null;

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'additionalProperties': true,
  };

  @override
  ToolSource get source => ToolSource(
    kind: ToolSourceKind.builtIn,
    id: 'builtIn',
    originalName: name,
    effectClass: ToolEffectClass.readOnly,
    definitionRevision: definitionDigest([name, description, inputSchema]),
  );

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final start = (arguments['start_seconds'] as num?)?.toDouble();
    final end = (arguments['end_seconds'] as num?)?.toDouble();
    if (start != null && end != null) {
      return '读取视频 ${formatMediaDuration(start)}–${formatMediaDuration(end)}';
    }
    return '读取视频片段';
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    cancellation.throwIfCancelled();
    final videoId = (arguments['video_id'] as String?)?.trim() ?? '';
    final attachment = _resolveVideoAttachment(context.attachments, videoId);
    if (attachment == null) {
      return ToolOutcome.failure(
        'Unknown video_id "$videoId". Only videos attached in this conversation can be read.',
        errorCode: 'videoNotFound',
      );
    }
    if (!await File(attachment.localPath).exists()) {
      return const ToolOutcome.failure(
        'The referenced video file no longer exists on disk.',
        errorCode: 'videoMissing',
      );
    }

    final start = (arguments['start_seconds'] as num?)?.toDouble();
    final end = (arguments['end_seconds'] as num?)?.toDouble();
    if (start == null || end == null || !start.isFinite || !end.isFinite) {
      return const ToolOutcome.failure(
        'Specify a finite start_seconds and end_seconds.',
        errorCode: 'invalidInterval',
      );
    }

    final rawModalities = arguments['modalities'];
    final modes = rawModalities is List
        ? rawModalities.whereType<String>().toSet()
        : <String>{};
    final rawFrames = arguments['frames'];
    final includeFrames = modes.contains('frames') || rawFrames is Map;
    final includeAudio = modes.contains('audio');
    if (!includeFrames && !includeAudio) {
      return const ToolOutcome.failure(
        'Specify at least one modality ("frames" or "audio").',
        errorCode: 'invalidModalities',
      );
    }

    double? fps;
    VideoFrameCrop? crop;
    VideoFrameSize? size;
    if (includeFrames) {
      if (rawFrames is Map) {
        fps = (rawFrames['fps'] as num?)?.toDouble() ?? 1.0;
        final rawCrop = rawFrames['crop'];
        if (rawCrop is Map) {
          final cx = (rawCrop['x'] as num?)?.toInt();
          final cy = (rawCrop['y'] as num?)?.toInt();
          final cw = (rawCrop['width'] as num?)?.toInt();
          final ch = (rawCrop['height'] as num?)?.toInt();
          if (cx != null && cy != null && cw != null && ch != null) {
            crop = VideoFrameCrop(x: cx, y: cy, width: cw, height: ch);
          }
        }
        final rawSize = rawFrames['size'];
        if (rawSize is Map) {
          final sw = (rawSize['width'] as num?)?.toInt();
          final sh = (rawSize['height'] as num?)?.toInt();
          if (sw != null && sh != null) {
            size = VideoFrameSize(width: sw, height: sh);
          }
        }
      } else {
        fps = 1.0;
      }
    }

    final extracted = await LocalMediaExtractor.extractVideoSegment(
      attachment.localPath,
      VideoSegmentReadOptions(
        startSeconds: start,
        endSeconds: end,
        includeFrames: includeFrames,
        fps: fps,
        crop: crop,
        size: size,
        includeAudio: includeAudio,
      ),
    );
    cancellation.throwIfCancelled();

    if (extracted.errorMessage != null && !extracted.hasMedia) {
      return ToolOutcome.failure(
        extracted.errorMessage!,
        errorCode: 'videoReadFailed',
      );
    }
    if (!extracted.hasMedia) {
      return const ToolOutcome.failure(
        'No frames or audio could be extracted for this interval.',
        errorCode: 'videoReadEmpty',
      );
    }

    final artifactIds = <String>[];
    final frameRefs = <Map<String, dynamic>>[];
    for (var i = 0; i < extracted.frames.length; i++) {
      cancellation.throwIfCancelled();
      final frame = extracted.frames[i];
      final att = await context.storage.registerBytes(
        conversationId: context.conversationId,
        name: 'video_frame_${i.toString().padLeft(3, '0')}.jpg',
        mimeType: 'image/jpeg',
        bytes: frame.jpegBytes,
      );
      artifactIds.add(att.id);
      frameRefs.add({
        'timestamp_seconds': frame.timestampSeconds,
        'artifactId': att.id,
      });
    }

    Map<String, dynamic>? audioRef;
    if (extracted.audio case final audio?) {
      cancellation.throwIfCancelled();
      final att = await context.storage.registerBytes(
        conversationId: context.conversationId,
        name: 'video_audio.wav',
        mimeType: 'audio/wav',
        bytes: audio.wavBytes,
      );
      artifactIds.add(att.id);
      audioRef = {'start_seconds': audio.startSeconds, 'artifactId': att.id};
    }

    return ToolOutcome.success(
      jsonEncode({
        'type': 'video_read_result',
        'videoId': videoId,
        'name': attachment.name,
        'start_seconds': start,
        'end_seconds': end,
        'fps': ?fps,
        'frameCount': frameRefs.length,
        'hasAudio': audioRef != null,
        'frames': frameRefs,
        'audio': ?audioRef,
      }),
      artifacts: artifactIds,
    );
  }
}

Attachment? _resolveVideoAttachment(
  List<Attachment> attachments,
  String videoId,
) {
  if (videoId.isEmpty) return null;
  for (final att in attachments) {
    if (!att.isVideo) continue;
    if (att.id == videoId || responsesVideoIdForAttachment(att.id) == videoId) {
      return att;
    }
  }
  return null;
}
