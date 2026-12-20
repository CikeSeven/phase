import 'package:dio/dio.dart';

import '../../core/native/phase_core.dart';
import '../../core/native/phase_net_client.dart';
import '../../data/datasources/remote/dio_client.dart';
import '../../data/models/api_protocol.dart';
import '../../data/models/chat_chunk.dart';
import '../../data/models/chat_request.dart';
import '../../data/models/profile_model.dart';
import '../../data/models/provider_gateway.dart';
import '../../data/models/provider_profile.dart';
import '../ai_provider.dart';
import '../attachment_encoder.dart';
import '../dio_failure_mapper.dart';
import '../openai_cache_routing.dart';
import '../provider_headers.dart';
import '../request_dispatch_observer.dart';
import '../sse_transport.dart';
import 'anthropic_decoder.dart';

/// Anthropic Messages API 协议实现（POST {baseUrl}/v1/messages）。
class AnthropicMessagesProvider implements CloseableAiProvider {
  factory AnthropicMessagesProvider({
    required ProviderProfile profile,
    required String apiKey,
    Map<String, String> customHeaders = const {},
    ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
    Dio? dio,
  }) {
    return AnthropicMessagesProvider._(
      profile,
      apiKey,
      customHeaders,
      proxy,
      dio,
    );
  }

  AnthropicMessagesProvider._(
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

  static const _anthropicVersion = '2023-06-01';

  @override
  ApiProtocol get protocol => ApiProtocol.anthropicMessages;

  /// 免 Key 服务商只发送协议版本头；自定义加密头按大小写不敏感合并。
  Map<String, String> get _headers => mergeProviderHeaders({
    if (_profile.requiresKey) 'x-api-key': _apiKey,
    'anthropic-version': _anthropicVersion,
  }, _customHeaders);

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) async* {
    final payload =
        request.preparedPayload ??
        await buildAnthropicPayload(
          normalizeRequestReasoningEffort(_profile, request),
          supportsImages: modelSupportsImages(_profile, request.modelId),
          supportsAudio: modelSupportsAudio(_profile, request.modelId),
          supportsVideo: modelSupportsVideo(_profile, request.modelId),
          supportsReasoning: modelSupportsReasoning(_profile, request.modelId),
          cacheRetention: _profile.gatewayConfig.anthropicCacheRetention,
        );
    final uri = resolveEndpoint(_profile.baseUrl, 'v1/messages');
    final routed = await routePromptCache(
      _profile,
      request,
      uri,
      payload,
      _headers,
    );
    request.onDispatch?.call(
      DispatchedRequestEvent(
        protocol: protocol,
        uri: uri,
        headers: routed.headers,
        payload: routed.payload,
        dispatchedAt: DateTime.now(),
        cacheScope: request.cacheScope,
      ),
    );
    if (_useRustDirect) {
      yield* PhaseNetClient.streamChat(
        protocol: protocol,
        uri: uri,
        payload: routed.payload,
        headers: routed.headers,
        proxy: _proxy,
        connectTimeout: _timeouts.connectTimeout,
        firstByteTimeout: _timeouts.firstByteTimeout,
        chunkIdleTimeout: _timeouts.chunkIdleTimeout,
      );
      return;
    }
    yield* postSseStream(
      dio: _dio,
      uri: uri,
      payload: routed.payload,
      headers: routed.headers,
      decode: AnthropicSseDecoder.decode,
      receiveTimeout: _timeouts.firstByteTimeout,
      chunkTimeout: _timeouts.chunkIdleTimeout,
    );
  }

  @override
  Future<List<ProfileModel>> listModels() async {
    final uri = resolveEndpoint(_profile.baseUrl, 'v1/models');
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
            ProfileModel(
              id: item['id'] as String,
              displayName: item['display_name'] is String
                  ? item['display_name'] as String
                  : null,
            ),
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
            ProfileModel(
              id: item['id'] as String,
              displayName: item['display_name'] is String
                  ? item['display_name'] as String
                  : null,
            ),
      ];
    } on DioException catch (e) {
      throw mapDioExceptionToProviderError(e);
    }
  }
}
