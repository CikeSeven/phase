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
import '../provider_headers.dart';
import '../openai_cache_routing.dart';
import '../request_dispatch_observer.dart';
import '../sse_transport.dart';
import 'responses_decoder.dart';

/// OpenAI Responses API 协议实现（POST {baseUrl}/responses）。
class OpenAiResponsesProvider implements CloseableAiProvider {
  factory OpenAiResponsesProvider({
    required ProviderProfile profile,
    required String apiKey,
    Map<String, String> customHeaders = const {},
    ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
    Dio? dio,
  }) {
    return OpenAiResponsesProvider._(
      profile,
      apiKey,
      customHeaders,
      proxy,
      dio,
    );
  }

  OpenAiResponsesProvider._(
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

  @override
  ApiProtocol get protocol => ApiProtocol.openaiResponses;

  /// 免 Key 服务商不发送鉴权头；自定义加密头按大小写不敏感合并。
  Map<String, String> get _headers => mergeProviderHeaders(
    _profile.requiresKey ? {'Authorization': 'Bearer $_apiKey'} : const {},
    _customHeaders,
  );

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) async* {
    final payload =
        request.preparedPayload ??
        await buildResponsesPayload(
          normalizeRequestReasoningEffort(_profile, request),
          supportsImages: modelSupportsImages(_profile, request.modelId),
          supportsAudio: modelSupportsAudio(_profile, request.modelId),
          supportsVideo: modelSupportsVideo(_profile, request.modelId),
          supportsReasoning: modelSupportsReasoning(_profile, request.modelId),
        );
    final uri = resolveEndpoint(_profile.baseUrl, 'responses');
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
    final stream = _useRustDirect
        ? PhaseNetClient.streamChat(
            protocol: protocol,
            uri: uri,
            payload: routed.payload,
            headers: routed.headers,
            proxy: _proxy,
            connectTimeout: _timeouts.connectTimeout,
            firstByteTimeout: _timeouts.firstByteTimeout,
            chunkIdleTimeout: _timeouts.chunkIdleTimeout,
          )
        : postSseStream(
            dio: _dio,
            uri: uri,
            payload: routed.payload,
            headers: routed.headers,
            decode: ResponsesSseDecoder.decode,
            receiveTimeout: _timeouts.firstByteTimeout,
            chunkTimeout: _timeouts.chunkIdleTimeout,
          );
    yield* normalizeOpenAiUsage(stream, request.modelId);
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
