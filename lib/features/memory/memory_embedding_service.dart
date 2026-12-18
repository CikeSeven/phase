import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../core/error/provider_error.dart';
import '../../core/utils/id.dart';
import '../../core/utils/logger.dart';
import '../../data/datasources/local/model_catalog_cache.dart';
import '../../data/datasources/local/secure_key_storage.dart';
import '../../data/datasources/local/settings_storage.dart';
import '../../data/models/api_protocol.dart';
import '../../data/models/memory_entry.dart';
import '../../data/models/memory_vector_codec.dart';
import '../../data/models/model_catalog.dart';
import '../../data/models/model_request_record.dart';
import '../../data/models/model_routing.dart';
import '../../data/models/personalization.dart';
import '../../data/models/provider_gateway.dart';
import '../../data/models/provider_profile.dart';
import '../../data/models/token_usage.dart';
import '../../data/repositories/memory_repository.dart';
import '../../data/repositories/model_request_repository.dart';
import '../../data/repositories/personalization_repository.dart';
import '../../data/repositories/provider_credential_resolver.dart';
import '../../data/repositories/provider_profile_repository.dart';
import '../../providers/embedding_provider.dart';
import '../../providers/provider_factory.dart';
import '../tools/memory_history_redaction.dart';

part 'memory_embedding_service.g.dart';

/// 记忆检索执行意图：严格区分真实发送、工具主动调用与只读预览/计量。
enum RetrievalExecutionIntent { actualSend, toolCall, preview, measureOnly }

/// 向量检索分支未生效或降级回本地全文/词元检索的明确原因。
enum MemoryVectorFallbackReason {
  none,
  disabledBySetting,
  unconfigured,
  unauthorized,
  unsupportedProtocol,
  modelUnavailable,
  noIndexedEntries,
  invalidVector,
  timeout,
  requestFailed,
  previewLocalOnly,
}

/// 单次查询向量化结果（含来源标记与降级原因）。
class QueryEmbeddingResult {
  const QueryEmbeddingResult({
    this.vector,
    this.modelKey,
    this.dimension,
    this.fallbackReason = MemoryVectorFallbackReason.none,
    this.latencyMs,
    this.fromCache = false,
  });

  final List<double>? vector;
  final String? modelKey;
  final int? dimension;
  final MemoryVectorFallbackReason fallbackReason;
  final int? latencyMs;
  final bool fromCache;

  bool get isUsable =>
      fallbackReason == MemoryVectorFallbackReason.none &&
      vector != null &&
      vector!.isNotEmpty &&
      modelKey != null &&
      modelKey!.isNotEmpty &&
      (dimension ?? 0) > 0;
}

/// 向量模型连通性与维度实测结果（使用固定非个人样例）。
class EmbeddingConnectionTestResult {
  const EmbeddingConnectionTestResult({
    required this.ok,
    required this.latencyMs,
    this.dimension,
    this.modelKey,
    this.responseModelId,
    this.errorMessage,
    this.fallbackReason = MemoryVectorFallbackReason.none,
  });

  final bool ok;
  final int latencyMs;
  final int? dimension;
  final String? modelKey;
  final String? responseModelId;
  final String? errorMessage;
  final MemoryVectorFallbackReason fallbackReason;
}

/// 当前生效向量模型在本地有效记忆库中的索引覆盖情况。
class MemoryEmbeddingIndexCoverage {
  const MemoryEmbeddingIndexCoverage({
    required this.totalActive,
    required this.indexedForActiveModel,
    required this.missingCount,
    this.activeModelKey,
    this.activeDim,
    this.profileId,
    this.modelId,
    this.statusReason = MemoryVectorFallbackReason.none,
  });

  final int totalActive;
  final int indexedForActiveModel;
  final int missingCount;
  final String? activeModelKey;
  final int? activeDim;
  final String? profileId;
  final String? modelId;
  final MemoryVectorFallbackReason statusReason;

  Map<String, Object?> toMap() => {
    'totalActive': totalActive,
    'indexedForActiveModel': indexedForActiveModel,
    'missingCount': missingCount,
    'activeModelKey': activeModelKey,
    'activeDim': activeDim,
  };
}

/// 向量批量回填或队列消费执行摘要。
class EmbeddingBackfillResult {
  const EmbeddingBackfillResult({
    required this.attempted,
    required this.updated,
    required this.skipped,
    required this.failed,
    this.stoppedByBudget = false,
    this.cancelled = false,
    this.fallbackReason = MemoryVectorFallbackReason.none,
    this.message,
  });

  final int attempted;
  final int updated;
  final int skipped;
  final int failed;
  final bool stoppedByBudget;
  final bool cancelled;
  final MemoryVectorFallbackReason fallbackReason;
  final String? message;
}

