import '../../data/models/api_protocol.dart';
import '../usage_decoder.dart';
import '../../data/models/token_usage.dart';

import 'dart:convert';

import '../../data/models/chat_chunk.dart';
import '../../data/models/chat_request.dart';
import '../../data/models/provider_gateway.dart';
import '../../data/models/reasoning_effort.dart';
import '../attachment_encoder.dart';
import '../dio_failure_mapper.dart';
import '../native_search_block.dart';
import '../part_assembler.dart';
import '../sse_transport.dart';
import 'responses_replay.dart';

/// 构造 Responses API（POST /responses）请求体。
///
/// systemPrompt 置首条 developer 消息；system 角色消息同样作为 developer。
/// 推理等级映射为 `reasoning: {effort, summary: auto}`（off → effort none）；
/// 模型不支持推理时不下发 reasoning 字段。
///
/// 与 pi 的普通 Responses 请求一致，显式 store=false；推理开启时索要
/// reasoning.encrypted_content，以便客户端回放。它不是公开思考文本，
/// 是否请求由模型能力与推理等级决定，不根据 Base URL 猜测协议能力。
Future<Map<String, dynamic>> buildResponsesPayload(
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
  final input = <Map<String, dynamic>>[
    if (request.systemPrompt.isNotEmpty)
      {'role': 'developer', 'content': request.systemPrompt},
  ];
  final replayState = ResponsesReplayState();
  for (final message in request.messages) {
    input.addAll(
      await responsesItems(message, attachments, state: replayState),
    );
  }

  final tools = <Map<String, dynamic>>[
    for (final tool in request.tools)
      if (tool.name != responsesVideoMetadataToolName &&
          tool.name != responsesVideoReadToolName)
        {
          'type': 'function',
          'name': tool.name,
          'description': tool.description,
          'parameters': tool.inputSchema,
          // 保留工具声明的可选字段，避免 Responses 自动严格化后要求
          // tap 等动作填满仅属于 swipe/long_press 的参数。
          'strict': false,
        },
    if (supportsVideo && replayState.hasVideoReference)
      const {'type': 'video_read', 'execution': 'client'},
    ..._responsesNativeSearchTools(request.nativeSearch),
  ];

  final payload = <String, dynamic>{
    'model': request.modelId,
    'input': input,
    'stream': true,
    'store': false,
    if (supportsReasoning)
      'reasoning': request.reasoningEffort == ReasoningEffort.off
          ? {'effort': 'none'}
          : {'effort': request.reasoningEffort.name, 'summary': 'auto'},
    if (supportsReasoning && request.reasoningEffort != ReasoningEffort.off)
      'include': ['reasoning.encrypted_content'],
    if (request.temperature != null) 'temperature': request.temperature,
    if (request.topP != null) 'top_p': request.topP,
    if (request.maxOutputTokens != null)
      'max_output_tokens': request.maxOutputTokens,
    // 未开放工具且未启用原生搜索时不下发 tools 字段。
    if (tools.isNotEmpty) 'tools': tools,
  };
  return mergeExtraBody(payload, request.extraBody);
}

