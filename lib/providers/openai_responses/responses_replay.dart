import 'dart:convert';
import 'dart:io';

import '../../core/media/local_media_extractor.dart';
import '../../core/media/media_input_spec.dart';
import '../../data/models/attachment.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/chat_request.dart';
import '../../data/models/tool_arguments_json.dart';
import '../attachment_encoder.dart';
import '../tool_result_images.dart';

/// OpenAI Responses 原生客户端视频读取协议工具名（不作为 `type: "function"` 下发）。
const responsesVideoMetadataToolName = 'video_metadata';
const responsesVideoReadToolName = 'video_read';

/// 单次 Responses 请求构建期间跨消息共享的视频引用与调用类型追踪状态。
class ResponsesReplayState {
  /// 请求中是否包含有效客户端视频引用或历史 `video_read` 调用；仅此时下发 `video_read` 工具。
  bool hasVideoReference = false;

  /// `call_id` → `'video_metadata_call' | 'video_read_call'`，供配对回放对应 output item。
  final Map<String, String> videoCallTypes = {};
}

/// 按同源模型的输出顺序还原一条消息，独立处理旧记录与跨模型历史。
Future<List<Map<String, dynamic>>> responsesItems(
  ResolvedMessage message,
  RequestAttachmentEncoder attachments, {
  ResponsesReplayState? state,
}) async {
  final items = <Map<String, dynamic>>[];
  final role = message.role;
  final assistant = role == ChatRole.assistant;
  final blocks = <Map<String, dynamic>>[];
  Map<String, dynamic>? current;

  void flush() {
    if (blocks.isEmpty) return;
    final id = _itemId(current, 'msg_');
    final phase = current?['phase'];
    final status = current?['status'];
    items.add({
      if (id != null) ...{
        'type': 'message',
        'id': id,
        if (status == 'completed' || status == 'incomplete') 'status': status,
      },
      'role': role == ChatRole.system ? 'developer' : role.name,
      if (phase == 'commentary' || phase == 'final_answer') 'phase': phase,
      'content': [...blocks],
    });
    current = null;
    blocks.clear();
  }

  // 不跨越推理或工具边界合并正文。只在同源回放时使用服务端元数据。
  final replay = assistant && message.sameModel;
  for (final part in replay ? _replayOrder(message.parts) : message.parts) {
    switch (part) {
      case ResolvedText(:final text, :final providerData):
        if (text.isEmpty || role == ChatRole.tool) continue;
        final meta = replay ? providerData : null;
        if (current?['itemOrder'] != meta?['itemOrder'] ||
            current?['outputIndex'] != meta?['outputIndex'] ||
            current?['itemId'] != meta?['itemId']) {
          flush();
        }
        current = meta;
        // 桌面/移动端展示分段的空行不属于服务端 output_text。
        final strip =
            meta?['displaySeparator'] == true && text.startsWith('\n\n');
        blocks.add({
          'type': assistant ? 'output_text' : 'input_text',
          'text': strip ? text.substring(2) : text,
          if (_itemId(meta, 'msg_') != null) 'annotations': const [],
        });
      case ResolvedImage(:final attachment):
        if (role == ChatRole.tool) continue;
        final payload = await attachments.encode(attachment);
        if (payload.isImage) {
          blocks.add({'type': 'input_image', 'image_url': payload.dataUri});
        } else if (payload.text case final text?) {
          blocks.add({'type': 'input_text', 'text': text});
        }
      case ResolvedAudio(:final attachment):
        if (role == ChatRole.tool) continue;
        blocks.addAll(
          await _encodeResponsesAudioBlocks(
            attachment,
            attachments,
            includeMetadataTag: true,
          ),
        );
      case ResolvedVideo(:final attachment):
        if (role == ChatRole.tool) continue;
        final videoBlocks = await _encodeResponsesVideoBlocks(
          attachment,
          attachments,
          state: state,
        );
        blocks.addAll(videoBlocks);
      case ResolvedReasoning(:final text, :final providerData):
        if (!message.sameModel && text.trim().isNotEmpty) {
          blocks.add({
            'type': assistant ? 'output_text' : 'input_text',
            'text': text,
          });
        } else if (replay && providerData?['item'] is Map) {
          flush();
          items.add(Map<String, dynamic>.from(providerData!['item'] as Map));
        }
      case ResolvedToolCall(
        :final callId,
        :final toolName,
        :final arguments,
        :final providerData,
      ):
        flush();
        final videoCallItem = _videoCallReplayItem(
          callId: callId,
          toolName: toolName,
          arguments: arguments,
          providerData: replay ? providerData : null,
        );
        if (videoCallItem != null) {
          final itemType = videoCallItem['type'] as String;
          state?.videoCallTypes[callId] = itemType;
          state?.hasVideoReference = true;
          items.add(videoCallItem);
          continue;
        }
        final id = replay ? _itemId(providerData, 'fc_') : null;
        final status = providerData?['status'];
        items.add({
          'type': 'function_call',
          'id': ?id,
          if (id != null && (status == 'completed' || status == 'incomplete'))
            'status': status,
          'call_id': callId,
          'name': toolName,
          'arguments': encodeToolArguments(
            arguments,
            replay ? part.originalArgumentsJson : null,
          ),
        });
      case ResolvedToolResult(:final callId):
        flush();
        final videoCallType =
            state?.videoCallTypes[callId] ?? _inferVideoCallType(part.content);
        if (videoCallType == 'video_metadata_call') {
          state?.hasVideoReference = true;
          items.add(_videoMetadataCallOutputItem(callId, part));
          continue;
        }
        if (videoCallType == 'video_read_call') {
          state?.hasVideoReference = true;
          items.add(await _videoReadCallOutputItem(callId, part, attachments));
          continue;
        }
        final (output, trailingVideoRefs) = await _responsesToolOutput(
          part,
          attachments,
          state: state,
        );
        items.add({
          'type': 'function_call_output',
          'call_id': callId,
          'output': output,
        });
        if (trailingVideoRefs.isNotEmpty) {
          items.add({'role': 'user', 'content': trailingVideoRefs});
        }
    }
  }
  flush();
  return items;
}