/// 长期记忆向量索引、查询缓存、出站授权门控与异步非阻塞回填服务。
///
/// 职责边界：
/// - 输入：查询最小文本、新增/更新记忆条目、历史回填或连通测试请求，以及实时策略/路由/服务商配置；
/// - 输出：同空间查询向量、连通与维度测试结果、索引覆盖统计与条件写回结果；
/// - 副作用：仅在通过独立出站授权、协议校验、预算检查且非预览意图时发起远端向量请求，
///   仅写回 `memory_entries` 向量列与可选脱敏 `ModelRequestRecord`，绝不触碰业务版本、摘要或撤销日志。
class MemoryEmbeddingService {
  MemoryEmbeddingService({
    required this.memories,
    required this.personalization,
    required this.profiles,
    required this.settings,
    required this.keys,
    this.credentials,
    this.requests,
    this.buildProvider = buildEmbeddingProvider,
    this.loadModelCatalog,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final MemoryRepository memories;
  final PersonalizationRepository personalization;
  final ProviderProfileRepository profiles;
  final SettingsStorage settings;
  final SecureKeyStorage keys;
  final ProviderCredentialResolver? credentials;
  final ModelRequestRepository? requests;
  final EmbeddingProvider Function(ProviderProfile, String) buildProvider;
  final Future<ModelCatalog> Function()? loadModelCatalog;
  final DateTime Function() _clock;

  static const int maxQueryCacheEntries = 128;
  static const int maxQueryCacheBytes = 2 * 1024 * 1024;
  static const Duration queryCacheTtl = Duration(minutes: 15);
  static const Duration defaultQueryTimeout = Duration(milliseconds: 450);
  static const Duration defaultConnectionTestTimeout = Duration(seconds: 15);
  static const int defaultBackfillBatchSize = 16;
  static const int maxConsecutiveRetryableFailures = 5;
  static const String connectionTestSampleText =
      'Phase embedding connection test';

  final LinkedHashMap<String, _CachedQueryVector> _queryCache =
      LinkedHashMap<String, _CachedQueryVector>();
  int _queryCacheBytes = 0;

  /// 缓存与回填代次：撤权、暂停、遗忘或换模型时单调递增，阻止迟到异步响应填充缓存或写库。
  int _cacheGeneration = 0;
  int _backfillGeneration = 0;
  bool _disposed = false;

  final Set<CancelToken> _activeCancelTokens = <CancelToken>{};
  final LinkedHashMap<String, _QueuedEmbeddingItem> _pendingEntries =
      LinkedHashMap<String, _QueuedEmbeddingItem>();
  Future<EmbeddingBackfillResult>? _activeDrain;
  Timer? _retryTimer;
  int _consecutiveFailures = 0;
  DateTime? _nextRetryAt;

  /// 当日向量调用用量账本（按本地自然日滚动，启动首次查预算时合并库内今日记录）。
  String? _usageDayKey;
  int _todayTokens = 0;
  double _todayCostUsd = 0.0;
  bool _todayBaselineLoaded = false;
  final Set<String> _accountedRequestIds = <String>{};

  int get cachedQueryCount => _queryCache.length;
  int get pendingQueueLength => _pendingEntries.length;

  /// 撤权、暂停、遗忘、清空或切换向量模型时调用：取消所有在途请求、清空缓存与待回填队列并递增代次。
  void invalidateCacheAndCancelPending({String reason = 'invalidated'}) {
    _cacheGeneration++;
    _backfillGeneration++;
    _queryCache.clear();
    _queryCacheBytes = 0;
    _pendingEntries.clear();
    _retryTimer?.cancel();
    _retryTimer = null;
    _consecutiveFailures = 0;
    _nextRetryAt = null;
    for (final token in _activeCancelTokens.toList(growable: false)) {
      if (!token.isCancelled) {
        token.cancel(reason);
      }
    }
    _activeCancelTokens.clear();
  }

  /// 条目删除或停用时取消该条目在异步队列中的待编码任务。
  void cancelEntry(String entryId) {
    _pendingEntries.remove(entryId);
  }

  void dispose() {
    _disposed = true;
    invalidateCacheAndCancelPending(reason: 'disposed');
  }

  /// 面向统一检索的查询向量化入口：
  /// - 严格校验开关、路由、协议、独立出站授权与同空间已索引条目数；
  /// - `preview` / `measureOnly` 零出站、零写库、不改写 LRU 状态（仅只读返回未过期缓存命中）；
  /// - 带 [CancelToken] 与超时控制，超时或失败绝不抛错阻断本地检索，迟到结果不填充缓存。
  Future<QueryEmbeddingResult> embedQueryForSearch({
    required String minimalQuery,
    required EffectiveContextPolicy policy,
    required GlobalPersonalizationSettings globalSettings,
    required Set<MemoryScopeType> authorizedScopes,
    MemoryAccessScope? accessScope,
    String? assistantId,
    String? projectId,
    List<MemoryEntry>? candidateEntries,
    RetrievalExecutionIntent intent = RetrievalExecutionIntent.actualSend,
    Duration? timeout,
    DateTime? now,
  }) async {
    if (_disposed) {
      return const QueryEmbeddingResult(
        fallbackReason: MemoryVectorFallbackReason.requestFailed,
      );
    }

    final current = now ?? _clock();
    final isReadOnlyIntent =
        intent == RetrievalExecutionIntent.preview ||
        intent == RetrievalExecutionIntent.measureOnly;

    if (!policy.personalizationEnabled ||
        policy.isTemporarySession ||
        !policy.semanticHybridEnabled ||
        !globalSettings.personalizationEnabled ||
        !globalSettings.memoryEnabled ||
        !globalSettings.semanticHybridEnabled) {
      return const QueryEmbeddingResult(
        fallbackReason: MemoryVectorFallbackReason.disabledBySetting,
      );
    }

    final normalizedQuery = _normalizeQueryText(minimalQuery);
    if (normalizedQuery.isEmpty) {
      return const QueryEmbeddingResult(
        fallbackReason: MemoryVectorFallbackReason.disabledBySetting,
      );
    }

    final targetRes = await _resolveConfiguredTarget();
    if (targetRes.target == null) {
      return QueryEmbeddingResult(fallbackReason: targetRes.fallbackReason);
    }
    final target = targetRes.target!;

    final auth = globalSettings.embeddingAuthorization;
    if (authorizedScopes.isEmpty ||
        !auth.allowsQuery(
          profileId: target.profile.id,
          endpointFingerprint: target.endpointFingerprint,
          modelId: target.modelId,
          scopes: authorizedScopes,
        )) {
      return QueryEmbeddingResult(
        modelKey: target.modelKey,
        dimension: target.outputDimension,
        fallbackReason: MemoryVectorFallbackReason.unauthorized,
      );
    }

    // 零出站前置门控：同作用域授权条目中无任何匹配当前向量空间的有效条目时，直接跳过远端请求。
    final scopeEntries =
        candidateEntries ??
        await memories.listAuthorized(
          scope: accessScope ?? policy.memoryReadScope,
          assistantId: assistantId,
          projectId: projectId,
          now: current,
        );
    final hasIndexed = scopeEntries.any(
      (entry) => _entryHasValidEmbeddingForTarget(entry, target),
    );
    if (!hasIndexed) {
      return QueryEmbeddingResult(
        modelKey: target.modelKey,
        dimension: target.outputDimension,
        fallbackReason: MemoryVectorFallbackReason.noIndexedEntries,
      );
    }

    final cacheKey = _buildQueryCacheKey(
      modelKey: target.modelKey,
      taskType: EmbeddingTaskType.query,
      authorizedScopes: authorizedScopes,
      accessScope: accessScope ?? policy.memoryReadScope,
      assistantId: assistantId,
      projectId: projectId,
      authConfigVersion: auth.configVersion,
      routingConfigVersion: target.routingConfigVersion,
      normalizedQuery: normalizedQuery,
    );

    final cached = _lookupQueryCache(
      cacheKey,
      now: current,
      readOnly: isReadOnlyIntent,
    );
    if (cached != null) {
      return QueryEmbeddingResult(
        vector: cached.vector,
        modelKey: cached.modelKey,
        dimension: cached.dimension,
        fallbackReason: MemoryVectorFallbackReason.none,
        latencyMs: 0,
        fromCache: true,
      );
    }

    if (isReadOnlyIntent) {
      return QueryEmbeddingResult(
        modelKey: target.modelKey,
        dimension: target.outputDimension,
        fallbackReason: MemoryVectorFallbackReason.previewLocalOnly,
      );
    }

    final effectiveTimeout = timeout ?? defaultQueryTimeout;
    if (effectiveTimeout <= Duration.zero) {
      return QueryEmbeddingResult(
        modelKey: target.modelKey,
        dimension: target.outputDimension,
        fallbackReason: MemoryVectorFallbackReason.timeout,
        latencyMs: 0,
      );
    }

    final catalog = await _loadCatalogSafe();
    final estimatedTokens = _estimateEmbeddingTokens([normalizedQuery]);
    final estimatedCost = _estimateEmbeddingCostUsd(
      tokens: estimatedTokens,
      catalog: catalog,
      presetId: target.profile.presetId,
      requestedModelId: target.modelId,
    );
    final withinBudget = await _checkDailyBudget(
      auth: auth,
      additionalTokens: estimatedTokens,
      additionalCostUsd: estimatedCost,
      now: current,
    );
    if (!withinBudget) {
      AppLogger.warning('记忆向量查询跳过：已达到每日向量预算上限');
      return QueryEmbeddingResult(
        modelKey: target.modelKey,
        dimension: target.outputDimension,
        fallbackReason: MemoryVectorFallbackReason.requestFailed,
      );
    }

    final generation = _cacheGeneration;
    final stopwatch = Stopwatch()..start();
    final cancelToken = CancelToken();
    _activeCancelTokens.add(cancelToken);

    EmbeddingProvider? provider;
    var timedOut = false;
    Timer? timer;

    try {
      final resolver = credentials ?? ProviderCredentialResolver(keys);
      final creds = await resolver.resolve(target.profile);
      if (cancelToken.isCancelled ||
          generation != _cacheGeneration ||
          _disposed) {
        _activeCancelTokens.remove(cancelToken);
        return QueryEmbeddingResult(
          modelKey: target.modelKey,
          dimension: target.outputDimension,
          fallbackReason: MemoryVectorFallbackReason.unauthorized,
          latencyMs: stopwatch.elapsedMilliseconds,
        );
      }

      provider = buildEmbeddingProviderWithCredentials(
        buildProvider,
        target.profile,
        creds,
      );
      if (!provider.isSupported) {
        _activeCancelTokens.remove(cancelToken);
        closeEmbeddingProvider(provider);
        provider = null;
        return QueryEmbeddingResult(
          modelKey: target.modelKey,
          dimension: target.outputDimension,
          fallbackReason: MemoryVectorFallbackReason.unsupportedProtocol,
          latencyMs: stopwatch.elapsedMilliseconds,
        );
      }

      final request = EmbeddingRequest(
        modelId: target.modelId,
        inputs: [normalizedQuery],
        taskType: EmbeddingTaskType.query,
        outputDimension: target.outputDimension,
      );

      final remainingTimeout = effectiveTimeout - stopwatch.elapsed;
      if (remainingTimeout <= Duration.zero) {
        _activeCancelTokens.remove(cancelToken);
        closeEmbeddingProvider(provider);
        provider = null;
        return QueryEmbeddingResult(
          modelKey: target.modelKey,
          dimension: target.outputDimension,
          fallbackReason: MemoryVectorFallbackReason.timeout,
          latencyMs: stopwatch.elapsedMilliseconds,
        );
      }

      final completer = Completer<QueryEmbeddingResult>();
      final activeProvider = provider;
      // 所有权交由后台收口回调，确保超时先返回后不提前销毁仍在运行的 Dio 客户端。
      provider = null;

      timer = Timer(remainingTimeout, () {
        timedOut = true;
        if (!cancelToken.isCancelled) {
          cancelToken.cancel('embedding_query_timeout');
        }
        if (!completer.isCompleted) {
          completer.complete(
            QueryEmbeddingResult(
              modelKey: target.modelKey,
              dimension: target.outputDimension,
              fallbackReason: MemoryVectorFallbackReason.timeout,
              latencyMs: stopwatch.elapsedMilliseconds,
            ),
          );
        }
      });

      activeProvider
          .embed(request, cancelToken: cancelToken)
          .then(
            (batchResult) {
              timer?.cancel();
              stopwatch.stop();
              final reportedTokens =
                  batchResult.usage?.value(UsageField.promptTokens) ??
                  batchResult.usage?.value(UsageField.totalTokens) ??
                  estimatedTokens;
              final actualCost = _estimateEmbeddingCostUsd(
                tokens: reportedTokens,
                catalog: catalog,
                presetId: target.profile.presetId,
                requestedModelId: target.modelId,
                responseModelId: batchResult.responseModelId,
              );
              _recordDailyUsage(
                tokens: reportedTokens,
                costUsd: actualCost,
                now: _clock(),
              );

              // 超时、被取消或权限/路由代次变化后的迟到响应绝不填充缓存。
              if (timedOut ||
                  cancelToken.isCancelled ||
                  generation != _cacheGeneration ||
                  _disposed) {
                if (!completer.isCompleted) {
                  completer.complete(
                    QueryEmbeddingResult(
                      modelKey: target.modelKey,
                      dimension: target.outputDimension,
                      fallbackReason: timedOut
                          ? MemoryVectorFallbackReason.timeout
                          : MemoryVectorFallbackReason.unauthorized,
                      latencyMs: stopwatch.elapsedMilliseconds,
                    ),
                  );
                }
                return;
              }

              if (batchResult.vectors.length != 1) {
                if (!completer.isCompleted) {
                  completer.complete(
                    QueryEmbeddingResult(
                      modelKey: target.modelKey,
                      dimension: target.outputDimension,
                      fallbackReason: MemoryVectorFallbackReason.invalidVector,
                      latencyMs: stopwatch.elapsedMilliseconds,
                    ),
                  );
                }
                return;
              }

              final vector = batchResult.vectors.first;
              if (!isValidDenseVector(
                vector,
                expectedDim: target.outputDimension,
              )) {
                if (!completer.isCompleted) {
                  completer.complete(
                    QueryEmbeddingResult(
                      modelKey: target.modelKey,
                      dimension: target.outputDimension,
                      fallbackReason: MemoryVectorFallbackReason.invalidVector,
                      latencyMs: stopwatch.elapsedMilliseconds,
                    ),
                  );
                }
                return;
              }

              final resolvedKey = batchResult.modelKey.isNotEmpty
                  ? batchResult.modelKey
                  : target.modelKey;
              final resolvedDim = batchResult.dimension;
              _putQueryCache(
                cacheKey,
                _CachedQueryVector(
                  vector: List<double>.unmodifiable(vector),
                  modelKey: resolvedKey,
                  dimension: resolvedDim,
                  estimatedBytes: _estimateVectorCacheBytes(vector.length),
                  expiresAt: _clock().add(queryCacheTtl),
                ),
                now: _clock(),
              );

              if (!completer.isCompleted) {
                completer.complete(
                  QueryEmbeddingResult(
                    vector: vector,
                    modelKey: resolvedKey,
                    dimension: resolvedDim,
                    fallbackReason: MemoryVectorFallbackReason.none,
                    latencyMs: stopwatch.elapsedMilliseconds,
                    fromCache: false,
                  ),
                );
              }
            },
            onError: (Object error, StackTrace _) {
              timer?.cancel();
              stopwatch.stop();
              final reason = timedOut
                  ? MemoryVectorFallbackReason.timeout
                  : _classifyEmbeddingError(error);
              if (!timedOut && !cancelToken.isCancelled) {
                AppLogger.warning(
                  '记忆查询向量化降级本地检索 (${reason.name}, ${error.runtimeType})',
                );
              }
              if (!completer.isCompleted) {
                completer.complete(
                  QueryEmbeddingResult(
                    modelKey: target.modelKey,
                    dimension: target.outputDimension,
                    fallbackReason: reason,
                    latencyMs: stopwatch.elapsedMilliseconds,
                  ),
                );
              }
            },
          )
          .whenComplete(() {
            _activeCancelTokens.remove(cancelToken);
            closeEmbeddingProvider(activeProvider);
          });

      return await completer.future;
    } on Object catch (error) {
      timer?.cancel();
      stopwatch.stop();
      _activeCancelTokens.remove(cancelToken);
      closeEmbeddingProvider(provider);
      final reason = timedOut
          ? MemoryVectorFallbackReason.timeout
          : _classifyEmbeddingError(error);
      AppLogger.warning(
        '准备记忆查询向量化失败，降级本地检索 (${reason.name}, ${error.runtimeType})',
      );
      return QueryEmbeddingResult(
        modelKey: target.modelKey,
        dimension: target.outputDimension,
        fallbackReason: reason,
        latencyMs: stopwatch.elapsedMilliseconds,
      );
    }
  }

  /// 将单条新写入或更新的记忆条目加入异步非阻塞向量化队列（永不阻塞主流程）。
  void enqueueEntry(MemoryEntry entry, {bool isHistoricalBackfill = false}) {
    enqueueEntriesForEmbedding([
      entry,
    ], isHistoricalBackfill: isHistoricalBackfill);
  }

  /// 将一批记忆条目加入异步非阻塞向量化队列；导入条目自动按历史回填授权口径校验。
  void enqueueEntriesForEmbedding(
    List<MemoryEntry> entries, {
    bool isHistoricalBackfill = false,
  }) {
    if (_disposed || entries.isEmpty) return;
    final current = _clock();
    var added = false;
    for (final entry in entries) {
      if (!entry.enabled || entry.isExpiredAt(current)) {
        _pendingEntries.remove(entry.id);
        continue;
      }
      final effectiveBackfill =
          isHistoricalBackfill || entry.sourceType == MemorySourceType.imported;
      _pendingEntries[entry.id] = _QueuedEmbeddingItem(
        entry: entry,
        isHistoricalBackfill: effectiveBackfill,
      );
      added = true;
    }
    if (!added) return;
    if (_activeDrain != null) return;
    if (_nextRetryAt != null && current.isBefore(_nextRetryAt!)) {
      _scheduleRetryTimer();
      return;
    }
    unawaited(drainPendingQueue());
  }

  /// 消费内存队列中的待向量化条目（串行防重入，支持取消、退避与迟到写回拦截）。
  Future<EmbeddingBackfillResult> drainPendingQueue({
    int batchSize = defaultBackfillBatchSize,
    CancelToken? cancelToken,
  }) {
    final existing = _activeDrain;
    if (existing != null) return existing;
    final future = _runDrainLoop(
      batchSize: batchSize,
      cancelToken: cancelToken,
    );
    _activeDrain = future;
    future.whenComplete(() {
      if (identical(_activeDrain, future)) {
        _activeDrain = null;
      }
    });
    return future;
  }

  /// 扫描全库中缺少当前生效向量模型有效向量的活跃条目，并按授权范围分批回填（支持取消与断点续建）。
  Future<EmbeddingBackfillResult> backfillMissingEmbeddings({
    Set<MemoryScopeType>? scopes,
    int batchSize = defaultBackfillBatchSize,
    int? maxEntries,
    CancelToken? cancelToken,
  }) async {
    if (_disposed) {
      return const EmbeddingBackfillResult(
        attempted: 0,
        updated: 0,
        skipped: 0,
        failed: 0,
        cancelled: true,
        fallbackReason: MemoryVectorFallbackReason.requestFailed,
      );
    }
    final global = await personalization.load();
    if (!global.personalizationEnabled || !global.memoryEnabled) {
      return const EmbeddingBackfillResult(
        attempted: 0,
        updated: 0,
        skipped: 0,
        failed: 0,
        fallbackReason: MemoryVectorFallbackReason.disabledBySetting,
        message: '个性化或长期记忆已关闭',
      );
    }

    final targetRes = await _resolveConfiguredTarget();
    if (targetRes.target == null) {
      return EmbeddingBackfillResult(
        attempted: 0,
        updated: 0,
        skipped: 0,
        failed: 0,
        fallbackReason: targetRes.fallbackReason,
        message: targetRes.reasonMessage,
      );
    }
    final target = targetRes.target!;
    final auth = global.embeddingAuthorization;
    final allowedScopes = {
      for (final scope in scopes ?? MemoryScopeType.values.toSet())
        if (auth.allowsBackfill(
          profileId: target.profile.id,
          endpointFingerprint: target.endpointFingerprint,
          modelId: target.modelId,
          scope: scope,
        ))
          scope,
    };
    if (allowedScopes.isEmpty) {
      return const EmbeddingBackfillResult(
        attempted: 0,
        updated: 0,
        skipped: 0,
        failed: 0,
        fallbackReason: MemoryVectorFallbackReason.unauthorized,
        message: '当前向量模型尚未获得历史记忆回填授权',
      );
    }

    final current = _clock();
    final all = await memories.listAll();
    final missing = <_QueuedEmbeddingItem>[];
    for (final entry in all) {
      if (!entry.enabled || entry.isExpiredAt(current)) continue;
      if (!allowedScopes.contains(entry.scopeType)) continue;
      if (_entryHasValidEmbeddingForTarget(entry, target)) continue;
      missing.add(
        _QueuedEmbeddingItem(entry: entry, isHistoricalBackfill: true),
      );
      if (maxEntries != null && missing.length >= maxEntries) break;
    }
    if (missing.isEmpty) {
      return const EmbeddingBackfillResult(
        attempted: 0,
        updated: 0,
        skipped: 0,
        failed: 0,
        fallbackReason: MemoryVectorFallbackReason.none,
        message: '所有已授权活跃记忆已完成向量索引',
      );
    }

    return _processItems(
      missing,
      batchSize: batchSize,
      cancelToken: cancelToken,
      requeueOnRetryableFailure: false,
    );
  }

  /// 使用固定非个人测试文本实测目标向量模型的连通性与返回维度（绝不读取或发送用户记忆）。
  Future<EmbeddingConnectionTestResult> testConnection({
    required ProviderProfile profile,
    required String modelId,
    int? outputDimension,
    Duration? timeout,
    CancelToken? cancelToken,
  }) async {
    final trimmedModel = modelId.trim();
    if (trimmedModel.isEmpty) {
      return const EmbeddingConnectionTestResult(
        ok: false,
        latencyMs: 0,
        errorMessage: '向量模型 ID 不能为空',
        fallbackReason: MemoryVectorFallbackReason.unconfigured,
      );
    }
    if (identical(buildProvider, buildEmbeddingProvider) &&
        profile.protocol == ApiProtocol.anthropicMessages) {
      return const EmbeddingConnectionTestResult(
        ok: false,
        latencyMs: 0,
        errorMessage: '当前协议（anthropicMessages）不支持向量接口',
        fallbackReason: MemoryVectorFallbackReason.unsupportedProtocol,
      );
    }

    final stopwatch = Stopwatch()..start();
    final effectiveToken = cancelToken ?? CancelToken();
    final effectiveTimeout = timeout ?? defaultConnectionTestTimeout;
    Timer? timer;
    var timedOut = false;
    EmbeddingProvider? provider;
    ProviderRuntimeCredentials? creds;

    try {
      final resolver = credentials ?? ProviderCredentialResolver(keys);
      creds = await resolver.resolve(profile);
      provider = buildEmbeddingProviderWithCredentials(
        buildProvider,
        profile,
        creds,
      );
      if (!provider.isSupported) {
        return EmbeddingConnectionTestResult(
          ok: false,
          latencyMs: stopwatch.elapsedMilliseconds,
          errorMessage: '当前协议（${profile.protocol.name}）不支持向量接口',
          fallbackReason: MemoryVectorFallbackReason.unsupportedProtocol,
        );
      }

      timer = Timer(effectiveTimeout, () {
        timedOut = true;
        if (!effectiveToken.isCancelled) {
          effectiveToken.cancel('embedding_test_timeout');
        }
      });

      final result = await provider
          .embed(
            EmbeddingRequest(
              modelId: trimmedModel,
              inputs: const [connectionTestSampleText],
              taskType: EmbeddingTaskType.document,
              outputDimension: outputDimension,
            ),
            cancelToken: effectiveToken,
          )
          .timeout(
            effectiveTimeout,
            onTimeout: () {
              timedOut = true;
              if (!effectiveToken.isCancelled) {
                effectiveToken.cancel('embedding_test_timeout');
              }
              throw TimeoutException('embedding_test_timeout');
            },
          );
      stopwatch.stop();
      if (result.vectors.isEmpty ||
          !isValidDenseVector(
            result.vectors.first,
            expectedDim: outputDimension,
          )) {
        return EmbeddingConnectionTestResult(
          ok: false,
          latencyMs: stopwatch.elapsedMilliseconds,
          errorMessage: '服务商返回的向量格式或维度无效',
          fallbackReason: MemoryVectorFallbackReason.invalidVector,
        );
      }
      return EmbeddingConnectionTestResult(
        ok: true,
        latencyMs: stopwatch.elapsedMilliseconds,
        dimension: result.dimension,
        modelKey: result.modelKey,
        responseModelId: result.responseModelId,
        fallbackReason: MemoryVectorFallbackReason.none,
      );
    } on Object catch (error) {
      stopwatch.stop();
      final reason = timedOut
          ? MemoryVectorFallbackReason.timeout
          : _classifyEmbeddingError(error);
      return EmbeddingConnectionTestResult(
        ok: false,
        latencyMs: stopwatch.elapsedMilliseconds,
        errorMessage: _formatRedactedError(error, creds: creds),
        fallbackReason: reason,
      );
    } finally {
      timer?.cancel();
      closeEmbeddingProvider(provider);
    }
  }

  /// 统计当前活跃记忆与当前生效向量模型的索引覆盖率（纯本地只读，零出站）。
  Future<MemoryEmbeddingIndexCoverage> getIndexCoverage({DateTime? now}) async {
    final current = now ?? _clock();
    final all = await memories.listAll();
    final active = [
      for (final entry in all)
        if (entry.enabled && !entry.isExpiredAt(current)) entry,
    ];
    final targetRes = await _resolveConfiguredTarget();
    final target = targetRes.target;
    if (target == null) {
      return MemoryEmbeddingIndexCoverage(
        totalActive: active.length,
        indexedForActiveModel: 0,
        missingCount: active.length,
        statusReason: targetRes.fallbackReason,
      );
    }

    var indexed = 0;
    int? detectedDim = target.outputDimension;
    for (final entry in active) {
      if (_entryHasValidEmbeddingForTarget(entry, target)) {
        indexed++;
        detectedDim ??= entry.embeddingDim;
      }
    }
    return MemoryEmbeddingIndexCoverage(
      totalActive: active.length,
      indexedForActiveModel: indexed,
      missingCount: active.length - indexed,
      activeModelKey: target.modelKey,
      activeDim: detectedDim,
      profileId: target.profile.id,
      modelId: target.modelId,
      statusReason: MemoryVectorFallbackReason.none,
    );
  }

  Future<EmbeddingBackfillResult> _runDrainLoop({
    required int batchSize,
    CancelToken? cancelToken,
  }) async {
    var totalAttempted = 0;
    var totalUpdated = 0;
    var totalSkipped = 0;
    var totalFailed = 0;
    var stoppedByBudget = false;
    var cancelled = false;
    var lastReason = MemoryVectorFallbackReason.none;

    while (!_disposed && _pendingEntries.isNotEmpty) {
      if (cancelToken?.isCancelled == true) {
        cancelled = true;
        break;
      }
      final batch = <_QueuedEmbeddingItem>[];
      final keysToTake = _pendingEntries.keys.take(batchSize).toList();
      for (final id in keysToTake) {
        final item = _pendingEntries.remove(id);
        if (item != null) batch.add(item);
      }
      if (batch.isEmpty) break;

      final res = await _processItems(
        batch,
        batchSize: batchSize,
        cancelToken: cancelToken,
        requeueOnRetryableFailure: true,
      );
      totalAttempted += res.attempted;
      totalUpdated += res.updated;
      totalSkipped += res.skipped;
      totalFailed += res.failed;
      lastReason = res.fallbackReason;

      if (res.stoppedByBudget) {
        stoppedByBudget = true;
        break;
      }
      if (res.cancelled) {
        cancelled = true;
        break;
      }
      if (res.failed > 0) {
        break;
      }
    }

    return EmbeddingBackfillResult(
      attempted: totalAttempted,
      updated: totalUpdated,
      skipped: totalSkipped,
      failed: totalFailed,
      stoppedByBudget: stoppedByBudget,
      cancelled: cancelled,
      fallbackReason: lastReason,
    );
  }

  Future<EmbeddingBackfillResult> _processItems(
    List<_QueuedEmbeddingItem> items, {
    required int batchSize,
    required CancelToken? cancelToken,
    required bool requeueOnRetryableFailure,
  }) async {
    final effectiveBatchSize = batchSize.clamp(1, 64);
    var attempted = 0;
    var updated = 0;
    var skipped = 0;
    var failed = 0;
    var stoppedByBudget = false;
    var cancelled = false;
    var fallbackReason = MemoryVectorFallbackReason.none;

    final generation = _backfillGeneration;
    final catalog = await _loadCatalogSafe();

    for (var offset = 0; offset < items.length; offset += effectiveBatchSize) {
      if (_disposed ||
          generation != _backfillGeneration ||
          cancelToken?.isCancelled == true) {
        cancelled = true;
        break;
      }

      final slice = items.sublist(
        offset,
        math.min(items.length, offset + effectiveBatchSize),
      );

      final preGlobal = await personalization.load();
      if (!preGlobal.personalizationEnabled || !preGlobal.memoryEnabled) {
        fallbackReason = MemoryVectorFallbackReason.disabledBySetting;
        skipped += slice.length;
        break;
      }

      final targetRes = await _resolveConfiguredTarget();
      if (targetRes.target == null) {
        fallbackReason = targetRes.fallbackReason;
        skipped += slice.length;
        break;
      }
      final target = targetRes.target!;
      final preAuth = preGlobal.embeddingAuthorization;

      // 逐条从数据库读取最新状态并校验授权与有效性，构造发送快照。
      final snapshots = <_EmbeddingTaskSnapshot>[];
      final current = _clock();
      for (final item in slice) {
        final fresh = await memories.getById(item.entry.id);
        if (fresh == null || !fresh.enabled || fresh.isExpiredAt(current)) {
          skipped++;
          continue;
        }
        if (_entryHasValidEmbeddingForTarget(fresh, target)) {
          skipped++;
          continue;
        }
        final isBackfill =
            item.isHistoricalBackfill ||
            fresh.sourceType == MemorySourceType.imported;
        final allowed = isBackfill
            ? preAuth.allowsBackfill(
                profileId: target.profile.id,
                endpointFingerprint: target.endpointFingerprint,
                modelId: target.modelId,
                scope: fresh.scopeType,
              )
            : (preGlobal.semanticHybridEnabled &&
                  preAuth.allowsNewMemory(
                    profileId: target.profile.id,
                    endpointFingerprint: target.endpointFingerprint,
                    modelId: target.modelId,
                    scope: fresh.scopeType,
                  ));
        if (!allowed) {
          skipped++;
          if (fallbackReason == MemoryVectorFallbackReason.none) {
            fallbackReason = preGlobal.semanticHybridEnabled || isBackfill
                ? MemoryVectorFallbackReason.unauthorized
                : MemoryVectorFallbackReason.disabledBySetting;
          }
          continue;
        }
        final normalizedInput = normalizeMemoryEmbeddingInput(
          content: fresh.content,
          topic: fresh.topic,
        );
        if (normalizedInput.isEmpty) {
          skipped++;
          continue;
        }
        snapshots.add(
          _EmbeddingTaskSnapshot(
            entryId: fresh.id,
            revision: fresh.revision,
            scopeType: fresh.scopeType,
            ownerId: fresh.ownerId,
            contentHash: fresh.canonicalEmbeddingContentHash,
            normalizedInput: normalizedInput,
            targetModelKey: target.modelKey,
            targetProfileId: target.profile.id,
            targetEndpointFingerprint: target.endpointFingerprint,
            targetModelId: target.modelId,
            authConfigVersion: preAuth.configVersion,
            routingConfigVersion: target.routingConfigVersion,
            isHistoricalBackfill: isBackfill,
            primaryConversationId: fresh.primaryConversationId,
            sourceItem: item,
          ),
        );
      }

      if (snapshots.isEmpty) continue;

      final inputs = [for (final s in snapshots) s.normalizedInput];
      final estTokens = _estimateEmbeddingTokens(inputs);
      final estCost = _estimateEmbeddingCostUsd(
        tokens: estTokens,
        catalog: catalog,
        presetId: target.profile.presetId,
        requestedModelId: target.modelId,
      );
      final withinBudget = await _checkDailyBudget(
        auth: preAuth,
        additionalTokens: estTokens,
        additionalCostUsd: estCost,
        now: current,
      );
      if (!withinBudget) {
        stoppedByBudget = true;
        fallbackReason = MemoryVectorFallbackReason.requestFailed;
        AppLogger.warning('记忆向量回填暂停：已达到每日向量预算上限');
        break;
      }

      attempted += snapshots.length;
      final batchToken = CancelToken();
      _activeCancelTokens.add(batchToken);
      if (cancelToken != null) {
        unawaited(
          cancelToken.whenCancel.then((_) {
            if (!batchToken.isCancelled) batchToken.cancel('caller_cancelled');
          }),
        );
      }

      EmbeddingProvider? provider;
      try {
        final resolver = credentials ?? ProviderCredentialResolver(keys);
        final creds = await resolver.resolve(target.profile);
        if (_disposed ||
            generation != _backfillGeneration ||
            batchToken.isCancelled) {
          cancelled = true;
          break;
        }
        provider = buildEmbeddingProviderWithCredentials(
          buildProvider,
          target.profile,
          creds,
        );
        if (!provider.isSupported) {
          fallbackReason = MemoryVectorFallbackReason.unsupportedProtocol;
          failed += snapshots.length;
          break;
        }

        final batchResult = await provider.embed(
          EmbeddingRequest(
            modelId: target.modelId,
            inputs: inputs,
            taskType: EmbeddingTaskType.document,
            outputDimension: target.outputDimension,
          ),
          cancelToken: batchToken,
        );

        final reportedTokens =
            batchResult.usage?.value(UsageField.promptTokens) ??
            batchResult.usage?.value(UsageField.totalTokens) ??
            estTokens;
        final actualCost = _estimateEmbeddingCostUsd(
          tokens: reportedTokens,
          catalog: catalog,
          presetId: target.profile.presetId,
          requestedModelId: target.modelId,
          responseModelId: batchResult.responseModelId,
        );
        final settledAt = _clock();
        final recordedReqId = await _recordBatchRequestIfConversationAvailable(
          snapshots: snapshots,
          target: target,
          usage:
              batchResult.usage ??
              TokenUsage(
                promptTokens: reportedTokens,
                outputTokens: 0,
                totalTokens: reportedTokens,
                sources: const {
                  UsageField.promptTokens: UsageSource.derived,
                  UsageField.totalTokens: UsageSource.derived,
                },
              ),
          responseModelId: batchResult.responseModelId,
          status: ModelRequestStatus.completed,
          now: settledAt,
        );
        _recordDailyUsage(
          tokens: reportedTokens,
          costUsd: actualCost,
          requestId: recordedReqId,
          now: settledAt,
        );

        if (batchResult.vectors.length != snapshots.length) {
          fallbackReason = MemoryVectorFallbackReason.invalidVector;
          failed += snapshots.length;
          continue;
        }

        // 写回前复核：模型路由版本、授权版本、开关、目标与作用域必须全部仍有效，拒绝迟到写回。
        if (_disposed ||
            generation != _backfillGeneration ||
            batchToken.isCancelled) {
          cancelled = true;
          break;
        }
        final postGlobal = await personalization.load();
        final postRouting = settings.readModelRouting();
        final postAuth = postGlobal.embeddingAuthorization;
        if (!postGlobal.personalizationEnabled ||
            !postGlobal.memoryEnabled ||
            postRouting.embeddingConfigVersion != target.routingConfigVersion ||
            postRouting.memoryEmbedding?.profileId != target.profile.id ||
            postRouting.memoryEmbedding?.modelId != target.modelId ||
            postRouting.memoryEmbeddingOutputDimension !=
                target.outputDimension ||
            postAuth.configVersion != preAuth.configVersion) {
          skipped += snapshots.length;
          fallbackReason = MemoryVectorFallbackReason.unauthorized;
          break;
        }

        final resolvedModelKey = batchResult.modelKey.isNotEmpty
            ? batchResult.modelKey
            : target.modelKey;
        if (resolvedModelKey != target.modelKey) {
          skipped += snapshots.length;
          fallbackReason = MemoryVectorFallbackReason.invalidVector;
          continue;
        }

        for (var i = 0; i < snapshots.length; i++) {
          final snap = snapshots[i];
          final vec = batchResult.vectors[i];
          final stillAllowed = snap.isHistoricalBackfill
              ? postAuth.allowsBackfill(
                  profileId: snap.targetProfileId,
                  endpointFingerprint: snap.targetEndpointFingerprint,
                  modelId: snap.targetModelId,
                  scope: snap.scopeType,
                )
              : (postGlobal.semanticHybridEnabled &&
                    postAuth.allowsNewMemory(
                      profileId: snap.targetProfileId,
                      endpointFingerprint: snap.targetEndpointFingerprint,
                      modelId: snap.targetModelId,
                      scope: snap.scopeType,
                    ));
          if (!stillAllowed ||
              !isValidDenseVector(vec, expectedDim: target.outputDimension)) {
            skipped++;
            continue;
          }
          final written = await memories.updateEmbeddingIfFresh(
            id: snap.entryId,
            expectedRevision: snap.revision,
            expectedContentHash: snap.contentHash,
            vector: vec,
            modelKey: resolvedModelKey,
            updatedAt: settledAt,
            now: settledAt,
          );
          if (written) {
            updated++;
          } else {
            skipped++;
          }
        }
        _consecutiveFailures = 0;
        _nextRetryAt = null;
        fallbackReason = MemoryVectorFallbackReason.none;
      } on Object catch (error) {
        if (batchToken.isCancelled ||
            cancelToken?.isCancelled == true ||
            generation != _backfillGeneration ||
            _disposed) {
          cancelled = true;
          break;
        }
        fallbackReason = _classifyEmbeddingError(error);
        failed += snapshots.length;
        AppLogger.warning(
          '记忆向量批次编码失败 (${fallbackReason.name}, ${error.runtimeType})',
        );
        final retryable = _isRetryableError(error);
        if (requeueOnRetryableFailure &&
            retryable &&
            _consecutiveFailures < maxConsecutiveRetryableFailures) {
          _consecutiveFailures++;
          _nextRetryAt = _clock().add(_backoffDuration(_consecutiveFailures));
          for (final snap in snapshots) {
            _pendingEntries.putIfAbsent(snap.entryId, () => snap.sourceItem);
          }
          _scheduleRetryTimer();
        } else if (!retryable) {
          _consecutiveFailures = 0;
          _nextRetryAt = null;
        }
        break;
      } finally {
        _activeCancelTokens.remove(batchToken);
        closeEmbeddingProvider(provider);
      }
    }

    return EmbeddingBackfillResult(
      attempted: attempted,
      updated: updated,
      skipped: skipped,
      failed: failed,
      stoppedByBudget: stoppedByBudget,
      cancelled: cancelled,
      fallbackReason: fallbackReason,
    );
  }

  Future<
    ({
      _ResolvedEmbeddingTarget? target,
      MemoryVectorFallbackReason fallbackReason,
      String? reasonMessage,
    })
  >
  _resolveConfiguredTarget() async {
    final routing = settings.readModelRouting();
    if (routing.memoryEmbedding == null) {
      return (
        target: null,
        fallbackReason: MemoryVectorFallbackReason.unconfigured,
        reasonMessage: '尚未绑定记忆向量模型',
      );
    }

    final allProfiles = await profiles.listProfiles();
    final resolved = resolveModelRole(
      role: ModelRoutingRole.memoryEmbedding,
      routing: routing,
      profiles: allProfiles,
    );
    if (resolved.isUnavailable) {
      return (
        target: null,
        fallbackReason: MemoryVectorFallbackReason.modelUnavailable,
        reasonMessage: resolved.unavailableReason ?? '所选记忆向量模型不可用',
      );
    }
    final selection = resolved.selection;
    if (!resolved.isResolved || selection == null) {
      return (
        target: null,
        fallbackReason: MemoryVectorFallbackReason.unconfigured,
        reasonMessage: '尚未绑定记忆向量模型',
      );
    }

    final profile = selection.profile;
    final modelId = selection.model.trim();
    final outputDim = routing.memoryEmbeddingOutputDimension;
    final endpointFingerprint = computeEndpointFingerprint(profile.baseUrl);
    final probed = _probeProviderMetadata(
      profile: profile,
      modelId: modelId,
      outputDimension: outputDim,
      endpointFingerprint: endpointFingerprint,
    );
    if (!probed.supported || probed.modelKey.isEmpty) {
      return (
        target: null,
        fallbackReason: MemoryVectorFallbackReason.unsupportedProtocol,
        reasonMessage: '当前协议（${profile.protocol.name}）不支持向量接口',
      );
    }

    return (
      target: _ResolvedEmbeddingTarget(
        profile: profile,
        modelId: modelId,
        endpointFingerprint: endpointFingerprint,
        outputDimension: outputDim,
        modelKey: probed.modelKey,
        routingConfigVersion: routing.embeddingConfigVersion,
      ),
      fallbackReason: MemoryVectorFallbackReason.none,
      reasonMessage: null,
    );
  }

  /// 在不读取密钥、不发网络请求的前提下探测协议支持与稳定向量空间键，同时兼容单测注入的自定义工厂。
  ({bool supported, String modelKey}) _probeProviderMetadata({
    required ProviderProfile profile,
    required String modelId,
    required int? outputDimension,
    required String endpointFingerprint,
  }) {
    if (identical(buildProvider, buildEmbeddingProvider)) {
      return switch (profile.protocol) {
        ApiProtocol.openaiCompletions || ApiProtocol.openaiResponses => (
          supported: true,
          modelKey: buildEmbeddingModelKey(
            profileId: profile.id,
            endpointFingerprint: endpointFingerprint,
            modelId: modelId,
            outputDimension: outputDimension,
            encodingProfile: 'openai_float',
          ),
        ),
        ApiProtocol.googleGenerativeAi => (
          supported: true,
          modelKey: buildEmbeddingModelKey(
            profileId: profile.id,
            endpointFingerprint: endpointFingerprint,
            modelId: modelId,
            outputDimension: outputDimension,
            encodingProfile: 'google_retrieval_paired',
          ),
        ),
        ApiProtocol.anthropicMessages => (supported: false, modelKey: ''),
      };
    }

    EmbeddingProvider? probe;
    try {
      probe = buildProvider(profile, '');
      if (!probe.isSupported) return (supported: false, modelKey: '');
      final key = probe.modelKeyFor(
        modelId: modelId,
        outputDimension: outputDimension,
      );
      return (supported: key.isNotEmpty, modelKey: key);
    } finally {
      closeEmbeddingProvider(probe);
    }
  }

  bool _entryHasValidEmbeddingForTarget(
    MemoryEntry entry,
    _ResolvedEmbeddingTarget target,
  ) {
    final dim = entry.embeddingDim;
    if (dim == null || dim <= 0) return false;
    if (target.outputDimension != null && dim != target.outputDimension) {
      return false;
    }
    return entry.hasValidEmbeddingFor(modelKey: target.modelKey, dim: dim);
  }

  _CachedQueryVector? _lookupQueryCache(
    String key, {
    required DateTime now,
    required bool readOnly,
  }) {
    final cached = _queryCache[key];
    if (cached == null) return null;
    if (!now.isBefore(cached.expiresAt)) {
      if (!readOnly) {
        _queryCache.remove(key);
        _queryCacheBytes = math.max(
          0,
          _queryCacheBytes - cached.estimatedBytes,
        );
      }
      return null;
    }
    if (!readOnly) {
      // 刷新 LRU 热度：移至链表末尾。
      _queryCache.remove(key);
      _queryCache[key] = cached;
    }
    return cached;
  }

  void _putQueryCache(
    String key,
    _CachedQueryVector entry, {
    required DateTime now,
  }) {
    if (entry.estimatedBytes > maxQueryCacheBytes) return;
    // 先清理所有已过期条目。
    final expiredKeys = [
      for (final pair in _queryCache.entries)
        if (!now.isBefore(pair.value.expiresAt)) pair.key,
    ];
    for (final expiredKey in expiredKeys) {
      final removed = _queryCache.remove(expiredKey);
      if (removed != null) {
        _queryCacheBytes = math.max(
          0,
          _queryCacheBytes - removed.estimatedBytes,
        );
      }
    }

    final existing = _queryCache.remove(key);
    if (existing != null) {
      _queryCacheBytes = math.max(
        0,
        _queryCacheBytes - existing.estimatedBytes,
      );
    }

    while (_queryCache.isNotEmpty &&
        (_queryCache.length >= maxQueryCacheEntries ||
            _queryCacheBytes + entry.estimatedBytes > maxQueryCacheBytes)) {
      final oldestKey = _queryCache.keys.first;
      final oldest = _queryCache.remove(oldestKey);
      if (oldest != null) {
        _queryCacheBytes = math.max(
          0,
          _queryCacheBytes - oldest.estimatedBytes,
        );
      }
    }

    _queryCache[key] = entry;
    _queryCacheBytes += entry.estimatedBytes;
  }

  Future<bool> _checkDailyBudget({
    required EmbeddingOutboundAuthorization auth,
    required int additionalTokens,
    required double additionalCostUsd,
    required DateTime now,
  }) async {
    if (auth.dailyTokenLimit <= 0 && auth.dailyCostLimitUsd <= 0) return true;
    await _ensureDailyUsageBaseline(now);
    if (auth.dailyTokenLimit > 0 &&
        _todayTokens + additionalTokens > auth.dailyTokenLimit) {
      return false;
    }
    if (auth.dailyCostLimitUsd > 0 &&
        _todayCostUsd + additionalCostUsd > auth.dailyCostLimitUsd) {
      return false;
    }
    return true;
  }

  Future<void> _ensureDailyUsageBaseline(DateTime now) async {
    final dayKey = _dayKeyFor(now);
    if (_usageDayKey != dayKey) {
      _usageDayKey = dayKey;
      _todayTokens = 0;
      _todayCostUsd = 0.0;
      _todayBaselineLoaded = false;
      _accountedRequestIds.clear();
    }
    if (_todayBaselineLoaded || requests == null) {
      _todayBaselineLoaded = true;
      return;
    }
    _todayBaselineLoaded = true;
    try {
      final dayStart = DateTime(now.year, now.month, now.day);
      final db = requests!.db;
      final rows =
          await (db.select(db.modelRequests)..where(
                (t) =>
                    t.purpose.equals(ModelRequestPurpose.memoryEmbedding.name) &
                    t.createdAt.isBiggerOrEqualValue(dayStart),
              ))
              .get();
      if (rows.isEmpty) return;
      final catalog = await _loadCatalogSafe();
      final profileList = await profiles.listProfiles();
      final presetByProfile = {for (final p in profileList) p.id: p.presetId};
      for (final row in rows) {
        if (!_accountedRequestIds.add(row.id)) continue;
        final record = modelRequestFromRow(row);
        final tokens =
            record.usage?.value(UsageField.promptTokens) ??
            record.usage?.value(UsageField.totalTokens) ??
            0;
        if (tokens <= 0) continue;
        _todayTokens += tokens;
        _todayCostUsd += _estimateEmbeddingCostUsd(
          tokens: tokens,
          catalog: catalog,
          presetId: presetByProfile[record.profileId] ?? '',
          requestedModelId: record.requestedModelId,
          responseModelId: record.responseModelId,
        );
      }
    } on Object {
      // 读取历史用量基线失败时沿用进程内账本，不阻断向量服务。
    }
  }

  void _recordDailyUsage({
    required int tokens,
    required double costUsd,
    String? requestId,
    required DateTime now,
  }) {
    final dayKey = _dayKeyFor(now);
    if (_usageDayKey != dayKey) {
      _usageDayKey = dayKey;
      _todayTokens = 0;
      _todayCostUsd = 0.0;
      _todayBaselineLoaded = true;
      _accountedRequestIds.clear();
    }
    if (requestId != null && !_accountedRequestIds.add(requestId)) {
      return;
    }
    _todayTokens += math.max(0, tokens);
    _todayCostUsd += math.max(0.0, costUsd);
  }

  /// 仅当该批记忆归属同一存在的真实会话时写入脱敏 [ModelRequestRecord]，避免破坏外键约束或泄漏原文。
  Future<String?> _recordBatchRequestIfConversationAvailable({
    required List<_EmbeddingTaskSnapshot> snapshots,
    required _ResolvedEmbeddingTarget target,
    required TokenUsage usage,
    required String? responseModelId,
    required ModelRequestStatus status,
    required DateTime now,
  }) async {
    final repo = requests;
    if (repo == null) return null;
    final convIds = {
      for (final s in snapshots)
        if (s.primaryConversationId != null &&
            s.primaryConversationId!.trim().isNotEmpty)
          s.primaryConversationId!.trim(),
    };
    if (convIds.length != 1) return null;
    final conversationId = convIds.single;
    final requestId = generateId();
    try {
      await repo.prepare(
        ModelRequestRecord(
          id: requestId,
          conversationId: conversationId,
          purpose: ModelRequestPurpose.memoryEmbedding,
          status: ModelRequestStatus.prepared,
          profileId: target.profile.id,
          protocol: target.profile.protocol.name,
          requestedModelId: target.modelId,
          contextSnapshot: {
            'batchSize': snapshots.length,
            'modelKey': target.modelKey,
            'historicalBackfill': snapshots.any((s) => s.isHistoricalBackfill),
          },
          createdAt: now,
        ),
      );
      await repo.start(requestId);
      await repo.settle(
        requestId,
        status: status,
        usage: usage,
        revision: 1,
        usageComplete:
            usage.sources[UsageField.promptTokens] == UsageSource.reported ||
            usage.sources[UsageField.totalTokens] == UsageSource.reported,
        responseModelId: responseModelId ?? target.modelId,
      );
      return requestId;
    } on Object {
      // 外键指向的会话已删或临时库不可写时静默忽略，绝不阻断向量写回。
      return null;
    }
  }

  void _scheduleRetryTimer() {
    _retryTimer?.cancel();
    if (_disposed || _pendingEntries.isEmpty || _nextRetryAt == null) return;
    final delay = _nextRetryAt!.difference(_clock());
    _retryTimer = Timer(delay.isNegative ? Duration.zero : delay, () {
      _retryTimer = null;
      if (_disposed || _pendingEntries.isEmpty) return;
      unawaited(drainPendingQueue());
    });
  }

  Future<ModelCatalog?> _loadCatalogSafe() async {
    if (loadModelCatalog == null) return null;
    try {
      return await loadModelCatalog!();
    } on Object {
      return null;
    }
  }

  static Duration _backoffDuration(int consecutiveFailures) {
    final seconds = 5 * (1 << ((consecutiveFailures - 1) * 2).clamp(0, 7));
    return Duration(seconds: math.min(600, seconds));
  }

  static bool _isRetryableError(Object error) {
    if (error is ProviderError) return error.retryable;
    if (error is DioException) {
      return error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout ||
          error.type == DioExceptionType.connectionError;
    }
    return false;
  }

  static MemoryVectorFallbackReason _classifyEmbeddingError(Object error) {
    if (error is ProviderError) {
      if (error.category == ProviderErrorCategory.timeout) {
        return MemoryVectorFallbackReason.timeout;
      }
      if (error.category == ProviderErrorCategory.invalidRequest &&
          error.message.contains('不支持向量接口')) {
        return MemoryVectorFallbackReason.unsupportedProtocol;
      }
      if (error.category == ProviderErrorCategory.providerError &&
          (error.message.contains('向量') &&
              (error.message.contains('维度') ||
                  error.message.contains('范数') ||
                  error.message.contains('分量') ||
                  error.message.contains('序号') ||
                  error.message.contains('数量')))) {
        return MemoryVectorFallbackReason.invalidVector;
      }
      return MemoryVectorFallbackReason.requestFailed;
    }
    if (error is DioException) {
      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout) {
        return MemoryVectorFallbackReason.timeout;
      }
    }
    return MemoryVectorFallbackReason.requestFailed;
  }

  static String _formatRedactedError(
    Object error, {
    ProviderRuntimeCredentials? creds,
  }) {
    if (error is ProviderError) {
      final detail = redactMemoryHistoryText(
        error.displayMessage(
          apiKey: creds?.apiKey ?? '',
          extraSecrets: creds?.redactionSecrets ?? const [],
        ),
      );
      if (detail.isEmpty || detail == error.userMessage) {
        return error.userMessage;
      }
      return '${error.userMessage}：$detail';
    }
    if (error is Failure) {
      final clean = redactMemoryHistoryText(error.userMessage);
      return clean.isEmpty ? '向量请求失败' : clean;
    }
    var detail = error.toString().trim();
    if (creds != null) {
      for (final secret in creds.redactionSecrets) {
        if (secret.isNotEmpty) {
          detail = detail.replaceAll(secret, '[redacted]');
        }
      }
    }
    detail = redactMemoryHistoryText(detail);
    if (detail.length > 200) {
      detail = '${detail.substring(0, 200)}…';
    }
    return detail.isEmpty ? '向量连接测试失败（${error.runtimeType}）' : detail;
  }

  static String _normalizeQueryText(String raw) =>
      raw.trim().replaceAll(RegExp(r'\s+'), ' ');

  static String _buildQueryCacheKey({
    required String modelKey,
    required EmbeddingTaskType taskType,
    required Set<MemoryScopeType> authorizedScopes,
    required MemoryAccessScope accessScope,
    required String? assistantId,
    required String? projectId,
    required int authConfigVersion,
    required int routingConfigVersion,
    required String normalizedQuery,
  }) {
    final sortedScopes = [for (final s in authorizedScopes) s.name]..sort();
    final payload = jsonEncode([
      modelKey,
      taskType.name,
      accessScope.name,
      sortedScopes,
      assistantId ?? '',
      projectId ?? '',
      authConfigVersion,
      routingConfigVersion,
      normalizedQuery.toLowerCase(),
    ]);
    return sha256.convert(utf8.encode(payload)).toString();
  }

  static int _estimateVectorCacheBytes(int dim) => dim * 8 + 128;

  static String _dayKeyFor(DateTime dt) {
    final local = dt.toLocal();
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
  }

  static int _estimateEmbeddingTokens(List<String> inputs) {
    var total = 0;
    for (final text in inputs) {
      if (text.isEmpty) continue;
      var cjkCount = 0;
      var asciiCount = 0;
      var otherCount = 0;
      for (final rune in text.runes) {
        if (rune < 0x80) {
          asciiCount++;
        } else if ((rune >= 0x4E00 && rune <= 0x9FFF) ||
            (rune >= 0x3400 && rune <= 0x4DBF) ||
            (rune >= 0x3000 && rune <= 0x30FF) ||
            (rune >= 0xFF00 && rune <= 0xFFEF)) {
          cjkCount++;
        } else {
          otherCount++;
        }
      }
      total += math.max(
        1,
        (asciiCount / 4.0).ceil() +
            (cjkCount * 0.85).ceil() +
            (otherCount * 0.75).ceil(),
      );
    }
    return total;
  }

  static double _estimateEmbeddingCostUsd({
    required int tokens,
    required ModelCatalog? catalog,
    required String presetId,
    required String requestedModelId,
    String? responseModelId,
  }) {
    if (tokens <= 0) return 0.0;
    if (catalog != null && requestedModelId.trim().isNotEmpty) {
      final matched = catalog.lookupCostMatch(
        presetId: presetId,
        requestedModelId: requestedModelId,
        responseModelId: responseModelId,
      );
      if (matched != null) {
        final rates = matched.cost.ratesForInputTokens(tokens);
        return (tokens * rates.input) / 1000000.0;
      }
    }
    // 目录未收录该向量模型价格时的保守回退单价（$0.15 / 1M tokens）。
    return (tokens * 0.15) / 1000000.0;
  }
}

class _ResolvedEmbeddingTarget {
  const _ResolvedEmbeddingTarget({
    required this.profile,
    required this.modelId,
    required this.endpointFingerprint,
    required this.outputDimension,
    required this.modelKey,
    required this.routingConfigVersion,
  });

