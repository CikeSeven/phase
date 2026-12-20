import 'dart:async';

import 'package:dio/dio.dart';

import '../../core/error/provider_error.dart';
import '../../core/native/phase_core.dart';
import '../../core/native/phase_net_client.dart';
import '../../data/datasources/remote/dio_client.dart';
import '../../data/models/api_protocol.dart';
import '../../data/models/chat_chunk.dart';
import '../../data/models/chat_message.dart';
import '../../data/models/chat_request.dart';
import '../../data/models/openai_compat.dart';
import '../../data/models/profile_model.dart';
import '../../data/models/provider_gateway.dart';
import '../../data/models/provider_profile.dart';
import '../../data/models/reasoning_effort.dart';
import '../../data/models/tool_arguments_json.dart';
import '../ai_provider.dart';
import '../attachment_encoder.dart';
import '../tool_result_images.dart';
import '../dio_failure_mapper.dart';
import '../provider_headers.dart';
import '../openai_cache_routing.dart';
import '../request_dispatch_observer.dart';
import '../sse_transport.dart';
import 'sse_decoder.dart';

/// 构造 chat/completions 请求体（design 第五部分 §4.2、§4.4）。
///
/// 纯请求映射，便于单测：systemPrompt 与 system 角色消息按
/// [OpenAiCompat.supportsDeveloperRole] 取 developer/system 角色；
/// 图片按 [ResolvedImage.attachment] 的本地文件编码为 data URI；
/// 工具调用回填 assistant.tool_calls，工具结果按调用 ID 配对为 role=tool 消息；
/// 推理等级按 [OpenAiCompat.thinkingFormat] 映射。
///
/// 思考回传按 pi 的规则：有结构化明细（`reasoning_details`）就原样回传；
/// 否则按来源字段名回传（如 `reasoning_content`），且只挂在带工具调用的
/// 那一轮——多轮工具续跑需要它，普通轮次送回未知字段会被端点拒绝。
Future<Map<String, dynamic>> buildCompletionsPayload(
  ChatRequest request, {
  required OpenAiCompat compat,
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
  final messages = <Map<String, dynamic>>[];
  if (request.systemPrompt.isNotEmpty) {
    messages.add({
      'role': _systemRole(compat),
      'content': request.systemPrompt,
    });
  }
  final toolNames = <String, String>{};
  for (final message in expandToolResultImages(request.messages)) {
    for (final call in message.parts.whereType<ResolvedToolCall>()) {
      toolNames[call.callId] = call.toolName;
    }
    messages.addAll(
      await _completionsMessages(message, compat, attachments, toolNames),
    );
  }

  final payload = <String, dynamic>{
    'model': request.modelId,
    'messages': messages,
    'stream': true,
    if (compat.supportsStreamIncludeUsage)
      'stream_options': const {'include_usage': true},
    if (request.temperature != null) 'temperature': request.temperature,
    if (request.topP != null) 'top_p': request.topP,
  };
  final maxTokens = request.maxOutputTokens;
  if (maxTokens != null) {
    payload[compat.maxTokensField] = maxTokens;
  }
  final tools = <Map<String, dynamic>>[];
  var hasMoonshotBuiltin = false;
  for (final tool in request.tools) {
    if (tool.name == r'$web_search') {
      hasMoonshotBuiltin = true;
      tools.add({
        'type': 'builtin_function',
        'function': {'name': r'$web_search'},
      });
    } else {
      tools.add({
        'type': 'function',
        'function': {
          'name': tool.name,
          'description': tool.description,
          'parameters': tool.inputSchema,
        },
      });
    }
  }
  _applyCompletionsNativeSearch(
    payload,
    tools,
    request.nativeSearch,
    hasMoonshotBuiltin: hasMoonshotBuiltin,
  );
  // 未开放工具且未注入服务端搜索工具时不下发 tools 字段。
  if (tools.isNotEmpty) {
    payload['tools'] = tools;
  }
  _applyReasoningEffort(
    payload,
    request.reasoningEffort,
    compat.thinkingFormat,
    supported: supportsReasoning,
    supportsNone: compat.supportsReasoningEffortNone,
  );
  return mergeExtraBody(payload, request.extraBody);
}

void _applyCompletionsNativeSearch(
  Map<String, dynamic> payload,
  List<Map<String, dynamic>> tools,
  ResolvedNativeSearch? nativeSearch, {
  required bool hasMoonshotBuiltin,
}) {
  if (nativeSearch == null) return;
  switch (nativeSearch.strategy) {
    case NativeSearchStrategy.moonshotBuiltinSearch:
      if (!hasMoonshotBuiltin) {
        tools.add({
          'type': 'builtin_function',
          'function': {'name': r'$web_search'},
        });
      }
    case NativeSearchStrategy.zhipuWebSearch:
      tools.add({
        'type': 'web_search',
        'web_search': {'enable': true, 'search_result': true},
      });
    case NativeSearchStrategy.openaiChatWebSearch:
      payload['web_search_options'] = <String, dynamic>{
        if (nativeSearch.contextSize != NativeSearchContextSize.unspecified)
          'search_context_size': nativeSearch.contextSize.name,
      };
    case NativeSearchStrategy.openRouterWeb:
      payload['plugins'] = [
        {'id': 'web', 'max_results': nativeSearch.maxUses},
      ];
    case NativeSearchStrategy.qwenEnableSearch:
      payload['enable_search'] = true;
      payload['search_options'] = <String, dynamic>{
        'enable_source': true,
        if (nativeSearch.qwenStrategy != QwenSearchStrategy.unspecified)
          'search_strategy': nativeSearch.qwenStrategy.name,
      };
    case NativeSearchStrategy.xaiLiveSearch:
      payload['search_parameters'] = const {
        'mode': 'auto',
        'return_citations': true,
      };
    case NativeSearchStrategy.volcengineWebSearch:
      payload['web_search_options'] = const {'enable': true};
    case NativeSearchStrategy.providerBuiltin:
    case NativeSearchStrategy.auto:
    case NativeSearchStrategy.openaiResponses:
    case NativeSearchStrategy.codexStandaloneSearch:
    case NativeSearchStrategy.anthropicWebSearch:
    case NativeSearchStrategy.googleSearch:
    case NativeSearchStrategy.deepseekSearchApi:
      break;
  }
}

Future<List<Map<String, dynamic>>> _completionsMessages(
  ResolvedMessage message,
  OpenAiCompat compat,
  RequestAttachmentEncoder attachments,
  Map<String, String> toolNames,
) async {
  // 正文与附件按 part 顺序收集，保持「文字-图片-文字」的相对位置。
  final blocks = <Object>[];
  final calls = <ResolvedToolCall>[];
  final results = <ResolvedToolResult>[];
  final thinkings = <ResolvedReasoning>[];
  for (final part in message.parts) {
    switch (part) {
      case ResolvedText(:final text):
        if (text.isNotEmpty) blocks.add(text);
      case ResolvedImage(:final attachment):
        final payload = await attachments.encode(attachment);
        blocks.add(payload.isImage ? payload : (payload.text ?? ''));
      case ResolvedAudio(:final attachment):
        final payload = await attachments.encode(attachment);
        if (payload.isAudio && payload.audioFormat != null) {
          if (payload.metadataTag case final tag?) blocks.add(tag);
          blocks.add(payload);
        } else if (payload.isAudio) {
          // 未映射至 OpenAI Chat Completions input_audio.format 的音频保留路径标签并明确提示，避免静默丢弃。
          final notice =
              '[音频已省略：OpenAI Chat Completions 协议不支持该音频格式（${payload.mimeType}）]';
          blocks.add(
            payload.metadataTag == null
                ? notice
                : '${payload.metadataTag}\n$notice',
          );
        } else {
          final text = payload.text ?? '';
          if (text.isNotEmpty) blocks.add(text);
        }
      case ResolvedVideo(:final attachment):
        final payload = await attachments.encode(attachment);
        if (payload.isVideo) {
          if (payload.metadataTag case final tag?) blocks.add(tag);
          blocks.add(payload);
        } else {
          final text = payload.text ?? '';
          if (text.isNotEmpty) blocks.add(text);
        }
      case ResolvedToolCall():
        calls.add(part);
      case ResolvedToolResult():
        results.add(part);
      case ResolvedReasoning():
        thinkings.add(part);
    }
  }

  final reasoning = _reasoningFields(
    message,
    thinkings,
    hasCalls: calls.isNotEmpty,
  );
  final messages = <Map<String, dynamic>>[];
  if (blocks.isNotEmpty ||
      calls.isNotEmpty ||
      message.role == ChatRole.system) {
    messages.add({
      'role': _roleFor(message, compat),
      'content': _completionsContent(blocks),
      ...?reasoning,
      if (calls.isNotEmpty)
        'tool_calls': [
          for (final call in calls)
            {
              'id': call.callId,
              'type': 'function',
              'function': {
                'name': call.toolName,
                'arguments': encodeToolArguments(
                  call.arguments,
                  call.originalArgumentsJson,
                ),
              },
            },
        ],
    });
  }
  for (final result in results) {
    final toolName = toolNames[result.callId];
    messages.add({
      'role': 'tool',
      'tool_call_id': result.callId,
      // Moonshot `$web_search` 要求 role=tool 消息显式携带 name="$web_search"。
      if (toolName == r'$web_search') 'name': toolName,
      'content': toolResultTextWithOmittedImages(result),
    });
  }
  return messages;
}

/// 组装要回传的思考字段；没有可回传的内容时返回 null。
///
/// 结构化明细优先（OpenRouter 一类要求原样送回），其次是来源字段名；
/// 跨模型一律不回传——签名与明细只对生成它的模型有效。
Map<String, dynamic>? _reasoningFields(
  ResolvedMessage message,
  List<ResolvedReasoning> thinkings, {
  required bool hasCalls,
}) {
  if (thinkings.isEmpty || !message.sameModel) return null;
  for (final thinking in thinkings) {
    final details = thinking.providerData?['details'];
    if (details is List && details.isNotEmpty) {
      return {'reasoning_details': details};
    }
  }
  // 普通轮次不回传：只回 OpenAI 文档里没有的字段会被端点判为非法参数。
  if (!hasCalls) return null;
  for (final thinking in thinkings) {
    final field = thinking.providerData?['field'];
    if (field is! String || !_replayableReasoningFields.contains(field)) {
      continue;
    }
    final text = thinkings
        .map((entry) => entry.text)
        .where((entry) => entry.isNotEmpty)
        .join('\n');
    if (text.isEmpty) continue;
    return {field: text};
  }
  return null;
}

/// 端点认识、可以原样回传的思考字段名。
const _replayableReasoningFields = {
  'reasoning_content',
  'reasoning',
  'reasoning_text',
};

/// 没有附件时内容保持纯字符串，有附件时变为结构化数组。
Object _completionsContent(List<Object> blocks) {
  if (blocks.every((block) => block is String)) return blocks.join();
  return [
    for (final block in blocks)
      if (block is String)
        {'type': 'text', 'text': block}
      else if (block is AttachmentPayload && block.isAudio)
        {
          'type': 'input_audio',
          'input_audio': {
            'data': block.base64Data,
            'format': block.audioFormat,
          },
        }
      else if (block is AttachmentPayload && block.isVideo)
        {
          'type': 'video_url',
          'video_url': {'url': block.dataUri},
        }
      else
        {
          'type': 'image_url',
          'image_url': {'url': (block as AttachmentPayload).dataUri},
        },
  ];
}

String _systemRole(OpenAiCompat compat) =>
    compat.supportsDeveloperRole ? 'developer' : 'system';

/// 后台任务完成通知用于唤醒新一轮续答，按 `user` 角色下发（与 Anthropic / Google 适配层一致）。
/// 若沿用 `system` 角色，DeepSeek 等思考模式端点不会重置回合边界，会校验上一轮不含
/// `tool_calls` 的最终 `assistant` 回复是否携带 `reasoning_content` 并返回 400。
String _roleFor(ResolvedMessage message, OpenAiCompat compat) =>
    switch (message.role) {
      ChatRole.system =>
        message.runtimeContextSections.contains('task_completion')
            ? 'user'
            : _systemRole(compat),
      ChatRole.user => 'user',
      ChatRole.assistant => 'assistant',
      ChatRole.tool => 'tool',
    };

void _applyReasoningEffort(
  Map<String, dynamic> payload,
  ReasoningEffort effort,
  ThinkingFormat format, {
  required bool supported,
  bool supportsNone = false,
}) {
  // 模型未声明支持推理：不下发任何推理字段。
  if (!supported) return;
  switch (format) {
    case ThinkingFormat.openai:
      // 仅对明确支持显式关闭的网关（如 OpenCode）在 off 时下发 none，避免默认推理模型耗尽短输出预算；
      // 其他 OpenAI 兼容端点保持 off 不下发。
      if (effort != ReasoningEffort.off) {
        payload['reasoning_effort'] = effort.name;
      } else if (supportsNone) {
        payload['reasoning_effort'] = 'none';
      }
    case ThinkingFormat.openrouter:
      payload['reasoning'] = {
        'effort': effort == ReasoningEffort.off ? 'none' : effort.name,
      };
    case ThinkingFormat.deepseek:
      payload['thinking'] = {
        'type': effort == ReasoningEffort.off ? 'disabled' : 'enabled',
      };
    case ThinkingFormat.qwen:
      // qwen 只有开关语义：低等级视为关，中及以上才开启思考。
      payload['enable_thinking'] =
          effort != ReasoningEffort.off && effort != ReasoningEffort.low;
  }
}

/// OpenAI 兼容 chat/completions 协议实现（design 第五部分 §4.4）。
///
/// DeepSeek、Ollama、自定义网关等复用本协议，差异由
/// [OpenAiCompat]（baseUrl 嗅探 + profile 覆盖）声明。
class OpenAiCompletionsProvider implements CloseableAiProvider {
  factory OpenAiCompletionsProvider({
    required ProviderProfile profile,
    required String apiKey,
    Map<String, String> customHeaders = const {},
    ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
    Dio? dio,
  }) {
    return OpenAiCompletionsProvider._(
      profile,
      apiKey,
      customHeaders,
      proxy,
      dio,
    );
  }

  OpenAiCompletionsProvider._(
    this._profile,
    this._apiKey,
    this._customHeaders,
    this._proxy,
    this._injectedDio,
  );

  final ProviderProfile _profile;
  final String _apiKey;
  final Map<String, String> _customHeaders;
  final ResolvedProxyConfig _proxy;
  final Dio? _injectedDio;
  Dio? _fallbackDio;
  bool _streamIncludeUsageRejected = false;
  bool _reasoningNoneRejected = false;

  bool get _useRustDirect => _injectedDio == null && PhaseCore.isInitialized;

  ProviderTimeoutConfig get _timeouts => _profile.gatewayConfig.timeouts;

  Dio get _dio =>
      _injectedDio ??
      (_fallbackDio ??= createAppDio(
        baseUrl: _profile.baseUrl,
        proxy: _proxy,
        connectTimeout: _timeouts.connectTimeout,
        firstByteTimeout: _timeouts.firstByteTimeout,
        chunkIdleTimeout: _timeouts.chunkIdleTimeout,
      ));

  @override
  void close() {
    _fallbackDio?.close(force: true);
    _fallbackDio = null;
  }

  OpenAiCompat get _compat =>
      OpenAiCompat.resolve(_profile.baseUrl, _profile.compatOverrides);

  @override
  ApiProtocol get protocol => ApiProtocol.openaiCompletions;

  /// 免 Key 服务商不发送鉴权头；自定义加密头按大小写不敏感合并。
  Map<String, String> get _headers => mergeProviderHeaders(
    _profile.requiresKey ? {'Authorization': 'Bearer $_apiKey'} : const {},
    _customHeaders,
  );

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) {
    final controller = StreamController<ChatChunk>();
    StreamSubscription<ChatChunk>? activeSub;
    var cancelled = false;

    void start() async {
      try {
        final effectiveCompat =
            (_streamIncludeUsageRejected || _reasoningNoneRejected)
            ? OpenAiCompat(
                maxTokensField: _compat.maxTokensField,
                supportsDeveloperRole: _compat.supportsDeveloperRole,
                thinkingFormat: _compat.thinkingFormat,
                supportsStreamIncludeUsage: _streamIncludeUsageRejected
                    ? false
                    : _compat.supportsStreamIncludeUsage,
                supportsReasoningEffortNone: _reasoningNoneRejected
                    ? false
                    : _compat.supportsReasoningEffortNone,
              )
            : _compat;
        final basePayload =
            request.preparedPayload ??
            await buildCompletionsPayload(
              normalizeRequestReasoningEffort(_profile, request),
              compat: effectiveCompat,
              supportsImages: modelSupportsImages(_profile, request.modelId),
              supportsAudio: modelSupportsAudio(_profile, request.modelId),
              supportsVideo: modelSupportsVideo(_profile, request.modelId),
              supportsReasoning: modelSupportsReasoning(
                _profile,
                request.modelId,
              ),
            );
        if (cancelled) return;
        var payload = basePayload;
        if (request.preparedPayload != null) {
          final stripStreamOptions =
              _streamIncludeUsageRejected &&
              payload.containsKey('stream_options');
          final stripReasoningNone =
              _reasoningNoneRejected && payload['reasoning_effort'] == 'none';
          if (stripStreamOptions || stripReasoningNone) {
            payload = Map<String, dynamic>.of(payload);
            if (stripStreamOptions) payload.remove('stream_options');
            if (stripReasoningNone) payload.remove('reasoning_effort');
          }
        }
        final uri = resolveEndpoint(_profile.baseUrl, 'chat/completions');
        final routed = await routePromptCache(
          _profile,
          request,
          uri,
          payload,
          _headers,
        );
        if (cancelled) return;
        final canFallbackStreamOptions =
            !_streamIncludeUsageRejected &&
            routed.payload.containsKey('stream_options') &&
            request.extraBody?.containsKey('stream_options') != true;
        final canFallbackReasoningNone =
            !_reasoningNoneRejected &&
            routed.payload['reasoning_effort'] == 'none' &&
            request.extraBody?.containsKey('reasoning_effort') != true;

        Stream<ChatChunk> openStream(
          Map<String, dynamic> body,
          Map<String, String> headers,
        ) {
          request.onDispatch?.call(
            DispatchedRequestEvent(
              protocol: protocol,
              uri: uri,
              headers: headers,
              payload: body,
              dispatchedAt: DateTime.now(),
              cacheScope: request.cacheScope,
            ),
          );
          final raw = _useRustDirect
              ? PhaseNetClient.streamChat(
                  protocol: protocol,
                  uri: uri,
                  payload: body,
                  headers: headers,
                  proxy: _proxy,
                  connectTimeout: _timeouts.connectTimeout,
                  firstByteTimeout: _timeouts.firstByteTimeout,
                  chunkIdleTimeout: _timeouts.chunkIdleTimeout,
                )
              : postSseStream(
                  dio: _dio,
                  uri: uri,
                  payload: body,
                  headers: headers,
                  decode: OpenAiSseDecoder.decode,
                  receiveTimeout: _timeouts.firstByteTimeout,
                  chunkTimeout: _timeouts.chunkIdleTimeout,
                );
          return normalizeOpenAiUsage(raw, request.modelId);
        }

        void listenAttempt(
          Map<String, dynamic> body,
          Map<String, String> headers, {
          required bool allowStreamOptionsFallback,
          required bool allowReasoningNoneFallback,
        }) {
          if (cancelled) return;
          var emittedNonError = false;
          var retrying = false;

          bool tryCompatFallback(ProviderError err) {
            if (retrying || cancelled || emittedNonError) return false;
            if (err.category != ProviderErrorCategory.invalidRequest) {
              return false;
            }
            if (allowStreamOptionsFallback &&
                _looksLikeStreamOptionsRejection(err.message)) {
              retrying = true;
              _streamIncludeUsageRejected = true;
              final oldSub = activeSub;
              activeSub = null;
              if (oldSub != null) unawaited(oldSub.cancel());
              final retryPayload = Map<String, dynamic>.of(body)
                ..remove('stream_options');
              listenAttempt(
                retryPayload,
                headers,
                allowStreamOptionsFallback: false,
                allowReasoningNoneFallback: allowReasoningNoneFallback,
              );
              return true;
            }
            if (allowReasoningNoneFallback &&
                _looksLikeReasoningNoneRejection(err.message)) {
              retrying = true;
              _reasoningNoneRejected = true;
              final oldSub = activeSub;
              activeSub = null;
              if (oldSub != null) unawaited(oldSub.cancel());
              final retryPayload = Map<String, dynamic>.of(body)
                ..remove('reasoning_effort');
              listenAttempt(
                retryPayload,
                headers,
                allowStreamOptionsFallback: allowStreamOptionsFallback,
                allowReasoningNoneFallback: false,
              );
              return true;
            }
            return false;
          }

          activeSub = openStream(body, headers).listen(
            (chunk) {
              if (cancelled || retrying) return;
              if (chunk is ResponseError && tryCompatFallback(chunk.error)) {
                return;
              }
              if (chunk is! ResponseError) emittedNonError = true;
              if (!controller.isClosed) controller.add(chunk);
            },
            onError: (Object error, StackTrace stackTrace) {
              if (cancelled || retrying) return;
              if (error is ProviderError && tryCompatFallback(error)) {
                return;
              }
              if (!controller.isClosed) {
                controller.addError(error, stackTrace);
                unawaited(controller.close());
              }
            },
            onDone: () {
              if (cancelled || retrying) return;
              if (!controller.isClosed) unawaited(controller.close());
            },
            cancelOnError: true,
          );
        }

        listenAttempt(
          routed.payload,
          routed.headers,
          allowStreamOptionsFallback: canFallbackStreamOptions,
          allowReasoningNoneFallback: canFallbackReasoningNone,
        );
      } catch (error, stackTrace) {
        if (!cancelled && !controller.isClosed) {
          controller.addError(error, stackTrace);
          unawaited(controller.close());
        }
      }
    }

    controller
      ..onListen = start
      ..onPause = () {
        activeSub?.pause();
      }
      ..onResume = () {
        activeSub?.resume();
      }
      ..onCancel = () async {
        cancelled = true;
        final sub = activeSub;
        activeSub = null;
        if (sub != null) {
          await sub.cancel();
        }
      };
    return controller.stream;
  }

  static bool _looksLikeStreamOptionsRejection(String message) {
    final lower = message.toLowerCase();
    return lower.contains('stream_options') || lower.contains('include_usage');
  }

  static bool _looksLikeReasoningNoneRejection(String message) {
    final lower = message.toLowerCase();
    return lower.contains('reasoning_effort') ||
        (lower.contains('reasoning') && lower.contains('none'));
  }

  @override
  Future<List<ProfileModel>> listModels() async {
    final uri = resolveEndpoint(_profile.baseUrl, 'models');
    if (_useRustDirect) {
      final json = await PhaseNetClient.getJson(
        uri,
        headers: _headers,
        proxy: _proxy,
        connectTimeout: _timeouts.connectTimeout,
        firstByteTimeout: _timeouts.firstByteTimeout,
        chunkIdleTimeout: _timeouts.chunkIdleTimeout,
      );
      final data = json?['data'];
      if (data is! List) return const [];
      return [
        for (final item in data)
          if (item is Map<String, dynamic> && item['id'] is String)
            ProfileModel(id: item['id'] as String),
      ];
    }
    try {
      final response = await _dio.getUri<Map<String, dynamic>>(
        uri,
        options: Options(
          headers: _headers,
          receiveTimeout: _timeouts.firstByteTimeout,
        ),
      );
      final data = response.data?['data'];
      if (data is! List) {
        return const [];
      }
      return [
        for (final item in data)
          if (item is Map<String, dynamic> && item['id'] is String)
            ProfileModel(id: item['id'] as String),
      ];
    } on DioException catch (e) {
      throw mapDioExceptionToProviderError(e);
    }
  }
}