/// 将音频附件编码为 OpenAI Responses `input_audio` 块：
/// - WAV/MP3/M4A/WebM/OGG 且 data URL <= 50 MiB 直接内联；
/// - FLAC/AAC 或超限 WAV 自动通过 [LocalMediaExtractor.transcodeAudioToWav] 转为 24 kHz 单声道 WAV；
/// - 转换失败或仍超限时保留路径标签与明确提示，避免上游 400。
Future<List<Map<String, dynamic>>> _encodeResponsesAudioBlocks(
  Attachment attachment,
  RequestAttachmentEncoder attachments, {
  required bool includeMetadataTag,
}) async {
  final payload = await attachments.encode(attachment);
  if (!payload.isAudio) {
    final text = payload.text;
    if (text == null || text.isEmpty) return const [];
    return [
      {'type': 'input_text', 'text': text},
    ];
  }
  final blocks = <Map<String, dynamic>>[];
  if (includeMetadataTag && payload.metadataTag != null) {
    blocks.add({'type': 'input_text', 'text': payload.metadataTag!});
  }
  final nativeMime = isOpenAiResponsesNativeAudioMime(payload.mimeType);
  if (nativeMime && payload.dataUri.length <= maxResponsesAudioDataUrlBytes) {
    blocks.add({'type': 'input_audio', 'audio_url': payload.dataUri});
    return blocks;
  }
  // 非原生容器（如 FLAC / AAC）或超大容器自动转为 24 kHz 单声道 WAV 再内联。
  final transcoded = await LocalMediaExtractor.transcodeAudioToWav(
    attachment.localPath,
  );
  final wavBytes = transcoded.wavBytes;
  if (wavBytes != null && wavBytes.isNotEmpty) {
    final dataUri = 'data:audio/wav;base64,${base64Encode(wavBytes)}';
    if (dataUri.length <= maxResponsesAudioDataUrlBytes) {
      blocks.add({'type': 'input_audio', 'audio_url': dataUri});
      return blocks;
    }
  }
  final reason = !nativeMime
      ? '[音频已省略：OpenAI Responses 协议不支持直接内联 ${payload.mimeType}，且本地自动转码失败${transcoded.errorMessage == null ? '' : '（${transcoded.errorMessage}）'}]'
      : '[音频已省略：音频 data URL 超过 ${formatMediaBytes(maxResponsesAudioDataUrlBytes)} 协议上限]';
  blocks.add({'type': 'input_text', 'text': reason});
  return blocks;
}

