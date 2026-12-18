import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import '../core/error/failure.dart';
import '../core/error/provider_error.dart';
import '../data/datasources/remote/dio_client.dart';
import '../data/models/api_protocol.dart';
import '../data/models/memory_vector_codec.dart';
import '../data/models/provider_gateway.dart';
import '../data/models/provider_profile.dart';
import '../data/models/token_usage.dart';
import 'dio_failure_mapper.dart';
import 'provider_headers.dart';
import 'sse_transport.dart';

/// 向量编码任务用途（Google `embedContent` 支持按查询与文档区分编码空间）。
enum EmbeddingTaskType {
  /// 检索查询词编码。
  query,

  /// 待入库记忆文档编码。
  document,
}

/// 单次向量化请求参数。
class EmbeddingRequest {
  const EmbeddingRequest({
    required this.modelId,
    required this.inputs,
    this.taskType = EmbeddingTaskType.document,
    this.outputDimension,
  });

  final String modelId;
  final List<String> inputs;
  final EmbeddingTaskType taskType;

  /// 可选显式输出维度（部分 OpenAI / Google 向量模型支持）。
  final int? outputDimension;
}

/// 单次向量化响应结果：按原始输入下标一一对齐并完成数值有效性校验。
class EmbeddingBatchResult {
  const EmbeddingBatchResult({
    required this.vectors,
    required this.dimension,
    required this.modelKey,
    this.responseModelId,
    this.usage,
  });

  /// 与 `request.inputs` 等长且一一对应的有效有限非零向量列表。
  final List<List<double>> vectors;
  final int dimension;
  final String modelKey;
  final String? responseModelId;
  final TokenUsage? usage;
}

/// 向量模型协议统一抽象（支持远端协议实现，端侧实现亦可复用同一接口）。
abstract class EmbeddingProvider {
  ApiProtocol get protocol;

  /// 当前服务商协议是否支持向量接口。
  bool get isSupported;

  /// 生成不含密钥的稳定向量空间键，区分服务商、端点、模型、输出维度与配对编码配置。
  String modelKeyFor({required String modelId, int? outputDimension});

  /// 批量将输入文本编码为稠密向量，支持取消令牌；失败抛 [ProviderError] 或 [OperationFailure]。
  Future<EmbeddingBatchResult> embed(
    EmbeddingRequest request, {
    CancelToken? cancelToken,
  });
}

abstract interface class CloseableEmbeddingProvider
    implements EmbeddingProvider {
  void close();
}

void closeEmbeddingProvider(EmbeddingProvider? provider) {
  if (provider is CloseableEmbeddingProvider) {
    provider.close();
  }
}

/// 构造 OpenAI 兼容 `/embeddings` 请求体（纯函数便于单测）。
Map<String, dynamic> buildOpenAiEmbeddingPayload(EmbeddingRequest request) => {
  'model': request.modelId,
  'input': request.inputs,
  'encoding_format': 'float',
  if (request.outputDimension != null && request.outputDimension! > 0)
    'dimensions': request.outputDimension,
};

