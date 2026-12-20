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
import '../dio_failure_mapper.dart';
import '../native_search_block.dart';
import '../part_assembler.dart';
import '../sse_transport.dart';
import '../tool_result_images.dart';

/// 构造 Anthropic Messages（POST /v1/messages）请求体。
///
/// 固定 system 消息进入顶层；宿主动态状态保留历史位置，以 user 文本表达。
/// 按 [cacheRetention] 为 tools 尾部、顶层 system 与 messages 最后一个可缓存块显式附加
/// `cache_control`（最多 3 个断点，满足 Anthropic 4 断点上限；`none` 时不下发）。
/// 推理等级映射 `thinking: {type: enabled, budget_tokens}`，
/// 并保证 budget + 1024 ≤ max_tokens（不够就抬 max_tokens）；
/// 开启思考时自动省略不兼容的 `temperature` 与 `< 0.95` 的 `top_p`，
/// 模型不支持推理时不下发 thinking 字段。
Future<Map<String, dynamic>> buildAnthropicPayload(
  ChatRequest request, {
  bool supportsImages = true,
  bool supportsAudio = false,
  bool supportsVideo = false,
  bool supportsReasoning = true,
  AnthropicCacheRetention cacheRetention = AnthropicCacheRetention.short,
}) async {
  final attachments = RequestAttachmentEncoder(
    supportsImages: supportsImages,
    supportsAudio: supportsAudio,
    supportsVideo: supportsVideo,
  );
  var maxTokens = request.maxOutputTokens ?? 8192;
  Map<String, dynamic>? thinking;
  final thinkingEnabled =
      supportsReasoning && request.reasoningEffort != ReasoningEffort.off;
  if (supportsReasoning) {
    if (request.reasoningEffort == ReasoningEffort.off) {
      thinking = {'type': 'disabled'};
    } else {
      final budget = _thinkingBudget(request.reasoningEffort);
      if (budget + 1024 > maxTokens) {
        maxTokens = budget + 1024;
      }
      thinking = {'type': 'enabled', 'budget_tokens': budget};
    }
  }

  final resolved = request.messages;
  final messages = <Map<String, dynamic>>[];
  var index = 0;
  while (index < resolved.length) {
    final message = resolved[index];

    // 连续的工具结果合并成一条 user 消息：Anthropic 要求 tool_result 块
    // 紧跟对应的 tool_use，一轮多个调用必须留在同一条消息里
    // （严格端点会直接拒绝逐条发送的形态）。
    if (_isToolResult(message)) {
      final blocks = <Map<String, dynamic>>[];
      while (index < resolved.length && _isToolResult(resolved[index])) {
        blocks.addAll(await _anthropicBlocks(resolved[index], attachments));
        index++;
      }
      if (blocks.isNotEmpty) {
        messages.add({'role': 'user', 'content': blocks});
      }
      continue;
    }

    final blocks = await _anthropicBlocks(message, attachments);
    if (blocks.isNotEmpty) {
      final role = message.role == ChatRole.assistant ? 'assistant' : 'user';
      // 工具结果后紧跟引导用户消息，或连续多条 user/runtimeContext 消息时，
      // 合并进同一条 role='user' 消息（保持 tool_result 在前、正文/图片在后），
      // 满足严格端点的交替角色约束。
      if (role == 'user' &&
          messages.isNotEmpty &&
          messages.last['role'] == 'user') {
        (messages.last['content'] as List).addAll(blocks);
      } else {
        messages.add({'role': role, 'content': blocks});
      }
    }
    index++;
  }

  final cacheControl = _cacheControlFor(cacheRetention);
  if (cacheControl != null) {
    _applyAnthropicMessageCacheBreakpoint(messages, cacheControl);
  }

  final tools = <Map<String, dynamic>>[
    for (var i = 0; i < request.tools.length; i++)
      {
        'name': request.tools[i].name,
        'description': request.tools[i].description,
        'input_schema': request.tools[i].inputSchema,
        if (cacheControl != null && i == request.tools.length - 1)
          'cache_control': Map<String, dynamic>.of(cacheControl),
      },
    // 服务端 web_search_20250305 工具不附带 cache_control，保持 Anthropic 与 DeepSeek 端点兼容。
    if (request.nativeSearch?.strategy ==
        NativeSearchStrategy.anthropicWebSearch)
      {
        'type': 'web_search_20250305',
        'name': 'web_search',
        'max_uses': request.nativeSearch!.maxUses,
      },
  ];

  final system = _systemText(request);
  final payload = <String, dynamic>{
    'model': request.modelId,
    'max_tokens': maxTokens,
    'messages': messages,
    if (system.isNotEmpty)
      'system': [
        {
          'type': 'text',
          'text': system,
          if (cacheControl != null)
            'cache_control': Map<String, dynamic>.of(cacheControl),
        },
      ],
    'stream': true,
    'thinking': ?thinking,
    // Anthropic 启用扩展思考时拒绝非 1 temperature，top_p 仅允许 [0.95, 1.0]。
    if (!thinkingEnabled && request.temperature != null)
      'temperature': request.temperature,
    if (request.topP != null && (!thinkingEnabled || request.topP! >= 0.95))
      'top_p': request.topP,
    // 未开放工具且未启用原生搜索时不下发 tools 字段；连续的工具结果留在同一条 user 消息里。
    if (tools.isNotEmpty) 'tools': tools,
  };
  return mergeExtraBody(payload, request.extraBody);
}

