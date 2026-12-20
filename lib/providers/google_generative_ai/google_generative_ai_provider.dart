import 'package:dio/dio.dart';

import '../../core/error/provider_error.dart';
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
import 'google_decoder.dart';

/// Google Generative AI 协议实现
///（POST {baseUrl}/v1beta/models/{model}:streamGenerateContent?alt=sse）。
class GoogleGenerativeAiProvider implements CloseableAiProvider {
  factory GoogleGenerativeAiProvider({
    required ProviderProfile profile,
    required String apiKey,
    Map<String, String> customHeaders = const {},
    ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
    Dio? dio,
  }) {
    return GoogleGenerativeAiProvider._(
      profile,
      apiKey,
      customHeaders,
      proxy,
      dio,
    );
  }

  GoogleGenerativeAiProvider._(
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
  ApiProtocol get protocol => ApiProtocol.googleGenerativeAi;

  /// 免 Key 服务商不发送鉴权头；自定义加密头按大小写不敏感合并。
  Map<String, String> get _headers => mergeProviderHeaders(
    _profile.requiresKey ? {'x-goog-api-key': _apiKey} : const {},
    _customHeaders,
  );

  @override
  Stream<ChatChunk> streamChat(ChatRequest request) async* {
    final payload =
        request.preparedPayload ??
        await buildGooglePayload(
          normalizeRequestReasoningEffort(_profile, request),
          supportsImages: modelSupportsImages(_profile, request.modelId),
          supportsAudio: modelSupportsAudio(_profile, request.modelId),
          supportsVideo: modelSupportsVideo(_profile, request.modelId),
          supportsReasoning: modelSupportsReasoning(_profile, request.modelId),
        );
    final uri = resolveEndpoint(
      _profile.baseUrl,
      'v1beta/models/${request.modelId}:streamGenerateContent?alt=sse',
    );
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
      // 协议状态块写入当次模型 id，与后续请求绑定。
      decode: GoogleSseDecoder.decode,
      receiveTimeout: _timeouts.firstByteTimeout,
      chunkTimeout: _timeouts.chunkIdleTimeout,
    );
  }

  @override
  Future<List<ProfileModel>> listModels() async {
    final uri = resolveEndpoint(_profile.baseUrl, 'v1beta/models');
    try {
      return await _fetchGoogleModels(uri);
    } on ProviderError catch (e) {
      final fallback = _openCodeModelsFallbackUri();
      if (fallback != null &&
          e.category == ProviderErrorCategory.invalidRequest) {
        return _fetchOpenCodeFallbackModels(fallback);
      }
      rethrow;
    }
  }

  Future<List<ProfileModel>> _fetchGoogleModels(Uri uri) async {
    if (_useRustDirect) {
      final json = await PhaseNetClient.getJson(
        uri,
        headers: _headers,
        proxy: _proxy,
        connectTimeout: _timeouts.connectTimeout,
        firstByteTimeout: _timeouts.firstByteTimeout,
        chunkIdleTimeout: _timeouts.chunkIdleTimeout,
      );
      return _parseGoogleModels(json);
    }
    try {
      final response = await _dio.getUri<Map<String, dynamic>>(
        uri,
        options: Options(
          headers: _headers,
          receiveTimeout: _timeouts.firstByteTimeout,
        ),
      );
      return _parseGoogleModels(response.data);
    } on DioException catch (e) {
      throw mapDioExceptionToProviderError(e);
    }
  }

  List<ProfileModel> _parseGoogleModels(Map<String, dynamic>? json) {
    final models = json?['models'];
    if (models is! List) return const [];
    return [
      for (final item in models)
        if (item is Map<String, dynamic> && item['name'] is String)
          ProfileModel(
            // name 形如 models/gemini-x，调用时只需要 id 部分。
            id: (item['name'] as String).replaceFirst('models/', ''),
            displayName: item['displayName'] is String
                ? item['displayName'] as String
                : null,
          ),
    ];
  }

  /// OpenCode / OpenCode Go 的 Google 路径不暴露 `/v1beta/models`，回退到同级 `/openai/v1/models`。
  Uri? _openCodeModelsFallbackUri() {
    final parsed = Uri.tryParse(_profile.baseUrl.trim());
    if (parsed == null ||
        parsed.scheme != 'https' ||
        parsed.host.toLowerCase() != 'opencode.ai') {
      return null;
    }
    final normalizedPath = parsed.path.replaceFirst(RegExp(r'/+$'), '');
    if (!normalizedPath.endsWith('/google')) return null;
    final prefix = normalizedPath.substring(
      0,
      normalizedPath.length - '/google'.length,
    );
    return parsed.replace(path: '$prefix/openai/v1/models', query: null);
  }

  Future<List<ProfileModel>> _fetchOpenCodeFallbackModels(Uri uri) async {
    final headers = mergeProviderHeaders(
      _profile.requiresKey ? {'Authorization': 'Bearer $_apiKey'} : const {},
      _customHeaders,
    );
    Map<String, dynamic>? json;
    if (_useRustDirect) {
      json = await PhaseNetClient.getJson(
        uri,
        headers: headers,
        proxy: _proxy,
        connectTimeout: _timeouts.connectTimeout,
        firstByteTimeout: _timeouts.firstByteTimeout,
        chunkIdleTimeout: _timeouts.chunkIdleTimeout,
      );
    } else {
      try {
        final response = await _dio.getUri<Map<String, dynamic>>(
          uri,
          options: Options(
            headers: headers,
            receiveTimeout: _timeouts.firstByteTimeout,
          ),
        );
        json = response.data;
      } on DioException catch (e) {
        throw mapDioExceptionToProviderError(e);
      }
    }
    final data = json?['data'];
    if (data is! List) return const [];
    return [
      for (final item in data)
        if (item is Map<String, dynamic> && item['id'] is String)
          ProfileModel(id: item['id'] as String),
    ];
  }
}