/// 将用户消息中的视频附件编码为 OpenAI Responses 客户端 `input_video_reference`（不整包 base64 编码）。
Future<List<Map<String, dynamic>>> _encodeResponsesVideoBlocks(
  Attachment attachment,
  RequestAttachmentEncoder attachments, {
  ResponsesReplayState? state,
}) async {
  final pathTag = attachment.isPathReference
      ? '<attached_video name="${_xmlEscape(attachment.name)}" '
            'path="${_xmlEscape(attachment.localPath)}" '
            'mime="${_xmlEscape(attachment.mimeType)}" '
            'size="${formatMediaBytes(attachment.size)}" />'
      : null;
  if (!attachments.supportsVideo) {
    return [
      {'type': 'input_text', 'text': pathTag ?? '[视频已省略：当前模型未开启视频输入]'},
    ];
  }
  final file = File(attachment.localPath);
  final exists = await file.exists();
  if (!exists) {
    final notice = pathTag == null ? '[视频文件已丢失]' : '$pathTag\n[视频文件已丢失]';
    return [
      {'type': 'input_text', 'text': notice},
    ];
  }
  final length = await file.length();
  if (length <= 0) {
    final notice = pathTag == null
        ? '[视频已省略：视频内容为空]'
        : '$pathTag\n[视频已省略：视频内容为空]';
    return [
      {'type': 'input_text', 'text': notice},
    ];
  }
  state?.hasVideoReference = true;
  final videoId = responsesVideoIdForAttachment(attachment.id);
  return [
    if (pathTag != null) {'type': 'input_text', 'text': pathTag},
    {
      'type': 'input_video_reference',
      'execution': 'client',
      'video_id': videoId,
    },
  ];
}

Map<String, dynamic>? _videoCallReplayItem({
  required String callId,
  required String toolName,
  required Map<String, dynamic> arguments,
  required Map<String, dynamic>? providerData,
}) {
  final rawItem = providerData?['item'];
  if (rawItem is Map) {
    final type = rawItem['type'];
    if (type == 'video_metadata_call' || type == 'video_read_call') {
      final copy = Map<String, dynamic>.from(rawItem);
      copy['execution'] = copy['execution'] ?? 'client';
      copy['call_id'] = copy['call_id'] ?? callId;
      if (type == 'video_read_call') {
        copy['status'] = 'completed';
      }
      return copy;
    }
  }
  if (toolName == responsesVideoMetadataToolName) {
    return {
      'type': 'video_metadata_call',
      'id': 'vm_$callId',
      'call_id': callId,
      'execution': 'client',
      if (arguments['video_id'] is String) 'video_id': arguments['video_id'],
    };
  }
  if (toolName == responsesVideoReadToolName) {
    return {
      'type': 'video_read_call',
      'id': 'vr_$callId',
      'call_id': callId,
      'execution': 'client',
      'status': 'completed',
      if (arguments['video_id'] is String) 'video_id': arguments['video_id'],
      if (arguments['start_seconds'] is num)
        'start_seconds': (arguments['start_seconds'] as num).toDouble(),
      if (arguments['end_seconds'] is num)
        'end_seconds': (arguments['end_seconds'] as num).toDouble(),
      if (arguments['modalities'] is List)
        'modalities': arguments['modalities'],
      if (arguments['frames'] is Map) 'frames': arguments['frames'],
      if (arguments['compression'] is num)
        'compression': (arguments['compression'] as num).toDouble(),
    };
  }
  return null;
}