Map<String, dynamic>? _cacheControlFor(AnthropicCacheRetention retention) =>
    switch (retention) {
      AnthropicCacheRetention.none => null,
      AnthropicCacheRetention.short => {'type': 'ephemeral'},
      AnthropicCacheRetention.long => {'type': 'ephemeral', 'ttl': '1h'},
    };

/// 在 messages 尾部最后一个可缓存内容块放置断点，跳过 thinking / redacted_thinking。
void _applyAnthropicMessageCacheBreakpoint(
  List<Map<String, dynamic>> messages,
  Map<String, dynamic> cacheControl,
) {
  for (var m = messages.length - 1; m >= 0; m--) {
    final content = messages[m]['content'];
    if (content is! List) continue;
    for (var b = content.length - 1; b >= 0; b--) {
      final block = content[b];
      if (block is Map<String, dynamic> && _isAnthropicCacheableBlock(block)) {
        block['cache_control'] = Map<String, dynamic>.of(cacheControl);
        return;
      }
    }
  }
}

bool _isAnthropicCacheableBlock(Map<String, dynamic> block) =>
    switch (block['type']) {
      'text' => block['text'] is String && (block['text'] as String).isNotEmpty,
      'image' || 'tool_use' || 'tool_result' => true,
      _ => false,
    };

int _thinkingBudget(ReasoningEffort effort) => switch (effort) {
  ReasoningEffort.low => 1024,
  ReasoningEffort.medium => 4096,
  ReasoningEffort.high => 16384,
  ReasoningEffort.xhigh => 32768,
  ReasoningEffort.max => 65536,
  ReasoningEffort.off => 0,
};

Future<List<Map<String, dynamic>>> _anthropicBlocks(
  ResolvedMessage message,
  RequestAttachmentEncoder attachments,
) async {
  final blocks = <Map<String, dynamic>>[];
  for (final part in message.parts) {
    switch (part) {
      case ResolvedText(:final text):
        if (text.isNotEmpty) blocks.add({'type': 'text', 'text': text});
      case ResolvedImage(:final attachment):
        final block = _anthropicAttachmentBlock(
          await attachments.encode(attachment),
        );
        if (block != null) blocks.add(block);
      case ResolvedAudio(:final attachment):
        blocks.add({
          'type': 'text',
          'text': unsupportedProtocolMediaNotice(
            attachment,
            protocolLabel: 'Anthropic Messages',
            isAudio: true,
            modelEnabled: attachments.supportsAudio,
          ),
        });
      case ResolvedVideo(:final attachment):
        blocks.add({
          'type': 'text',
          'text': unsupportedProtocolMediaNotice(
            attachment,
            protocolLabel: 'Anthropic Messages',
            isAudio: false,
            modelEnabled: attachments.supportsVideo,
          ),
        });
      case ResolvedReasoning(:final providerData):
        // 三档：同模型且带签名 → 原样回传；跨模型 → 就地降级成普通文本；
        // 没签名也没内容 → 丢弃。签名只对生成它的模型有效，跨模型送回去
        // 会被判为非法（pi 的 transform-messages 规则 2）。
        final redacted = providerData?['data'];
        final signature = providerData?['signature'];
        if (providerData?['type'] == 'redacted_thinking' &&
            redacted is String) {
          // 加密思考是不透明载荷，只能给同一个模型。
          if (message.sameModel) {
            blocks.add({'type': 'redacted_thinking', 'data': redacted});
          }
        } else if (signature is String && signature.isNotEmpty) {
          if (message.sameModel) {
            blocks.add({
              'type': 'thinking',
              'thinking': part.text,
              'signature': signature,
            });
          } else if (part.text.trim().isNotEmpty) {
            blocks.add({'type': 'text', 'text': part.text});
          }
        } else if (part.text.trim().isNotEmpty) {
          // 没签名的思考块不能当 thinking 回传：降级成普通文本，位置不变。
          blocks.add({'type': 'text', 'text': part.text});
        }
      case ResolvedToolCall(:final callId, :final toolName, :final arguments):
        blocks.add({
          'type': 'tool_use',
          'id': callId,
          'name': toolName,
          'input': arguments,
        });
      case ResolvedToolResult(:final callId, :final isError):
        blocks.add({
          'type': 'tool_result',
          'tool_use_id': callId,
          'content': await _anthropicToolResultContent(part, attachments),
          if (isError) 'is_error': true,
        });
    }
  }
  return blocks;
}

