import '../../data/models/api_protocol.dart';
import '../usage_decoder.dart';
import '../../data/models/token_usage.dart';

import 'dart:convert';

import '../../data/models/chat_chunk.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/chat_request.dart';
import '../../data/models/provider_gateway.dart';
import '../../data/models/reasoning_effort.dart';
import '../attachment_encoder.dart';
import '../tool_result_images.dart';
import '../dio_failure_mapper.dart';
import '../native_search_block.dart';
import '../part_assembler.dart';
import '../sse_transport.dart';

/// 构造 Google Generative AI（streamGenerateContent）请求体。
///
/// 固定 system 消息进入 systemInstruction；宿主动态状态以 user 文本留在原位。
/// 推理等级映射 `generationConfig.thinkingConfig.thinkingBudget`
/// （off → 0；Gemini 2.x 支持以 0 关闭思考）；模型不支持推理时不下发。
Future<Map<String, dynamic>> buildGooglePayload(
  ChatRequest request, {
  bool supportsImages = true,
  bool supportsAudio = false,
  bool supportsVideo = false,
  bool supportsReasoning = true,
}) async {
  final attachments = RequestAttachmentEncoder(
    supportsImages: supportsImages,
    supportsAudio: supportsAudio,
    supportsVideo: supportsVideo,
  );
  final multimodalToolResults = _supportsMultimodalFunctionResponse(
    request.modelId,
  );
  // Google 的合成调用 ID 会跨响应重复，配对只能使用当时最近的调用轮。
  final toolNames = <String, String>{};

  final contents = <Map<String, dynamic>>[];
  var previousWasTool = false;
  final resolved = multimodalToolResults
      ? request.messages
      : expandToolResultImages(request.messages);
  for (final message in resolved) {
    // 所有历史消息中的 system（含运行态与重试通知）均留在原位按 user 投影，避免改写顶层 systemInstruction 击穿缓存。
    for (final call in message.parts.whereType<ResolvedToolCall>()) {
      toolNames[call.callId] = call.toolName;
    }
    final parts = await _googleParts(
      message,
      attachments,
      toolNames,
      multimodalToolResults: multimodalToolResults,
    );
    if (message.role == ChatRole.tool && previousWasTool) {
      (contents.last['parts'] as List).addAll(parts);
      continue;
    }
    final role = message.role == ChatRole.assistant ? 'model' : 'user';
    // 连续的非工具 user 消息（如空占位撤回后的引导消息、图片观察后紧跟引导）合并为同一 user 轮次，
    // 同时保留 functionResponse 轮次与普通 user 轮次的边界，避免污染 Gemini 2.x 的结果轮。
    if (role == 'user' &&
        message.role != ChatRole.tool &&
        !previousWasTool &&
        contents.isNotEmpty &&
        contents.last['role'] == 'user') {
      if (parts.isNotEmpty) {
        final existing = contents.last['parts'] as List<Map<String, dynamic>>;
        if (existing.length == 1 &&
            existing.single.length == 1 &&
            existing.single['text'] == '') {
          existing.clear();
        }
        existing.addAll(parts);
      }
      continue;
    }
    previousWasTool = message.role == ChatRole.tool;
    contents.add({
      'role': role,
      // Gemini 拒绝空 parts；没有内容时保留一个可变空文本占位，允许后续 tool 结果追加。
      'parts': parts.isEmpty
          ? <Map<String, dynamic>>[
              <String, dynamic>{'text': ''},
            ]
          : parts,
    });
  }

  final tools = <Map<String, dynamic>>[
    if (request.tools.isNotEmpty)
      {
        'functionDeclarations': [
          for (final tool in request.tools)
            {
              'name': tool.name,
              'description': tool.description,
              'parameters': tool.inputSchema,
            },
        ],
      },
    if (request.nativeSearch?.strategy == NativeSearchStrategy.googleSearch)
      {'google_search': <String, dynamic>{}},
  ];

  final system = _systemText(request);
  final payload = <String, dynamic>{
    'contents': contents,
    if (system.isNotEmpty)
      'systemInstruction': {
        'parts': [
          {'text': system},
        ],
      },
    'generationConfig': {
      if (supportsReasoning)
        'thinkingConfig': {
          'thinkingBudget': switch (request.reasoningEffort) {
            ReasoningEffort.off => 0,
            ReasoningEffort.low => 1024,
            ReasoningEffort.medium => 8192,
            ReasoningEffort.high => 24576,
            ReasoningEffort.xhigh => 49152,
            ReasoningEffort.max => 98304,
          },
          if (request.reasoningEffort != ReasoningEffort.off)
            'includeThoughts': true,
        },
      if (request.temperature != null) 'temperature': request.temperature,
      if (request.topP != null) 'topP': request.topP,
      if (request.maxOutputTokens != null)
        'maxOutputTokens': request.maxOutputTokens,
    },
    // 未开放工具且未启用原生搜索时不下发 tools 字段。
    if (tools.isNotEmpty) 'tools': tools,
  };
  return mergeExtraBody(payload, request.extraBody);
}