/// 解析并严格校验 OpenAI 兼容 `/embeddings` 响应：
/// 校验数量、原始 `index` 完整覆盖 `0..n-1`（支持乱序响应按 index 归位，缺项/重复/越界整批拒绝）、
/// 维度一致、全部为有限浮点数且 L2 范数非零。
EmbeddingBatchResult parseOpenAiEmbeddingResponse(
  Object? rawData, {
  required int expectedCount,
  required String modelKey,
  int? expectedDimension,
}) {
  final map = _decodeJsonMap(rawData, 'OpenAI 向量响应格式无效');
  final dataList = map['data'];
  if (dataList is! List || dataList.length != expectedCount) {
    throw ProviderError(
      ProviderErrorCategory.providerError,
      '向量响应数量与输入不匹配（期望 $expectedCount，实际 ${dataList is List ? dataList.length : 0}）',
      retryable: false,
    );
  }
  final ordered = List<List<double>?>.filled(expectedCount, null);
  int? dim = expectedDimension;
  for (var i = 0; i < dataList.length; i++) {
    final item = dataList[i];
    if (item is! Map) {
      throw const ProviderError(
        ProviderErrorCategory.providerError,
        '向量响应项结构无效',
        retryable: false,
      );
    }
    final rawIdx = item['index'];
    if (rawIdx is! num || rawIdx.toInt() != rawIdx) {
      throw const ProviderError(
        ProviderErrorCategory.providerError,
        '向量响应缺少有效输入序号 index，拒绝写入',
        retryable: false,
      );
    }
    final idx = rawIdx.toInt();
    if (idx < 0 || idx >= expectedCount || ordered[idx] != null) {
      throw ProviderError(
        ProviderErrorCategory.providerError,
        '向量响应序号越界或重复（index=$idx），拒绝写入',
        retryable: false,
      );
    }
    final vec = _parseAndValidateVector(item['embedding'], expectedDim: dim);
    dim ??= vec.length;
    ordered[idx] = vec;
  }
  if (ordered.any((v) => v == null) || dim == null || dim <= 0) {
    throw const ProviderError(
      ProviderErrorCategory.providerError,
      '向量响应未能完整对应所有输入项',
      retryable: false,
    );
  }
  TokenUsage? usage;
  final rawUsage = map['usage'];
  if (rawUsage is Map) {
    final promptTokens = (rawUsage['prompt_tokens'] as num?)?.toInt();
    final totalTokens = (rawUsage['total_tokens'] as num?)?.toInt();
    if (promptTokens != null || totalTokens != null) {
      usage = TokenUsage(
        promptTokens: promptTokens ?? totalTokens,
        outputTokens: 0,
        totalTokens: totalTokens ?? promptTokens,
      );
    }
  }
  final responseModel = map['model'] as String?;
  return EmbeddingBatchResult(
    vectors: [for (final v in ordered) v!],
    dimension: dim,
    modelKey: modelKey,
    responseModelId: responseModel,
    usage: usage,
  );
}

/// 构造 Google Generative AI 单条 `embedContent` 请求体。
Map<String, dynamic> buildGoogleSingleEmbeddingPayload({
  required String modelId,
  required String input,
  required EmbeddingTaskType taskType,
  int? outputDimension,
}) => {
  'model': _googleModelResourceName(modelId),
  'content': {
    'parts': [
      {'text': input},
    ],
  },
  'taskType': _googleTaskType(taskType),
  if (outputDimension != null && outputDimension > 0)
    'outputDimensionality': outputDimension,
};

/// 构造 Google Generative AI 批量 `batchEmbedContents` 请求体。
Map<String, dynamic> buildGoogleBatchEmbeddingPayload(
  EmbeddingRequest request,
) => {
  'requests': [
    for (final input in request.inputs)
      buildGoogleSingleEmbeddingPayload(
        modelId: request.modelId,
        input: input,
        taskType: request.taskType,
        outputDimension: request.outputDimension,
      ),
  ],
};

/// 解析并校验 Google `embedContent` 单条响应。
EmbeddingBatchResult parseGoogleSingleEmbeddingResponse(
  Object? rawData, {
  required String modelKey,
  required String modelId,
  int? expectedDimension,
}) {
  final map = _decodeJsonMap(rawData, 'Google 向量响应格式无效');
  final embeddingObj = map['embedding'];
  if (embeddingObj is! Map) {
    throw const ProviderError(
      ProviderErrorCategory.providerError,
      'Google 向量响应缺少 embedding 字段',
      retryable: false,
    );
  }
  final vec = _parseAndValidateVector(
    embeddingObj['values'],
    expectedDim: expectedDimension,
  );
  return EmbeddingBatchResult(
    vectors: [vec],
    dimension: vec.length,
    modelKey: modelKey,
    responseModelId: modelId,
  );
}

/// 解析并校验 Google `batchEmbedContents` 批量响应（与请求顺序严格一一对应）。
EmbeddingBatchResult parseGoogleBatchEmbeddingResponse(
  Object? rawData, {
  required int expectedCount,
  required String modelKey,
  required String modelId,
  int? expectedDimension,
}) {
  final map = _decodeJsonMap(rawData, 'Google 批量向量响应格式无效');
  final list = map['embeddings'];
  if (list is! List || list.length != expectedCount) {
    throw ProviderError(
      ProviderErrorCategory.providerError,
      'Google 批量向量数量与输入不匹配（期望 $expectedCount，实际 ${list is List ? list.length : 0}）',
      retryable: false,
    );
  }
  final vectors = <List<double>>[];
  int? dim = expectedDimension;
  for (final item in list) {
    if (item is! Map) {
      throw const ProviderError(
        ProviderErrorCategory.providerError,
        'Google 批量向量项结构无效',
        retryable: false,
      );
    }
    final vec = _parseAndValidateVector(item['values'], expectedDim: dim);
    dim ??= vec.length;
    vectors.add(vec);
  }
  if (dim == null || dim <= 0) {
    throw const ProviderError(
      ProviderErrorCategory.providerError,
      'Google 批量向量结果为空',
      retryable: false,
    );
  }
  return EmbeddingBatchResult(
    vectors: vectors,
    dimension: dim,
    modelKey: modelKey,
    responseModelId: modelId,
  );
}

