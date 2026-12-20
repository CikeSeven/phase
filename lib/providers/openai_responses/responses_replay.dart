import '../../data/models/chat_message.dart';
import '../../data/models/chat_request.dart';
import '../../data/models/tool_arguments_json.dart';
import '../attachment_encoder.dart';
import '../tool_result_images.dart';

/// 按同源模型的输出顺序还原一条消息，独立处理旧记录与跨模型历史。
Future<List<Map<String, dynamic>>> responsesItems(
  ResolvedMessage message,
  RequestAttachmentEncoder attachments,
) async {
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
        final payload = await attachments.encode(attachment);
        if (payload.isAudio) {
          if (payload.metadataTag case final tag?) {
            blocks.add({'type': 'input_text', 'text': tag});
          }
          // 对齐 Codex ContentItem::InputAudio（Responses 协议格式：type + audio_url）。
          blocks.add({'type': 'input_audio', 'audio_url': payload.dataUri});
        } else if (payload.text case final text?) {
          blocks.add({'type': 'input_text', 'text': text});
        }
      case ResolvedVideo(:final attachment):
        if (role == ChatRole.tool) continue;
        blocks.add({
          'type': 'input_text',
          'text': unsupportedProtocolMediaNotice(
            attachment,
            protocolLabel: 'OpenAI Responses',
            isAudio: false,
            modelEnabled: attachments.supportsVideo,
          ),
        });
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
        items.add({
          'type': 'function_call_output',
          'call_id': callId,
          'output': await _responsesToolOutput(part, attachments),
        });
    }
  }
  flush();
  return items;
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

Future<Object> _responsesToolOutput(
  ResolvedToolResult result,
  RequestAttachmentEncoder attachments,
) async {
  final content = toolResultTextWithOmittedImages(result);
  if (!result.hasMedia) return content;

  // Responses 原生支持多模态工具结果（图片与音频）；与元数据归属同一个 call_id，
  // 对齐 Codex FunctionCallOutputContentItem::{InputImage, InputAudio}。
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
    final payload = await attachments.encode(audio);
    if (payload.isAudio) {
      output.add({'type': 'input_audio', 'audio_url': payload.dataUri});
    } else if (payload.text case final text?) {
      output.add({'type': 'input_text', 'text': text});
    }
  }
  for (final video in result.videos) {
    output.add({
      'type': 'input_text',
      'text': unsupportedProtocolMediaNotice(
        video,
        protocolLabel: 'OpenAI Responses',
        isAudio: false,
        modelEnabled: attachments.supportsVideo,
      ),
    });
  }
  return output;
}