// Gemini 3+ 支持 functionResponse.parts；2.x 和无法识别的别名保留
// 原有图片观察路径，不猜测网关能力，也不在请求失败后切换格式。
bool _supportsMultimodalFunctionResponse(String modelId) {
  final version = RegExp(r'^gemini-(\d+)(?:[.-]|$)').firstMatch(modelId);
  return version != null && (int.tryParse(version.group(1)!) ?? 0) >= 3;
}

Future<List<Map<String, dynamic>>> _googleParts(
  ResolvedMessage message,
  RequestAttachmentEncoder attachments,
  Map<String, String> toolNames, {
  required bool multimodalToolResults,
}) async {
  final parts = <Map<String, dynamic>>[];
  for (final part in message.parts) {
    switch (part) {
      case ResolvedText(:final text):
        if (text.isNotEmpty) parts.add({'text': text});
      case ResolvedImage(:final attachment):
        final payload = await attachments.encode(attachment);
        if (payload.isImage) {
          parts.add({
            'inline_data': {
              'mime_type': payload.mimeType,
              'data': payload.base64Data,
            },
          });
        } else if (payload.text case final text?) {
          parts.add({'text': text});
        }
      case ResolvedAudio(:final attachment):
        final payload = await attachments.encode(attachment);
        if (payload.isAudio) {
          if (payload.metadataTag case final tag?) {
            parts.add({'text': tag});
          }
          parts.add({
            'inline_data': {
              'mime_type': payload.mimeType,
              'data': payload.base64Data,
            },
          });
        } else if (payload.text case final text?) {
          parts.add({'text': text});
        }
      case ResolvedVideo(:final attachment):
        final payload = await attachments.encode(attachment);
        if (payload.isVideo) {
          if (payload.metadataTag case final tag?) {
            parts.add({'text': tag});
          }
          parts.add({
            'inline_data': {
              'mime_type': payload.mimeType,
              'data': payload.base64Data,
            },
          });
        } else if (payload.text case final text?) {
          parts.add({'text': text});
        }
      case ResolvedToolCall(
        :final callId,
        :final toolName,
        :final arguments,
        :final providerData,
      ):
        parts.add({
          'functionCall': {
            if (multimodalToolResults) 'id': callId,
            'name': toolName,
            'args': arguments,
          },
          if (message.sameModel && providerData?['thoughtSignature'] is String)
            'thoughtSignature': providerData!['thoughtSignature'],
        });
      case ResolvedToolResult(:final callId, :final isError):
        final mediaParts = <Map<String, dynamic>>[];
        final text = StringBuffer(toolResultTextWithOmittedImages(part));
        if (multimodalToolResults) {
          for (final media in [
            ...part.images,
            ...part.audios,
            ...part.videos,
          ]) {
            final payload = await attachments.encode(media);
            if (payload.isImage || payload.isAudio || payload.isVideo) {
              mediaParts.add({
                'inlineData': {
                  'mimeType': payload.mimeType,
                  'data': payload.base64Data,
                },
              });
            } else if (payload.text case final notice?) {
              // FunctionResponsePart 只接受媒体，不把占位文字伪装成媒体 part。
              if (text.isNotEmpty) text.write('\n');
              text.write(notice);
            }
          }
        }
        parts.add({
          'functionResponse': {
            if (multimodalToolResults) 'id': callId,
            'name': toolNames[callId] ?? callId,
            'response': isError
                ? {'error': text.toString()}
                : {'result': text.toString()},
            if (mediaParts.isNotEmpty) 'parts': mediaParts,
          },
        });
      case ResolvedReasoning():
        // 公开思考摘要不回传：Gemini 只用 functionCall 上的签名状态延续上下文。
        break;
    }
  }
  return parts;
}