List<Map<String, dynamic>> _responsesNativeSearchTools(
  ResolvedNativeSearch? nativeSearch,
) {
  if (nativeSearch == null) return const [];
  switch (nativeSearch.strategy) {
    case NativeSearchStrategy.openaiResponses:
      final tool = <String, dynamic>{'type': 'web_search'};
      switch (nativeSearch.accessMode) {
        case NativeSearchAccessMode.live:
          tool['external_web_access'] = true;
        case NativeSearchAccessMode.cached:
          tool['external_web_access'] = false;
        case NativeSearchAccessMode.indexed:
          tool['external_web_access'] = true;
          tool['indexed_web_access'] = true;
        case NativeSearchAccessMode.minimal:
          // 精简兼容模式仅下发 {"type": "web_search"}，适配不识别扩展字段的中转站。
          break;
      }
      if (nativeSearch.contextSize != NativeSearchContextSize.unspecified) {
        tool['search_context_size'] = nativeSearch.contextSize.name;
      }
      return [tool];
    case NativeSearchStrategy.xaiLiveSearch:
      return [
        {'type': 'web_search'},
        if (nativeSearch.includeXSearch) {'type': 'x_search'},
      ];
    case NativeSearchStrategy.volcengineWebSearch:
      return [
        {'type': 'web_search'},
      ];
    case NativeSearchStrategy.auto:
    case NativeSearchStrategy.codexStandaloneSearch:
    case NativeSearchStrategy.anthropicWebSearch:
    case NativeSearchStrategy.googleSearch:
    case NativeSearchStrategy.deepseekSearchApi:
    case NativeSearchStrategy.openaiChatWebSearch:
    case NativeSearchStrategy.openRouterWeb:
    case NativeSearchStrategy.qwenEnableSearch:
    case NativeSearchStrategy.zhipuWebSearch:
    case NativeSearchStrategy.moonshotBuiltinSearch:
    case NativeSearchStrategy.providerBuiltin:
      return const [];
  }
}

/// Responses API 的 SSE 事件解析。
abstract final class ResponsesSseDecoder {
  /// 独立解析单个 data 载荷并收口；跨事件去重与合并应使用 [decode]。
  static List<ChatChunk> parseEvent(String data) {
    final decoder = _ResponsesStreamDecoder();
    final chunks = decoder.parse(data, standalone: true);
    // 畸形的载荷不是协议事件：既不产出内容，也不收口。
    if (!decoder.sawEvent) return const [];
    return [...chunks, ...decoder.finish(complete: true)];
  }