Map<String, dynamic>? _anthropicAttachmentBlock(AttachmentPayload payload) {
  if (payload.isImage) {
    return {
      'type': 'image',
      'source': {
        'type': 'base64',
        'media_type': payload.mimeType,
        'data': payload.base64Data,
      },
    };
  }
  if (payload.text case final text?) return {'type': 'text', 'text': text};
  return null;
}

Future<Object> _anthropicToolResultContent(
  ResolvedToolResult result,
  RequestAttachmentEncoder attachments,
) async {
  final text = toolResultTextWithOmittedImages(result);
  if (!result.hasMedia) return text;
  // 图片留在对应的 tool_result 内，不追加独立 user 消息；音频与视频按协议不支持明确说明。
  final content = <Map<String, dynamic>>[
    if (text.isNotEmpty) {'type': 'text', 'text': text},
  ];
  for (final image in result.images) {
    final block = _anthropicAttachmentBlock(await attachments.encode(image));
    if (block != null) content.add(block);
  }
  for (final audio in result.audios) {
    content.add({
      'type': 'text',
      'text': unsupportedProtocolMediaNotice(
        audio,
        protocolLabel: 'Anthropic Messages',
        isAudio: true,
        modelEnabled: attachments.supportsAudio,
      ),
    });
  }
  for (final video in result.videos) {
    content.add({
      'type': 'text',
      'text': unsupportedProtocolMediaNotice(
        video,
        protocolLabel: 'Anthropic Messages',
        isAudio: false,
        modelEnabled: attachments.supportsVideo,
      ),
    });
  }
  return content;
}

/// 只含工具结果的消息：Anthropic 里它们要合并进一条 user 消息。
bool _isToolResult(ResolvedMessage message) =>
    message.parts.isNotEmpty &&
    message.parts.every((part) => part is ResolvedToolResult);

/// 顶层 system 仅承载稳定的 request.systemPrompt；消息流中的 system 通知留在原位，守住前缀缓存断点。
String _systemText(ChatRequest request) => request.systemPrompt;

/// Anthropic Messages 的 SSE 事件解析。
abstract final class AnthropicSseDecoder {
  /// 独立解析单个 data 载荷（message_start 的 input_tokens 由本次调用自行读取）；
  /// 跨事件的 usage 合成使用 [decode]。
  static List<ChatChunk> parseEvent(String data) {
    final decoder = _AnthropicStreamDecoder();
    final chunks = decoder.parse(data);
    // 畸形的载荷不是协议事件：既不产出内容，也不收口。
    if (!decoder.sawEvent) return const [];
    return [...chunks, ...decoder.finish(complete: true)];
  }