/// 顶层 systemInstruction 仅承载稳定的 request.systemPrompt；消息流中的 system 通知留在原位，守住前缀缓存。
String _systemText(ChatRequest request) => request.systemPrompt;

/// Google Generative AI 的 SSE 解析：每个 data 块是一个
/// GenerateContentResponse JSON；`thought: true` 的 part 是公开思考。
abstract final class GoogleSseDecoder {
  /// 独立解析单个 data 载荷并收口，用于报文级测试与诊断。
  static List<ChatChunk> parseEvent(String data) {
    final decoder = _GoogleStreamDecoder();
    final chunks = decoder.parse(data);
    // 畸形的载荷不是协议事件：既不产出内容，也不收口。
    if (!decoder.sawEvent) return const [];
    return [...chunks, ...decoder.finish(complete: true)];
  }

  /// 把 HTTP 响应字节流解码为类型化事件流。
  ///
  static Stream<ChatChunk> decode(Stream<List<int>> byteStream) async* {
    final decoder = _GoogleStreamDecoder();
    await for (final data in decodeSseDataLines(byteStream)) {
      for (final chunk in decoder.parse(data)) {
        yield chunk;
      }
      if (decoder.isDone) return;
    }
    for (final chunk in decoder.finish()) {
      yield chunk;
    }
  }
}

class _GoogleStreamDecoder {
  _GoogleStreamDecoder() {
    _parts = PartAssembler(_out.add);
  }

  final _out = <ChatChunk>[];
  late final PartAssembler _parts;

  /// functionCall 在响应内的序号；Gemini 不给块编号，按出现顺序编号。
  var _toolIndex = 0;
  final _usageDecoder = UsageDecoder(ApiProtocol.googleGenerativeAi);
  NativeSearchBlockState? _grounding;
  static const _groundingKey = 'grounding';
  var _terminated = false;
  var _sawEvent = false;
  var _finished = false;
  bool _normalFinish = false;
  var _truncated = false;

  bool get isDone => _terminated || _finished;

  /// 本次解析是否识别出一个协议事件（单事件解析据此决定是否收口）。
  bool get sawEvent => _sawEvent;

  /// 解析一个 data 载荷，返回本次产生的事件（可能为空）。
  List<ChatChunk> parse(String data) {
    if (isDone) return const [];
    final Object? decoded;
    try {
      decoded = jsonDecode(data);
    } on FormatException {
      return const [];
    }
    if (decoded is! Map<String, dynamic>) return const [];
    _sawEvent = true;
    final responseModel = decoded['modelVersion'];
    if (responseModel is String && responseModel.isNotEmpty) {
      _out.add(ResponseModel(responseModel));
    }

    if (decoded['error'] is Map<String, dynamic>) {
      // 协议明确的错误字段是唯一分类依据。
      _terminated = true;
      _out.add(ResponseError(error: mapProtocolError(decoded)));
      return _drain();
    }

    _acceptUsage(decoded['usageMetadata']);
    final candidates = decoded['candidates'];
    if (candidates is List && candidates.isNotEmpty) {
      final candidate = candidates.first;
      if (candidate is Map<String, dynamic>) _parseCandidate(candidate);
    }
    return _drain();
  }