  /// 每条响应独立追踪 item 与文本段；增量补后缀，完整摘要按块收口。
  static Stream<ChatChunk> decode(Stream<List<int>> byteStream) async* {
    final decoder = _ResponsesStreamDecoder();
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

enum _ResponseChannel { summary, reasoning, content }

class _ResponsesStreamDecoder {
  _ResponsesStreamDecoder() {
    _parts = PartAssembler(_out.add);
  }

  final _out = <ChatChunk>[];
  late final PartAssembler _parts;
  final _byId = <String, _ResponseItem>{};
  final _byIndex = <int, _ResponseItem>{};
  final _items = <_ResponseItem>[];
  _ResponseItem? _anonymousItem;
  _ResponsePart? _lastReasoningPart;
  _ResponsePart? _lastContentPart;
  _ResponseItem? _lastWebSearchItem;
  NativeSearchBlockState? _citationSearch;
  static const _citationKey = 'url_citations';
  var _nextItemOrder = 0;
  var _terminated = false;
  var _sawEvent = false;
  var _finished = false;

  bool get isDone => _terminated || _finished;

  /// 本次解析是否识别出一个协议事件（单事件解析据此决定是否收口）。
  bool get sawEvent => _sawEvent;

  List<ChatChunk> parse(String data, {bool standalone = false}) {
    if (isDone) return const [];
    if (data.trim() == '[DONE]') return finish(complete: _normalFinish ?? true);
    final Object? decoded;
    try {
      decoded = jsonDecode(data);
    } on FormatException {
      return const [];
    }
    if (decoded is! Map<String, dynamic>) return const [];
    _sawEvent = true;
    final responseModel = decoded['response'] is Map
        ? (decoded['response'] as Map)['model']
        : null;
    if (responseModel is String && responseModel.isNotEmpty) {
      _out.add(ResponseModel(responseModel));
    }

    final type = decoded['type'];
    var done = false;
    TokenUsage? usage;
    final snapshotUsage = _parseUsage(decoded['response']);
    if (snapshotUsage != null) {
      _out.add(UsageChunk(usage: snapshotUsage));
    }
    switch (type) {
      case 'response.output_text.delta':
      case 'response.output_text.done':
      case 'response.reasoning_summary_text.delta':
      case 'response.reasoning_summary_text.done':
      case 'response.reasoning_text.delta':
      case 'response.reasoning_text.done':
        final channel = switch (type) {
          'response.output_text.delta' ||
          'response.output_text.done' => _ResponseChannel.content,
          'response.reasoning_summary_text.delta' ||
          'response.reasoning_summary_text.done' => _ResponseChannel.summary,
          _ => _ResponseChannel.reasoning,
        };
        final snapshot = (type as String).endsWith('.done');
        _item(decoded).update(
          channel,
          _index(
                decoded[channel == _ResponseChannel.summary
                    ? 'summary_index'
                    : 'content_index'],
              ) ??
              0,
          decoded[snapshot ? 'text' : 'delta'],
          snapshot: snapshot,
        );
      case 'response.reasoning_summary_part.done':
        _readPart(
          _item(decoded),
          decoded['part'],
          _ResponseChannel.summary,
          _index(decoded['summary_index']) ?? 0,
        );
      case 'response.content_part.done':
        final part = decoded['part'];
        _readPart(
          _item(decoded),
          part,
          part is Map && part['type'] == 'reasoning_text'
              ? _ResponseChannel.reasoning
              : _ResponseChannel.content,
          _index(decoded['content_index']) ?? 0,
        );
      case 'response.output_item.added':
        final item = _item(decoded);
        final value = decoded['item'];
        if (value is Map<String, dynamic>) {
          if (value['type'] == 'web_search_call') {
            _readWebSearchCall(item, value, defaultStatus: 'searching');
          } else if (value['type'] == 'function_call') {
            _readToolCall(item, value, snapshot: false);
          }
        }
        return _drain();
      case 'response.web_search_call.in_progress':
      case 'response.web_search_call.searching':
      case 'response.web_search_call.completed':
        final item = _item(decoded);
        _updateWebSearchStatus(
          item,
          callId: decoded['item_id'] is String
              ? decoded['item_id'] as String
              : null,
          status: type == 'response.web_search_call.completed'
              ? 'completed'
              : 'searching',
        );
        return _drain();
      case 'response.output_text.annotation.added':
        _readUrlCitation(decoded['annotation']);
        return _drain();
      case 'response.function_call_arguments.delta':
        _readToolArguments(_item(decoded), decoded['delta'], snapshot: false);
      case 'response.function_call_arguments.done':
        _readToolArguments(
          _item(decoded),
          decoded['arguments'],
          snapshot: true,
        );
      case 'response.output_item.done':
        _readItem(_item(decoded), decoded['item']);
      case 'response.completed':
      case 'response.incomplete':
        _normalFinish = type == 'response.completed';
        final response = decoded['response'];
        if (type == 'response.incomplete' && response is Map<String, dynamic>) {
          final details = response['incomplete_details'];
          _truncated =
              details is Map && details['reason'] == 'max_output_tokens';
        }
        if (response is Map<String, dynamic>) {
          if (_normalFinish == true) {
            final result = response['prompt_cache_diagnostics'];
            final changes = response['input_transformations'];
            _comparison = {
              'id': response['id'],
              'type': result is Map ? result['type'] : null,
              'reason': result is Map ? result['reason'] : null,
              'removed': changes is List
                  ? changes
                        .where(
                          (item) =>
                              item is Map &&
                              item['type'] == 'reasoning' &&
                              item['action'] == 'removed' &&
                              item['reason'] == 'prefix_mismatch',
                        )
                        .length
                  : 0,
            };
          }
          final output = response['output'];
          if (output is List) {
            for (var index = 0; index < output.length; index++) {
              final item = output[index];
              if (item is! Map<String, dynamic>) continue;
              _readItem(_item({'item': item, 'output_index': index}), item);
            }
          }
        }
        done = true;
        usage = null;
      case 'response.failed':
        // 先交付已经补出的内容，再报流内错误。
        _flush(finish: false);
        _terminated = true;
        _out.add(
          ResponseError(
            error: mapProtocolError(decoded['response'] ?? decoded),
          ),
        );
        return _drain();
      case 'response.error':
      case 'error':
        _flush(finish: false);
        _terminated = true;
        _out.add(ResponseError(error: mapProtocolError(decoded)));
        return _drain();
      default:
        return _drain();
    }
    _flush(finish: done || standalone, done: done, usage: usage);
    if (done) return [..._drain(), ...finish(complete: _normalFinish == true)];
    return _drain();
  }

  /// 响应收口：补齐未结束的块，产出 usage 与 ResponseEnd。
  bool? _normalFinish;
  var _truncated = false;
  Map<String, dynamic>? _comparison;

  List<ChatChunk> finish({TokenUsage? usage, bool? complete}) {
    if (isDone) return const [];
    _finished = true;
    _flush(finish: true);
    // 完整响应有时只在 completed.output 补齐阶段和索引。
    // 在结束块前统一标注，不把展示换行写回协议正文。
    for (final item in _items) {
      // 本地首现顺序只用于辨别输出项，不能补作服务端索引参与排序。
      final position = {
        'itemOrder': item.order,
        'outputIndex': ?item.outputIndex,
      };
      _parts.annotate(item, PartKind.reasoning, position);
      _parts.annotate(item, PartKind.toolCall, {...position, ...item.metadata});
      for (final entry in item.parts.entries) {
        if (entry.key.$1 != _ResponseChannel.content) continue;
        final part = entry.value;
        _parts.annotate(
          part,
          PartKind.text,
          {
            ...position,
            ...item.metadata,
            'contentIndex': entry.key.$2,
            if (part.prefix.isNotEmpty) 'displaySeparator': true,
          },
          snapshot: part.finalText == null
              ? null
              : '${part.prefix}${part.finalText}',
        );
      }
    }
    _parts.finish(
      cacheComparison: _comparison,
      usage: usage,
      complete: _normalFinish ?? complete ?? false,
      truncated: _truncated,
    );
    return _drain();
  }

  final _usageDecoder = UsageDecoder(ApiProtocol.openaiResponses);

  _ResponseItem _item(Map<String, dynamic> event) {
    final value = event['item'];
    final rawId = event['item_id'] ?? (value is Map ? value['id'] : null);
    final id = rawId is String && rawId.isNotEmpty ? rawId : null;
    final index = _index(event['output_index']);
    final byId = _byId[id];
    final byIndex = _byIndex[index];
    var item = byId ?? byIndex;
    if (byId != null && byIndex != null && !identical(byId, byIndex)) {
      final target = byId.order < byIndex.order ? byId : byIndex;
      final source = identical(target, byId) ? byIndex : byId;
      for (final entry in source.parts.entries) {
        final part = target.parts.putIfAbsent(entry.key, () => entry.value);
        if (!identical(part, entry.value)) {
          part.merge(entry.value);
          if (identical(_lastReasoningPart, entry.value)) {
            _lastReasoningPart = part;
          }
          if (identical(_lastContentPart, entry.value)) _lastContentPart = part;
        }
      }
      target.metadata.addAll(source.metadata);
      target.complete |= source.complete;
      target.separateParts |= source.separateParts;
      if (source.webSearch case final ws?) {
        if (target.webSearch == null) {
          target.webSearch = ws;
        } else {
          target.webSearch!.mergeFrom(ws);
        }
      }
      if (identical(_lastWebSearchItem, source)) _lastWebSearchItem = target;
      _byId.updateAll((_, value) => identical(value, source) ? target : value);
      _byIndex.updateAll(
        (_, value) => identical(value, source) ? target : value,
      );
      _items.remove(source);
      item = target;
    }
    if (id == null && index == null) item ??= _anonymousItem;
    if (item == null) {
      item = _ResponseItem(_nextItemOrder++);
      _items.add(item);
    }
    if (id == null && index == null) _anonymousItem = item;
    if (id != null) {
      _byId[id] = item;
      if (id.length <= 64) item.metadata['itemId'] = id;
    }
    if (value is Map) {
      final phase = value['phase'];
      if (phase == 'commentary' || phase == 'final_answer') {
        item.metadata['phase'] = phase;
      }
      final status = value['status'];
      if (status == 'completed' ||
          status == 'incomplete' ||
          status == 'in_progress') {
        item.metadata['status'] = status;
      }
    }
    if (index != null) {
      _byIndex[index] = item;
      item.outputIndex = index;
    }
    item.separateParts |=
        id != null ||
        index != null ||
        event.containsKey('summary_index') ||
        event.containsKey('content_index');
    return item;
  }

  void _readItem(_ResponseItem item, Object? value) {
    if (value is! Map<String, dynamic>) return;
    if (value['type'] == 'reasoning') {
      _readParts(item, value['summary'], _ResponseChannel.summary);
      _readParts(item, value['content'], _ResponseChannel.reasoning);
      item.update(
        _ResponseChannel.reasoning,
        0,
        value['text'],
        snapshot: true,
        authoritative: true,
      );
      // 推理 item 要原样回传：服务端按 rs_* ↔ fc_* 校验配对，缺了它下一轮
      // 带函数调用的请求会被判为「function_call 缺少配对的 reasoning item」。
      final replay = _reasoningItem(value);
      if (replay != null) {
        _parts.reasoning(item, '', providerData: {'item': replay});
      }
    } else if (value['type'] == 'message') {
      _readParts(item, value['content'], _ResponseChannel.content);
    } else if (value['type'] == 'function_call') {
      _readToolCall(item, value, snapshot: true);
    } else if (value['type'] == 'video_metadata_call' ||
        value['type'] == 'video_read_call') {
      _readNativeVideoCall(item, value);
    } else if (value['type'] == 'web_search_call') {
      _readWebSearchCall(item, value, defaultStatus: 'completed');
    }
    item.complete = true;
  }

  void _readWebSearchCall(
    _ResponseItem item,
    Map<String, dynamic> value, {
    required String defaultStatus,
  }) {
    final state = item.webSearch ??= NativeSearchBlockState(
      status: defaultStatus,
    );
    state.setCallId(value['id'] is String ? value['id'] as String : null);
    final rawStatus = value['status'];
    state.setStatus(rawStatus is String ? rawStatus : defaultStatus);

    final action = value['action'];
    if (action is Map) {
      if (action['type'] case final String actionType) {
        state.setAction(actionType);
      }
      if (action['query'] case final String query) {
        state.addQuery(query);
      }
      if (action['queries'] case final List queries) {
        for (final q in queries) {
          if (q is String) state.addQuery(q);
        }
      }
      if (action['url'] case final String url) {
        state.setUrl(url);
      }
      if (action['pattern'] case final String pattern) {
        state.setPattern(pattern);
      }
      if (action['sources'] case final List sources) {
        for (final entry in sources) {
          if (entry is! Map) continue;
          state.addSource(
            url: entry['url'] is String ? entry['url'] as String : null,
            title: entry['title'] is String ? entry['title'] as String : null,
            snippet: entry['snippet'] is String
                ? entry['snippet'] as String
                : null,
            publishedAt: entry['published_at'] is String
                ? entry['published_at'] as String
                : (entry['publishedAt'] is String
                      ? entry['publishedAt'] as String
                      : null),
          );
        }
      }
    }

    final rawError = value['error'];
    if (rawError is String) {
      state.setError(rawError);
    } else if (rawError is Map && rawError['message'] is String) {
      state.setError(rawError['message'] as String);
    }

    _lastWebSearchItem = item;
    if (state.shouldEmit) {
      _parts.provider(
        item,
        protocol: 'openai_responses',
        data: state.takeSnapshot(),
      );
    }
  }

  void _updateWebSearchStatus(
    _ResponseItem item, {
    String? callId,
    required String status,
  }) {
    final state = item.webSearch ??= NativeSearchBlockState(status: status);
    state.setCallId(callId);
    state.setStatus(status);
    _lastWebSearchItem = item;
    if (state.shouldEmit) {
      _parts.provider(
        item,
        protocol: 'openai_responses',
        data: state.takeSnapshot(),
      );
    }
  }

  void _readUrlCitation(Object? annotation) {
    if (annotation is! Map) return;
    if (annotation['type'] != 'url_citation') return;
    final url = annotation['url'];
    if (url is! String || url.trim().isEmpty) return;
    final title = annotation['title'] is String
        ? annotation['title'] as String
        : null;
    final targetItem = _lastWebSearchItem;
    if (targetItem != null && targetItem.webSearch != null) {
      final state = targetItem.webSearch!;
      state.addSource(url: url, title: title);
      if (state.shouldEmit) {
        _parts.provider(
          targetItem,
          protocol: 'openai_responses',
          data: state.takeSnapshot(),
        );
      }
      return;
    }
    final state = _citationSearch ??= NativeSearchBlockState(
      status: 'completed',
    );
    state.addSource(url: url, title: title);
    if (state.shouldEmit) {
      _parts.provider(
        _citationKey,
        protocol: 'openai_responses',
        data: state.takeSnapshot(),
      );
    }
  }

  /// 读取函数调用的身份字段；[snapshot] 为 true 时 arguments 是完整快照。
  void _readToolCall(
    _ResponseItem item,
    Map<String, dynamic> value, {
    required bool snapshot,
  }) {
    final rawCallId = value['call_id'];
    if (rawCallId is String && rawCallId.isNotEmpty) {
      item.toolCall.callId = rawCallId;
    }
    final rawName = value['name'];
    if (rawName is String && rawName.isNotEmpty) {
      item.toolCall.name = rawName;
    }
    final tool = item.toolCall;
    if (tool.callId != null || tool.name != null) {
      _parts.toolCall(
        item,
        callId: tool.callId,
        toolName: tool.name,
        argumentsFragment: _argumentsSuffix(tool, value['arguments'], snapshot),
      );
    }
    if (snapshot) tool.complete = true;
  }

  /// 解析 OpenAI Responses 原生客户端视频调用（`video_metadata_call` / `video_read_call`）。
  ///
  /// 仅在 `output_item.done` / `response.completed` 完整快照落地，保证参数与原样回放 item 完整。
  void _readNativeVideoCall(_ResponseItem item, Map<String, dynamic> value) {
    final type = value['type'] as String;
    final isMeta = type == 'video_metadata_call';
    final rawCallId = value['call_id'];
    final rawId = value['id'];
    final callId = rawCallId is String && rawCallId.isNotEmpty
        ? rawCallId
        : (rawId is String && rawId.isNotEmpty ? rawId : null);
    final toolName = isMeta
        ? responsesVideoMetadataToolName
        : responsesVideoReadToolName;
    if (callId != null) item.toolCall.callId = callId;
    item.toolCall.name = toolName;

    final replayItem = Map<String, dynamic>.from(value);
    replayItem['execution'] = replayItem['execution'] ?? 'client';
    if (!isMeta) {
      replayItem['status'] = 'completed';
    }
    final args = <String, dynamic>{
      if (value['video_id'] is String) 'video_id': value['video_id'],
      if (value['file_id'] is String) 'file_id': value['file_id'],
      'execution': replayItem['execution'],
      if (!isMeta) ...{
        if (value['start_seconds'] is num)
          'start_seconds': value['start_seconds'],
        if (value['end_seconds'] is num) 'end_seconds': value['end_seconds'],
        if (value['modalities'] is List) 'modalities': value['modalities'],
        if (value['frames'] is Map) 'frames': value['frames'],
        if (value['compression'] is num) 'compression': value['compression'],
      },
    };
    final encodedArgs = jsonEncode(args);
    final fragment = _argumentsSuffix(item.toolCall, encodedArgs, true);
    _parts.toolCall(
      item,
      callId: callId,
      toolName: toolName,
      argumentsFragment: fragment,
      providerData: {'item': replayItem},
    );
    item.toolCall.complete = true;
  }

  void _readToolArguments(
    _ResponseItem item,
    Object? value, {
    required bool snapshot,
  }) {
    final tool = item.toolCall;
    final fragment = _argumentsSuffix(tool, value, snapshot);
    if (fragment == null) return;
    _parts.toolCall(
      item,
      callId: tool.callId,
      toolName: tool.name,
      argumentsFragment: fragment,
    );
  }

  /// 参数片段只追加；完整快照只补已发前缀的缺失后缀，不重复追加。
  String? _argumentsSuffix(
    _ResponseToolCall tool,
    Object? value,
    bool snapshot,
  ) {
    if (value is! String || value.isEmpty) return null;
    if (!snapshot) {
      tool.arguments.write(value);
      return value;
    }
    final current = tool.arguments.toString();
    if (!value.startsWith(current)) return null;
    final suffix = value.substring(current.length);
    if (suffix.isNotEmpty) tool.arguments.write(suffix);
    return suffix.isEmpty ? null : suffix;
  }

  void _readParts(_ResponseItem item, Object? parts, _ResponseChannel channel) {
    if (parts is! List) return;
    for (var index = 0; index < parts.length; index++) {
      _readPart(item, parts[index], channel, index, authoritative: true);
    }
  }

  void _readPart(
    _ResponseItem item,
    Object? part,
    _ResponseChannel channel,
    int index, {
    bool authoritative = false,
  }) {
    if (part is! Map<String, dynamic>) return;
    final accepted = switch (channel) {
      _ResponseChannel.summary => part['type'] == 'summary_text',
      _ResponseChannel.reasoning =>
        part['type'] == 'reasoning_text' || part['type'] == 'text',
      _ResponseChannel.content => part['type'] == 'output_text',
    };
    if (accepted) {
      item.update(
        channel,
        index,
        part['text'],
        snapshot: true,
        authoritative: authoritative,
      );
      if (channel == _ResponseChannel.content) {
        final annotations = part['annotations'];
        if (annotations is List) {
          for (final annotation in annotations) {
            _readUrlCitation(annotation);
          }
        }
      }
    }
  }

  /// 流式只追加一致后缀；收口时完整摘要替换对应块，不重复追加。
  void _flush({bool finish = false, bool done = false, TokenUsage? usage}) {
    final items = [..._items];
    if (items.every((item) => item.outputIndex != null)) {
      items.sort((a, b) {
        final order = a.outputIndex!.compareTo(b.outputIndex!);
        return order == 0 ? a.order.compareTo(b.order) : order;
      });
    }
    for (final item in items) {
      for (final channel in _ResponseChannel.values) {
        final parts =
            item.parts.entries
                .where((entry) => entry.key.$1 == channel)
                .toList()
              ..sort((a, b) => a.key.$2.compareTo(b.key.$2));
        var nextIndex = 0;
        for (final entry in parts) {
          if (!finish && !item.complete && entry.key.$2 != nextIndex) break;
          final part = entry.value;
          final isReasoning = channel != _ResponseChannel.content;
          final previous = isReasoning ? _lastReasoningPart : _lastContentPart;
          // 只能追加，不能把旧段的快照后缀错插到后来段后面。
          final canAppend =
              !part.complete ||
              part.emittedLength == 0 ||
              identical(previous, part);
          if (part.hasPending && canAppend) {
            final hadEmitted = part.emittedLength > 0;
            var text = part.consumePending();
            if (previous != null &&
                !identical(previous, part) &&
                item.separateParts) {
              text = '\n\n$text';
              if (!hadEmitted) part.prefix = '\n\n';
            }
            // 同一个 part 的增量落到同一个块：key 用 part 本身，
            // partId 由组装器按首现顺序分配。
            if (isReasoning) {
              _parts.reasoning(part, text);
              _lastReasoningPart = part;
            } else {
              _parts.text(part, text);
              _lastContentPart = part;
            }
          }
          // pi 的 output_item.done 以完整公开摘要收口。晚到修订不能拼到
          // 后续段落末尾，也不能只留在回放 metadata 而丢掉显示/落库内容。
          if (finish && isReasoning && part.finalText != null) {
            _parts.reasoningSnapshot(part, '${part.prefix}${part.finalText}');
          }
          if (!finish && !item.complete && !part.complete) break;
          nextIndex = entry.key.$2 + 1;
        }
      }
    }
    if (usage != null) {
      _out.add(UsageChunk(usage: usage));
    }
  }

  /// 回放用的推理 item：只保留服务端认得的字段。
  ///
  /// 没有任何可回放内容的 item（无 id、无加密载荷）不留：回传一个空壳只会
  /// 让端点报错。加密载荷只有请求了 `reasoning.encrypted_content` 才有。
  static Map<String, dynamic>? _reasoningItem(Map<String, dynamic> value) {
    final id = value['id'];
    final encrypted = value['encrypted_content'];
    if (id is! String && encrypted is! String) return null;
    return {
      'type': 'reasoning',
      if (id is String) 'id': id,
      if (value['summary'] is List) 'summary': value['summary'],
      if (value['content'] is List) 'content': value['content'],
      if (encrypted is String) 'encrypted_content': encrypted,
    };
  }

  static int? _index(Object? value) =>
      value is int && value >= 0 ? value : null;

  TokenUsage? _parseUsage(Object? response) => response is Map<String, dynamic>
      ? _usageDecoder.add(response['usage'])
      : null;

  List<ChatChunk> _drain() {
    if (_out.isEmpty) return const [];
    final events = List<ChatChunk>.of(_out);
    _out.clear();
    return events;
  }
}

class _ResponseItem {
  _ResponseItem(this.order);

  final int order;
  int? outputIndex;
  final metadata = <String, dynamic>{};
  var separateParts = false;
  var complete = false;
  final parts = <(_ResponseChannel, int), _ResponsePart>{};
  final toolCall = _ResponseToolCall();
  NativeSearchBlockState? webSearch;

  void update(
    _ResponseChannel channel,
    int index,
    Object? value, {
    required bool snapshot,
    bool authoritative = false,
  }) {
    if (value is! String) return;
    final part = parts.putIfAbsent((channel, index), _ResponsePart.new);
    if (snapshot) {
      part.applySnapshot(value);
      if (authoritative && value.isNotEmpty) {
        part.finalText = value;
      }
      part.complete = true;
    } else if (!part.complete) {
      part.append(value);
    }
  }
}

/// 一个函数调用在响应内的累积状态（参数只追加，不逐段解析 JSON）。
class _ResponseToolCall {
  String? callId;
  String? name;
  final arguments = StringBuffer();
  var complete = false;
}

class _ResponsePart {
  final _text = StringBuffer();
  final _pending = StringBuffer();
  int emittedLength = 0;
  var prefix = '';
  String? finalText;
  var complete = false;

  bool get hasPending => _pending.isNotEmpty;

  void append(String chunk) {
    if (chunk.isEmpty) return;
    _text.write(chunk);
    _pending.write(chunk);
  }

  void applySnapshot(String value) {
    final current = _text.toString();
    if (!value.startsWith(current)) return;
    final extra = value.substring(current.length);
    if (extra.isNotEmpty) {
      _text.write(extra);
      _pending.write(extra);
    }
  }

  String consumePending() {
    if (_pending.isEmpty) return '';
    final out = _pending.toString();
    _pending.clear();
    emittedLength = _text.length;
    return out;
  }

  void merge(_ResponsePart other) {
    final current = _text.toString();
    final otherText = other._text.toString();
    if (otherText.startsWith(current)) {
      final extra = otherText.substring(current.length);
      if (extra.isNotEmpty) {
        _text.write(extra);
        _pending.write(extra);
      }
    }
    if (other.emittedLength > emittedLength &&
        other.emittedLength <= _text.length) {
      emittedLength = other.emittedLength;
      prefix = other.prefix;
      _pending
        ..clear()
        ..write(_text.toString().substring(emittedLength));
    }
    finalText ??= other.finalText;
    complete |= other.complete;
  }
}