/// OpenAI 兼容 `/embeddings` 协议实现（`openaiCompletions` 与 `openaiResponses` 共用）。
class OpenAiEmbeddingProvider implements CloseableEmbeddingProvider {
  OpenAiEmbeddingProvider({
    required ProviderProfile profile,
    required String apiKey,
    Map<String, String> customHeaders = const {},
    ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
    Dio? dio,
  }) : this._(profile, apiKey, customHeaders, proxy, dio);

  OpenAiEmbeddingProvider._(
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
  ApiProtocol get protocol => _profile.protocol;

  @override
  bool get isSupported => true;

  @override
  String modelKeyFor({required String modelId, int? outputDimension}) =>
      buildEmbeddingModelKey(
        profileId: _profile.id,
        endpointFingerprint: computeEndpointFingerprint(_profile.baseUrl),
        modelId: modelId,
        outputDimension: outputDimension,
        encodingProfile: 'openai_float',
      );

  Map<String, String> get _headers => mergeProviderHeaders({
    if (_profile.requiresKey && _apiKey.isNotEmpty)
      'Authorization': 'Bearer $_apiKey',
    'Content-Type': 'application/json',
  }, _customHeaders);

  @override
  Future<EmbeddingBatchResult> embed(
    EmbeddingRequest request, {
    CancelToken? cancelToken,
  }) async {
    if (request.inputs.isEmpty) {
      throw const OperationFailure('向量请求输入不能为空');
    }
    final uri = resolveEndpoint(_profile.baseUrl, 'embeddings');
    final payload = buildOpenAiEmbeddingPayload(request);
    final key = modelKeyFor(
      modelId: request.modelId,
      outputDimension: request.outputDimension,
    );
    try {
      final response = await _dio.postUri<Object?>(
        uri,
        data: payload,
        options: Options(
          headers: _headers,
          receiveTimeout: _timeouts.firstByteTimeout,
        ),
        cancelToken: cancelToken,
      );
      return parseOpenAiEmbeddingResponse(
        response.data,
        expectedCount: request.inputs.length,
        modelKey: key,
        expectedDimension: request.outputDimension,
      );
    } on DioException catch (e) {
      throw mapDioExceptionToProviderError(e);
    }
  }

  @override
  void close() {
    _fallbackDio?.close(force: true);
    _fallbackDio = null;
  }
}

/// Google Generative AI `embedContent` / `batchEmbedContents` 实现。
class GoogleEmbeddingProvider implements CloseableEmbeddingProvider {
  GoogleEmbeddingProvider({
    required ProviderProfile profile,
    required String apiKey,
    Map<String, String> customHeaders = const {},
    ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
    Dio? dio,
  }) : this._(profile, apiKey, customHeaders, proxy, dio);

