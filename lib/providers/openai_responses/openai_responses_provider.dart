import 'package:dio/dio.dart';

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
      dio ?? createAppDio(baseUrl: profile.baseUrl, proxy: proxy),
      dio == null,
    );
  }

  OpenAiResponsesProvider._(
    this._profile,
    this._apiKey,
    this._customHeaders,
    this._dio,
    this._ownsDio,
  );

  final ProviderProfile _profile;
  final String _apiKey;
  final Map<String, String> _customHeaders;
  final Dio _dio;
  final bool _ownsDio;

  @override
  void close() {
    if (_ownsDio) _dio.close(force: true);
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
    yield* postSseStream(
      dio: _dio,
      uri: resolveEndpoint(_profile.baseUrl, 'responses'),
      payload:
          request.preparedPayload ??
          await buildResponsesPayload(
            request,
            supportsImages: modelSupportsImages(_profile, request.modelId),
            supportsReasoning: modelSupportsReasoning(
              _profile,
              request.modelId,
            ),
          ),
      headers: _headers,
      decode: ResponsesSseDecoder.decode,
    );
  }

  @override
  Future<List<ProfileModel>> listModels() async {
    try {
      final response = await _dio.getUri<Map<String, dynamic>>(
        resolveEndpoint(_profile.baseUrl, 'models'),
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