  /// 响应收口：补齐未结束的块，产出 usage 与 ResponseEnd。
  List<ChatChunk> finish({TokenUsage? usage, bool? complete}) {
    if (isDone) return const [];
    _finished = true;
    _parts.finish(
      usage: usage,
      complete: complete ?? _normalFinish,
      truncated: _truncated,
    );
    return _drain();
  }

  void _parseCandidate(Map<String, dynamic> candidate) {
    final content = candidate['content'];
    if (content is Map<String, dynamic>) {
      final parts = content['parts'];
      if (parts is List) {
        for (final part in parts) {
          if (part is Map<String, dynamic>) _parsePart(part);
        }
      }
    }
    _parseGrounding(candidate['groundingMetadata']);
    if (candidate['finishReason'] case final String reason) {
      _normalFinish = reason == 'STOP';
      _truncated = reason == 'MAX_TOKENS';
    }
  }

  void _parseGrounding(Object? value) {
    if (value is! Map<String, dynamic>) return;
    final queries = <String>[];
    final rawQueries = value['webSearchQueries'];
    if (rawQueries is List) {
      for (final q in rawQueries) {
        if (q is String && q.trim().isNotEmpty) queries.add(q);
      }
    }
    final chunks = <(String, String?)>[];
    final rawChunks = value['groundingChunks'];
    if (rawChunks is List) {
      for (final chunk in rawChunks) {
        if (chunk is! Map) continue;
        final web = chunk['web'];
        if (web is! Map) continue;
        final uri = web['uri'] is String
            ? web['uri'] as String
            : (web['url'] is String ? web['url'] as String : null);
        if (uri == null || uri.trim().isEmpty) continue;
        final title = web['title'] is String ? web['title'] as String : null;
        chunks.add((uri, title));
      }
    }
    if (queries.isEmpty && chunks.isEmpty) return;
    final state = _grounding ??= NativeSearchBlockState(status: 'completed');
    for (final q in queries) {
      state.addQuery(q);
    }
    for (final (uri, title) in chunks) {
      state.addSource(url: uri, title: title);
    }
    if (state.hasContent && state.shouldEmit) {
      _parts.provider(
        _groundingKey,
        protocol: 'google_generative_ai',
        data: state.takeSnapshot(),
      );
    }
  }

  void _parsePart(Map<String, dynamic> part) {
    final text = part['text'];
    if (text is String && text.isNotEmpty) {
      if (part['thought'] == true) {
        _parts.reasoning(0, text);
      } else {
        _parts.text(0, text);
      }
      return;
    }

    final call = part['functionCall'];
    if (call is Map<String, dynamic>) {
      final index = _toolIndex++;
      // thoughtSignature 必须随该调用回传，且不能当成公开思考展示；
      // 它作为协议状态直接挂在这次工具调用上，由上层存入工具记录并在
      // 下一次请求按 Google 协议回填。
      final signature = part['thoughtSignature'];
      final providerData = signature is String && signature.isNotEmpty
          ? {'thoughtSignature': signature}
          : null;
      // Gemini 的 functionCall 一次给全参数，没有增量片段。
      _parts.toolCall(
        index,
        callId: call['id'] is String ? call['id'] as String : null,
        toolName: call['name'] is String ? call['name'] as String : null,
        argumentsFragment: switch (call['args']) {
          final Map<String, dynamic> args => jsonEncode(args),
          _ => null,
        },
        providerData: providerData,
      );
    }
    // P0 不使用服务端内置工具（搜索/代码执行），其余 part 类型不进入内容。
  }

  TokenUsage? _parseUsage(Object? value) => _usageDecoder.add(value);

  void _acceptUsage(Object? value) {
    final usage = _parseUsage(value);
    if (usage != null) {
      _out.add(UsageChunk(usage: usage));
    }
  }

  List<ChatChunk> _drain() {
    if (_out.isEmpty) return const [];
    final events = List<ChatChunk>.of(_out);
    _out.clear();
    return events;
  }
}