  GoogleEmbeddingProvider._(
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
  ApiProtocol get protocol => ApiProtocol.googleGenerativeAi;

  @override
  bool get isSupported => true;

  @override
  String modelKeyFor({required String modelId, int? outputDimension}) =>
      buildEmbeddingModelKey(
        profileId: _profile.id,
        endpointFingerprint: computeEndpointFingerprint(_profile.baseUrl),
        modelId: modelId,
        outputDimension: outputDimension,
        encodingProfile: 'google_retrieval_paired',
      );

  Map<String, String> get _headers => mergeProviderHeaders({
    if (_profile.requiresKey && _apiKey.isNotEmpty) 'x-goog-api-key': _apiKey,
    'Content-Type': 'application/json',
  }, _customHeaders);

  @override
  Future<EmbeddingBatchResult> embed(
    EmbeddingRequest request, {
    CancelToken? cancelToken,
  }) async {
    if (request.inputs.isEmpty) {
      throw const OperationFailure('向量请求输入不能为空');
    }
    final cleanModel = _stripGoogleModelPrefix(request.modelId);
    final key = modelKeyFor(
      modelId: request.modelId,
      outputDimension: request.outputDimension,
    );
    try {
      if (request.inputs.length == 1) {
        final uri = resolveEndpoint(
          _profile.baseUrl,
          'v1beta/models/$cleanModel:embedContent',
        );
        final payload = buildGoogleSingleEmbeddingPayload(
          modelId: cleanModel,
          input: request.inputs.first,
          taskType: request.taskType,
          outputDimension: request.outputDimension,
        );
        final response = await _dio.postUri<Object?>(
          uri,
          data: payload,
          options: Options(
            headers: _headers,
            receiveTimeout: _timeouts.firstByteTimeout,
          ),
          cancelToken: cancelToken,
        );
        return parseGoogleSingleEmbeddingResponse(
          response.data,
          modelKey: key,
          modelId: request.modelId,
          expectedDimension: request.outputDimension,
        );
      }

      final uri = resolveEndpoint(
        _profile.baseUrl,
        'v1beta/models/$cleanModel:batchEmbedContents',
      );
      final payload = buildGoogleBatchEmbeddingPayload(request);
      final response = await _dio.postUri<Object?>(
        uri,
        data: payload,
        options: Options(
          headers: _headers,
          receiveTimeout: _timeouts.firstByteTimeout,
        ),
        cancelToken: cancelToken,
      );
      return parseGoogleBatchEmbeddingResponse(
        response.data,
        expectedCount: request.inputs.length,
        modelKey: key,
        modelId: request.modelId,
        expectedDimension: request.outputDimension,
      );
    } on DioException catch (e) {
      throw mapDioExceptionToProviderError(e);
    }
  }

  @override
  void close() {
    _fallbackDio?.close(force: true);
    _fallbackDio = null;
  }
}

/// 不支持向量接口的协议占位实现（如 Anthropic Messages），明确返回不支持并允许上层降级。
class UnsupportedEmbeddingProvider implements EmbeddingProvider {
  const UnsupportedEmbeddingProvider(this.protocol);

  @override
  final ApiProtocol protocol;

  @override
  bool get isSupported => false;

  @override
  String modelKeyFor({required String modelId, int? outputDimension}) => '';

  @override
  Future<EmbeddingBatchResult> embed(
    EmbeddingRequest request, {
    CancelToken? cancelToken,
  }) async {
    throw ProviderError(
      ProviderErrorCategory.invalidRequest,
      '当前协议（${protocol.name}）不支持向量接口，已回退本地全文与词元检索',
      retryable: false,
    );
  }
}

Map<String, dynamic> _decodeJsonMap(Object? raw, String errorMessage) {
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) return Map<String, dynamic>.from(raw);
  if (raw is String && raw.trim().isNotEmpty) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } on FormatException {
      // fall through
    }
  }
  throw ProviderError(
    ProviderErrorCategory.providerError,
    errorMessage,
    retryable: false,
  );
}

List<double> _parseAndValidateVector(Object? raw, {int? expectedDim}) {
  if (raw is! List || raw.isEmpty) {
    throw const ProviderError(
      ProviderErrorCategory.providerError,
      '向量结果为空或格式无效',
      retryable: false,
    );
  }
  if (expectedDim != null && raw.length != expectedDim) {
    throw ProviderError(
      ProviderErrorCategory.providerError,
      '向量维度不匹配（期望 $expectedDim，实际 ${raw.length}）',
      retryable: false,
    );
  }
  final out = List<double>.filled(raw.length, 0.0, growable: false);
  var normSq = 0.0;
  for (var i = 0; i < raw.length; i++) {
    final elem = raw[i];
    if (elem is! num) {
      throw const ProviderError(
        ProviderErrorCategory.providerError,
        '向量包含非数值分量',
        retryable: false,
      );
    }
    final v = elem.toDouble();
    if (!v.isFinite) {
      throw const ProviderError(
        ProviderErrorCategory.providerError,
        '向量包含 NaN 或无穷大分量',
        retryable: false,
      );
    }
    out[i] = v;
    normSq += v * v;
  }
  if (normSq <= 0.0 || !normSq.isFinite || math.sqrt(normSq) <= 0.0) {
    throw const ProviderError(
      ProviderErrorCategory.providerError,
      '向量范数为零，拒绝写入',
      retryable: false,
    );
  }
  return out;
}

String _stripGoogleModelPrefix(String modelId) {
  final trimmed = modelId.trim();
  return trimmed.startsWith('models/')
      ? trimmed.substring('models/'.length)
      : trimmed;
}

String _googleModelResourceName(String modelId) =>
    'models/${_stripGoogleModelPrefix(modelId)}';

String _googleTaskType(EmbeddingTaskType type) => switch (type) {
  EmbeddingTaskType.query => 'RETRIEVAL_QUERY',
  EmbeddingTaskType.document => 'RETRIEVAL_DOCUMENT',
};