String? _inferVideoCallType(String content) {
  final trimmed = content.trim();
  if (!trimmed.startsWith('{')) return null;
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map<String, dynamic>) return null;
    return switch (decoded['type']) {
      'video_metadata_result' ||
      'video_metadata_error' => 'video_metadata_call',
      'video_read_result' || 'video_read_error' => 'video_read_call',
      _ => null,
    };
  } on FormatException {
    return null;
  }
}

Map<String, dynamic> _videoMetadataCallOutputItem(
  String callId,
  ResolvedToolResult result,
) {
  Object output = result.content.trim().isEmpty
      ? 'Unable to read video metadata.'
      : result.content;
  try {
    final decoded = jsonDecode(result.content);
    if (decoded is Map<String, dynamic>) {
      if (decoded['type'] == 'video_metadata_result') {
        final duration = (decoded['duration_seconds'] as num?)?.toDouble();
        final width = (decoded['width'] as num?)?.toInt();
        final height = (decoded['height'] as num?)?.toInt();
        final sourceFps = (decoded['source_fps'] as num?)?.toDouble();
        final hasAudio = decoded['has_audio'] as bool?;
        if (duration != null &&
            width != null &&
            height != null &&
            hasAudio != null) {
          output = {
            'duration_seconds': duration,
            'width': width,
            'height': height,
            'source_fps': ?sourceFps,
            'has_audio': hasAudio,
          };
        }
      } else if (decoded['diagnostic'] is String &&
          (decoded['diagnostic'] as String).isNotEmpty) {
        output = decoded['diagnostic'] as String;
      }
    }
  } on FormatException {
    // 透传诊断文本。
  }
  return {
    'type': 'video_metadata_call_output',
    'execution': 'client',
    'call_id': callId,
    'output': output,
  };
}

Future<Map<String, dynamic>> _videoReadCallOutputItem(
  String callId,
  ResolvedToolResult result,
  RequestAttachmentEncoder attachments,
) async {
  Object output = result.content.trim().isEmpty
      ? 'The decoder could not read this interval.'
      : result.content;
  try {
    final decoded = jsonDecode(result.content);
    if (decoded is Map<String, dynamic>) {
      if (decoded['type'] == 'video_read_result') {
        final imageById = {for (final img in result.images) img.id: img};
        final audioById = {for (final aud in result.audios) aud.id: aud};
        final framesOut = <Map<String, dynamic>>[];
        final rawFrames = decoded['frames'];
        if (rawFrames is List) {
          for (final entry in rawFrames.whereType<Map>()) {
            final ts = (entry['timestamp_seconds'] as num?)?.toDouble();
            final artId = entry['artifactId'] as String?;
            final att = artId == null ? null : imageById[artId];
            if (ts == null || att == null) continue;
            final payload = await attachments.encode(att);
            if (!payload.isImage) continue;
            framesOut.add({
              'timestamp_seconds': ts,
              'image_url': payload.dataUri,
            });
          }
        }
        Map<String, dynamic>? audioOut;
        final rawAudio = decoded['audio'];
        if (rawAudio is Map) {
          final startSec = (rawAudio['start_seconds'] as num?)?.toDouble();
          final artId = rawAudio['artifactId'] as String?;
          final att = artId == null ? null : audioById[artId];
          if (startSec != null && att != null) {
            final payload = await attachments.encode(att);
            if (payload.isAudio) {
              audioOut = {
                'start_seconds': startSec,
                'audio_url': payload.dataUri,
              };
            }
          }
        }
        if (framesOut.isNotEmpty || audioOut != null) {
          output = {
            if (framesOut.isNotEmpty) 'frames': framesOut,
            'audio': ?audioOut,
          };
        } else {
          // 历史视频抽帧已被视觉/媒体预算裁剪或产物文件丢失，降级为诊断字符串保证协议合法。
          output = 'Earlier video frames/audio were omitted from context budget. Re-read the interval if needed.';
        }
      } else if (decoded['diagnostic'] is String &&
          (decoded['diagnostic'] as String).isNotEmpty) {
        output = decoded['diagnostic'] as String;
      }
    }
  } on FormatException {
    // 透传诊断文本。
  }
  return {
    'type': 'video_read_call_output',
    'execution': 'client',
    'call_id': callId,
    'status': 'completed',
    'output': output,
  };
}