  /// 把 HTTP 响应字节流解码为类型化事件流；message_stop 或流结束收口。
  static Stream<ChatChunk> decode(Stream<List<int>> byteStream) async* {
    final decoder = _AnthropicStreamDecoder();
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

class _AnthropicStreamDecoder {
  _AnthropicStreamDecoder() {
    _parts = PartAssembler(_out.add);
  }

  final _out = <ChatChunk>[];
  late final PartAssembler _parts;
  final _usageDecoder = UsageDecoder(ApiProtocol.anthropicMessages);
  final _serverSearchBlocks = <int, _AnthropicServerSearch>{};
  final _serverSearchKeyByCallId = <String, int>{};
  final _ignoredServerToolIndices = <int>{};
  final _resultBlockIndices = <int>{};
  int? _lastSearchKey;
  NativeSearchBlockState? _citationSearch;
  static const _citationKey = 'citations';
  var _terminated = false;
  var _sawEvent = false;
  var _finished = false;
  bool? _normalFinish;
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
    final responseModel = decoded['message'] is Map
        ? (decoded['message'] as Map)['model']
        : null;
    if (responseModel is String && responseModel.isNotEmpty) {
      _out.add(ResponseModel(responseModel));
    }

    switch (decoded['type']) {
      case 'message_start':
        final message = decoded['message'];
        if (message is Map<String, dynamic>) _acceptUsage(message['usage']);
      case 'content_block_start':
        _parseBlockStart(decoded);
      case 'content_block_delta':
        _parseBlockDelta(decoded);
      case 'content_block_stop':
        if (decoded['index'] case final int index) {
          _handleBlockStop(index);
        }
      case 'message_delta':
        final delta = decoded['delta'];
        if (delta is Map && delta['stop_reason'] is String) {
          final stopReason = delta['stop_reason'] as String;
          _normalFinish = const {
            'end_turn',
            'tool_use',
            'stop_sequence',
            'pause_turn',
          }.contains(stopReason);
          _truncated = stopReason == 'max_tokens';
        }
        _acceptUsage(decoded['usage']);
      case 'message_stop':
        return finish(complete: _normalFinish ?? true);
      case 'error':
        // 协议明确的错误字段是唯一分类依据。
        _terminated = true;
        _out.add(ResponseError(error: mapProtocolError(decoded['error'])));
      default:
        // ping、message_start 以外的元事件等没有内容产出。
        break;
    }
    return _drain();
  }

  /// 响应收口：补齐未结束的块，产出 usage 与 ResponseEnd。
  List<ChatChunk> finish({TokenUsage? usage, bool complete = false}) {
    if (isDone) return const [];
    _finished = true;
    _parts.finish(usage: usage, complete: complete, truncated: _truncated);
    return _drain();
  }

  void _parseBlockStart(Map<String, dynamic> event) {
    final index = event['index'];
    final block = event['content_block'];
    if (index is! int || block is! Map<String, dynamic>) return;
    switch (block['type']) {
      case 'tool_use':
        _parts.toolCall(
          index,
          callId: block['id'] is String ? block['id'] as String : null,
          toolName: block['name'] is String ? block['name'] as String : null,
          // 非流式网关可能直接在块首给出完整参数。
          argumentsFragment: switch (block['input']) {
            final Map<String, dynamic> input when input.isNotEmpty =>
              jsonEncode(input),
            _ => null,
          },
        );
      case 'thinking':
        _parts.reasoning(
          index,
          block['thinking'] is String ? block['thinking'] as String : '',
          providerData: switch (block['signature']) {
            final String signature when signature.isNotEmpty => {
              'signature': signature,
            },
            _ => null,
          },
        );
      case 'redacted_thinking':
        // 加密内容只是回传数据，不作为公开思考展示。
        _parts.reasoning(
          index,
          '',
          providerData: {
            'type': 'redacted_thinking',
            if (block['data'] case final String data) 'data': data,
          },
        );
      case 'server_tool_use':
        final name = block['name'];
        if (name == 'web_search') {
          final callId = block['id'] is String ? block['id'] as String : null;
          final state = NativeSearchBlockState(
            callId: callId,
            status: 'searching',
          );
          final input = block['input'];
          if (input is Map && input['query'] is String) {
            state.addQuery(input['query'] as String);
          }
          _serverSearchBlocks[index] = _AnthropicServerSearch(state);
          if (callId != null && callId.isNotEmpty) {
            _serverSearchKeyByCallId[callId] = index;
          }
          _lastSearchKey = index;
          _parts.provider(
            index,
            protocol: 'anthropic_messages',
            data: state.takeSnapshot(),
          );
        } else {
          _ignoredServerToolIndices.add(index);
        }
      case 'web_search_tool_result':
        _resultBlockIndices.add(index);
        final toolUseId = block['tool_use_id'] is String
            ? block['tool_use_id'] as String
            : null;
        final key =
            (toolUseId != null ? _serverSearchKeyByCallId[toolUseId] : null) ??
            index;
        final entry = _serverSearchBlocks.putIfAbsent(
          key,
          () => _AnthropicServerSearch(
            NativeSearchBlockState(callId: toolUseId, status: 'completed'),
          ),
        );
        final state = entry.state;
        final content = block['content'];
        if (content is List) {
          for (final item in content) {
            if (item is! Map) continue;
            if (item['type'] == 'web_search_result' || item['url'] is String) {
              state.addSource(
                url: item['url'] is String ? item['url'] as String : null,
                title: item['title'] is String ? item['title'] as String : null,
                snippet: item['snippet'] is String
                    ? item['snippet'] as String
                    : null,
                publishedAt: item['page_age'] is String
                    ? item['page_age'] as String
                    : null,
              );
            }
          }
          state.setStatus('completed');
        } else if (content is Map &&
            content['type'] == 'web_search_tool_result_error') {
          state.setStatus('failed');
          state.setError(
            content['error_code'] is String
                ? content['error_code'] as String
                : 'web_search_error',
          );
        } else {
          state.setStatus('completed');
        }
        _lastSearchKey = key;
        if (state.shouldEmit) {
          _parts.provider(
            key,
            protocol: 'anthropic_messages',
            data: state.takeSnapshot(),
          );
        }
      default:
        // text 块在首个增量到达时开始，不在这里发 PartStart。
        break;
    }
  }

  void _parseBlockDelta(Map<String, dynamic> event) {
    final index = event['index'];
    final delta = event['delta'];
    if (index is! int || delta is! Map<String, dynamic>) return;
    switch (delta['type']) {
      case 'text_delta':
        if (delta['text'] case final String text) _parts.text(index, text);
      case 'thinking_delta':
        if (delta['thinking'] case final String thinking) {
          _parts.reasoning(index, thinking);
        }
      case 'signature_delta':
        if (delta['signature'] case final String signature
            when signature.isNotEmpty) {
          _parts.reasoning(index, '', providerData: {'signature': signature});
        }
      case 'input_json_delta':
        if (delta['partial_json'] case final String fragment) {
          final serverSearch = _serverSearchBlocks[index];
          if (serverSearch != null) {
            serverSearch.inputJson.write(fragment);
          } else if (!_ignoredServerToolIndices.contains(index)) {
            // 参数片段只追加到调用缓冲，不在这里解析 JSON。
            _parts.toolCall(index, argumentsFragment: fragment);
          }
        }
      case 'citations_delta':
        final citation = delta['citation'];
        if (citation is Map &&
            citation['type'] == 'web_search_result_location') {
          final url = citation['url'];
          if (url is String && url.trim().isNotEmpty) {
            final title = citation['title'] is String
                ? citation['title'] as String
                : null;
            final snippet = citation['cited_text'] is String
                ? citation['cited_text'] as String
                : null;
            final lastKey = _lastSearchKey;
            if (lastKey != null && _serverSearchBlocks[lastKey] != null) {
              final state = _serverSearchBlocks[lastKey]!.state;
              state.addSource(url: url, title: title, snippet: snippet);
              if (state.shouldEmit) {
                _parts.provider(
                  lastKey,
                  protocol: 'anthropic_messages',
                  data: state.takeSnapshot(),
                );
              }
            } else {
              final state = _citationSearch ??= NativeSearchBlockState(
                status: 'completed',
              );
              state.addSource(url: url, title: title, snippet: snippet);
              if (state.shouldEmit) {
                _parts.provider(
                  _citationKey,
                  protocol: 'anthropic_messages',
                  data: state.takeSnapshot(),
                );
              }
            }
          }
        }
      default:
        break;
    }
  }

  void _handleBlockStop(int index) {
    final serverSearch = _serverSearchBlocks[index];
    if (serverSearch != null) {
      final raw = serverSearch.inputJson.toString().trim();
      if (raw.isNotEmpty) {
        try {
          final parsed = jsonDecode(raw);
          if (parsed is Map && parsed['query'] is String) {
            serverSearch.state.addQuery(parsed['query'] as String);
          }
        } on FormatException {
          // 忽略残缺输入 JSON，保留已有搜索状态。
        }
      }
      if (serverSearch.state.shouldEmit) {
        _parts.provider(
          index,
          protocol: 'anthropic_messages',
          data: serverSearch.state.takeSnapshot(),
        );
      }
      // 不在此处 close，以便后续 web_search_tool_result 与 citations_delta 合并回同一搜索块。
      return;
    }
    if (_ignoredServerToolIndices.contains(index) ||
        _resultBlockIndices.contains(index)) {
      return;
    }
    _parts.close(index);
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

class _AnthropicServerSearch {
  _AnthropicServerSearch(this.state);

  final NativeSearchBlockState state;
  final inputJson = StringBuffer();
}
