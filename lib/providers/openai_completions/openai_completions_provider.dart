import 'dart:async';
import 'dart:collection';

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
  bool supportsReasoning = true,
}) async {
  final attachments = RequestAttachmentEncoder(supportsImages: supportsImages);
  final messages = <Map<String, dynamic>>[];
  if (request.systemPrompt.isNotEmpty) {
    messages.add({
      'role': _systemRole(compat),
      'content': request.systemPrompt,
    });
  }
  for (final message in expandToolResultImages(request.messages)) {
    messages.addAll(await _completionsMessages(message, compat, attachments));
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
  // 未开放工具时不下发工具定义。
  if (request.tools.isNotEmpty) {
    payload['tools'] = [
      for (final tool in request.tools)
        {
          'type': 'function',
          'function': {
            'name': tool.name,
            'description': tool.description,
            'parameters': tool.inputSchema,
          },
        },
    ];
  }
  _applyReasoningEffort(
    payload,
    request.reasoningEffort,
    compat.thinkingFormat,
    supported: supportsReasoning,
  );
  return mergeExtraBody(payload, request.extraBody);
}

Future<List<Map<String, dynamic>>> _completionsMessages(
  ResolvedMessage message,
  OpenAiCompat compat,
  RequestAttachmentEncoder attachments,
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
    messages.add({
      'role': 'tool',
      'tool_call_id': result.callId,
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
}) {
  // 模型未声明支持推理：不下发任何推理字段。
  if (!supported) return;
  switch (format) {
    case ThinkingFormat.openai:
      // openai 格式没有通用的「关闭」取值（部分端点拒绝 none），off 不下发。
      if (effort != ReasoningEffort.off) {
        payload['reasoning_effort'] = effort.name;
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

  /// 跨子轮与短生命周期实例共享的 `stream_options.include_usage` 不兼容端点/模型缓存（有界 LRU）。
  static const _maxCompatCacheEntries = 128;
  static final LinkedHashSet<String> _rejectedIncludeUsageEndpoints =
      LinkedHashSet<String>();

  static void clearStreamIncludeUsageCache() =>
      _rejectedIncludeUsageEndpoints.clear();

  String _includeUsageCacheKey(String modelId) =>
      '${_profile.id}|${_profile.baseUrl.trim()}|$modelId';

  bool _isIncludeUsageRejectedFor(String modelId) {
    if (_profile.compatOverrides?.supportsStreamIncludeUsage == true) {
      return false;
    }
    return _streamIncludeUsageRejected ||
        _rejectedIncludeUsageEndpoints.contains(_includeUsageCacheKey(modelId));
  }

  void _rememberIncludeUsageRejected(String modelId) {
    _streamIncludeUsageRejected = true;
    final key = _includeUsageCacheKey(modelId);
    _rejectedIncludeUsageEndpoints.remove(key);
    _rejectedIncludeUsageEndpoints.add(key);
    while (_rejectedIncludeUsageEndpoints.length > _maxCompatCacheEntries) {
      _rejectedIncludeUsageEndpoints.remove(
        _rejectedIncludeUsageEndpoints.first,
      );
    }
  }

  bool get _useRustDirect => _injectedDio == null && PhaseCore.isInitialized;

  Dio get _dio =>
      _injectedDio ??
      (_fallbackDio ??= createAppDio(baseUrl: _profile.baseUrl, proxy: _proxy));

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
        final includeUsageRejected = _isIncludeUsageRejectedFor(
          request.modelId,
        );
        final effectiveCompat = includeUsageRejected
            ? OpenAiCompat(
                maxTokensField: _compat.maxTokensField,
                supportsDeveloperRole: _compat.supportsDeveloperRole,
                thinkingFormat: _compat.thinkingFormat,
                supportsStreamIncludeUsage: false,
              )
            : _compat;
        final basePayload =
            request.preparedPayload ??
            await buildCompletionsPayload(
              request,
              compat: effectiveCompat,
              supportsImages: modelSupportsImages(_profile, request.modelId),
              supportsReasoning: modelSupportsReasoning(
                _profile,
                request.modelId,
              ),
            );
        if (cancelled) return;
        final payload =
            includeUsageRejected &&
                request.preparedPayload != null &&
                basePayload.containsKey('stream_options')
            ? (Map<String, dynamic>.of(basePayload)..remove('stream_options'))
            : basePayload;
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
            !includeUsageRejected &&
            routed.payload.containsKey('stream_options') &&
            request.extraBody?.containsKey('stream_options') != true;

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
                )
              : postSseStream(
                  dio: _dio,
                  uri: uri,
                  payload: body,
                  headers: headers,
                  decode: OpenAiSseDecoder.decode,
                );
          return normalizeOpenAiUsage(raw, request.modelId);
        }

        void listenAttempt(
          Map<String, dynamic> body,
          Map<String, String> headers, {
          required bool allowFallback,
        }) {
          if (cancelled) return;
          var emittedNonError = false;
          var retrying = false;

          void triggerFallback() {
            if (retrying || cancelled) return;
            retrying = true;
            _rememberIncludeUsageRejected(request.modelId);
            final oldSub = activeSub;
            activeSub = null;
            if (oldSub != null) unawaited(oldSub.cancel());
            final retryPayload = Map<String, dynamic>.of(body)
              ..remove('stream_options');
            listenAttempt(retryPayload, headers, allowFallback: false);
          }

          activeSub = openStream(body, headers).listen(
            (chunk) {
              if (cancelled || retrying) return;
              if (chunk is ResponseError &&
                  allowFallback &&
                  !emittedNonError &&
                  chunk.error.category ==
                      ProviderErrorCategory.invalidRequest &&
                  _looksLikeStreamOptionsRejection(chunk.error.message)) {
                triggerFallback();
                return;
              }
              if (chunk is! ResponseError) emittedNonError = true;
              if (!controller.isClosed) controller.add(chunk);
            },
            onError: (Object error, StackTrace stackTrace) {
              if (cancelled || retrying) return;
              if (error is ProviderError &&
                  allowFallback &&
                  !emittedNonError &&
                  error.category == ProviderErrorCategory.invalidRequest &&
                  _looksLikeStreamOptionsRejection(error.message)) {
                triggerFallback();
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
          allowFallback: canFallbackStreamOptions,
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
    return lower.contains('stream_options') ||
        lower.contains('include_usage') ||
        lower.contains('unknown parameter') ||
        lower.contains('unrecognized request argument') ||
        lower.contains('extra_forbidden');
  }

  @override
  Future<List<ProfileModel>> listModels() async {
    final uri = resolveEndpoint(_profile.baseUrl, 'models');
    if (_useRustDirect) {
      final json = await PhaseNetClient.getJson(
        uri,
        headers: _headers,
        proxy: _proxy,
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
        options: Options(headers: _headers),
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