String? _itemId(Map<String, dynamic>? data, String prefix) {
  final id = data?['itemId'];
  return id is String &&
          id.startsWith(prefix) &&
          id.length <= 64 &&
          RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id)
      ? id
      : null;
}

/// 流式首现顺序可能和最终 output 不一致（尤其是只有 completed 快照时）。
/// 仅对索引齐全的同一助手消息重排；旧库沿用原顺序。
Iterable<ResolvedPart> _replayOrder(List<ResolvedPart> parts) {
  final indexed = <({int output, int content, int order, ResolvedPart part})>[];
  for (final (order, part) in parts.indexed) {
    final data = switch (part) {
      ResolvedReasoning(:final providerData) => providerData,
      ResolvedText(:final providerData) => providerData,
      ResolvedToolCall(:final providerData) => providerData,
      _ => null,
    };
    // 公开摘要已包含在完整的推理 item 里。
    if (part is ResolvedReasoning && data?['item'] == null) continue;
    final index = data?['outputIndex'];
    if (index is! int) return parts;
    final content = data?['contentIndex'];
    indexed.add((
      output: index,
      content: content is int ? content : 0,
      order: order,
      part: part,
    ));
  }
  indexed.sort((a, b) {
    final result = a.output.compareTo(b.output);
    if (result != 0) return result;
    final content = a.content.compareTo(b.content);
    return content != 0 ? content : a.order.compareTo(b.order);
  });
  return indexed.map((entry) => entry.part);
}

Future<(Object output, List<Map<String, dynamic>> trailingVideoRefs)>
_responsesToolOutput(
  ResolvedToolResult result,
  RequestAttachmentEncoder attachments, {
  ResponsesReplayState? state,
}) async {
  final content = toolResultTextWithOmittedImages(result);
  if (!result.hasMedia) return (content, const <Map<String, dynamic>>[]);

  // Responses 原生支持多模态工具结果（图片与音频）；视频按 OpenAI 规范经紧随其后的 user 消息
  // 以 client-side `input_video_reference` 挂载，供模型通过 `video_read` 按需采样。
  final output = <Map<String, dynamic>>[
    {'type': 'input_text', 'text': content},
  ];
  for (final image in result.images) {
    final payload = await attachments.encode(image);
    if (payload.isImage) {
      output.add({'type': 'input_image', 'image_url': payload.dataUri});
    } else if (payload.text case final text?) {
      output.add({'type': 'input_text', 'text': text});
    }
  }
  for (final audio in result.audios) {
    output.addAll(
      await _encodeResponsesAudioBlocks(
        audio,
        attachments,
        includeMetadataTag: false,
      ),
    );
  }
  final trailingVideoRefs = <Map<String, dynamic>>[];
  for (final video in result.videos) {
    if (!attachments.supportsVideo) {
      output.add({'type': 'input_text', 'text': '[视频已省略：当前模型未开启视频输入]'});
      continue;
    }
    final file = File(video.localPath);
    if (!await file.exists() || await file.length() <= 0) {
      output.add({'type': 'input_text', 'text': '[视频文件已丢失或为空]'});
      continue;
    }
    state?.hasVideoReference = true;
    final videoId = responsesVideoIdForAttachment(video.id);
    trailingVideoRefs.add({
      'type': 'input_text',
      'text':
          '工具已载入视频「${video.name}」（video_id: $videoId），请通过 video_read 工具按需查看画面与音轨。',
    });
    trailingVideoRefs.add({
      'type': 'input_video_reference',
      'execution': 'client',
      'video_id': videoId,
    });
  }
  return (output, trailingVideoRefs);
}

String _xmlEscape(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