  final ProviderProfile profile;
  final String modelId;
  final String endpointFingerprint;
  final int? outputDimension;
  final String modelKey;
  final int routingConfigVersion;
}

class _CachedQueryVector {
  const _CachedQueryVector({
    required this.vector,
    required this.modelKey,
    required this.dimension,
    required this.estimatedBytes,
    required this.expiresAt,
  });

  final List<double> vector;
  final String modelKey;
  final int dimension;
  final int estimatedBytes;
  final DateTime expiresAt;
}

class _QueuedEmbeddingItem {
  const _QueuedEmbeddingItem({
    required this.entry,
    required this.isHistoricalBackfill,
  });

  final MemoryEntry entry;
  final bool isHistoricalBackfill;
}

class _EmbeddingTaskSnapshot {
  const _EmbeddingTaskSnapshot({
    required this.entryId,
    required this.revision,
    required this.scopeType,
    required this.ownerId,
    required this.contentHash,
    required this.normalizedInput,
    required this.targetModelKey,
    required this.targetProfileId,
    required this.targetEndpointFingerprint,
    required this.targetModelId,
    required this.authConfigVersion,
    required this.routingConfigVersion,
    required this.isHistoricalBackfill,
    required this.primaryConversationId,
    required this.sourceItem,
  });

  final String entryId;
  final int revision;
  final MemoryScopeType scopeType;
  final String? ownerId;
  final String contentHash;
  final String normalizedInput;
  final String targetModelKey;
  final String targetProfileId;
  final String targetEndpointFingerprint;
  final String targetModelId;
  final int authConfigVersion;
  final int routingConfigVersion;
  final bool isHistoricalBackfill;
  final String? primaryConversationId;
  final _QueuedEmbeddingItem sourceItem;
}

@Riverpod(keepAlive: true, dependencies: [settingsStorage, modelCatalog])
Future<MemoryEmbeddingService> memoryEmbeddingService(Ref ref) async {
  final service = MemoryEmbeddingService(
    memories: await ref.watch(memoryRepositoryProvider.future),
    personalization: await ref.watch(personalizationRepositoryProvider.future),
    profiles: await ref.watch(providerProfileRepositoryProvider.future),
    settings: ref.watch(settingsStorageProvider),
    keys: ref.watch(secureKeyStorageProvider),
    credentials: ref.watch(providerCredentialResolverProvider),
    requests: await ref.watch(modelRequestRepositoryProvider.future),
    buildProvider: ref.watch(embeddingProviderFactoryProvider),
    loadModelCatalog: () => ref.read(modelCatalogProvider.future),
  );
  ref.onDispose(service.dispose);
  return service;
}
