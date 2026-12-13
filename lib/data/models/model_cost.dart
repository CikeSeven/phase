import 'dart:math' as math;

import 'api_protocol.dart';
import 'model_catalog.dart';
import 'model_request_record.dart';
import 'openai_cache.dart';
import 'token_usage.dart';

double? _nonNegativeFiniteDouble(Object? value) {
  if (value is! num || !value.isFinite || value < 0) return null;
  return value.toDouble();
}

int? _positiveInt(Object? value) {
  if (value is! num || !value.isFinite || value <= 0) return null;
  final parsed = value.toInt();
  return parsed > 0 ? parsed : null;
}

num _compactJsonNumber(double value) {
  final rounded = value.roundToDouble();
  if (value == rounded && value.abs() <= 9007199254740991) {
    return value.toInt();
  }
  return value;
}

/// 超过指定输入 token 阈值后生效的阶梯单价（美元 / 百万 token）。
class ModelCostTier {
  const ModelCostTier({
    required this.inputTokensAbove,
    required this.input,
    required this.output,
    this.cacheRead,
    this.cacheWrite,
  });

  final int inputTokensAbove;
  final double input;
  final double output;
  final double? cacheRead;
  final double? cacheWrite;

  Map<String, dynamic> toJson() => {
    'a': inputTokensAbove,
    'i': _compactJsonNumber(input),
    'o': _compactJsonNumber(output),
    if (cacheRead != null) 'r': _compactJsonNumber(cacheRead!),
    if (cacheWrite != null) 'w': _compactJsonNumber(cacheWrite!),
  };

  static ModelCostTier? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final above = _positiveInt(raw['a']);
    final input = _nonNegativeFiniteDouble(raw['i']);
    final output = _nonNegativeFiniteDouble(raw['o']);
    if (above == null || input == null || output == null) return null;
    return ModelCostTier(
      inputTokensAbove: above,
      input: input,
      output: output,
      cacheRead: _nonNegativeFiniteDouble(raw['r']),
      cacheWrite: _nonNegativeFiniteDouble(raw['w']),
    );
  }
}

/// models.dev 单价元数据（美元 / 百万 token）。
class ModelCostSpec {
  const ModelCostSpec({
    required this.input,
    required this.output,
    this.cacheRead,
    this.cacheWrite,
    this.tiers = const [],
  });

  final double input;
  final double output;
  final double? cacheRead;
  final double? cacheWrite;
  final List<ModelCostTier> tiers;

  /// 按总输入 token 数解析生效档位；返回命中的阶梯阈值（null 为基础档）。
  ({
    double input,
    double output,
    double? cacheRead,
    double? cacheWrite,
    int? tierAbove,
  })
  ratesForInputTokens(int totalInputTokens) {
    ModelCostTier? matched;
    for (final tier in tiers) {
      if (totalInputTokens > tier.inputTokensAbove &&
          (matched == null ||
              tier.inputTokensAbove > matched.inputTokensAbove)) {
        matched = tier;
      }
    }
    if (matched != null) {
      return (
        input: matched.input,
        output: matched.output,
        cacheRead: matched.cacheRead,
        cacheWrite: matched.cacheWrite,
        tierAbove: matched.inputTokensAbove,
      );
    }
    return (
      input: input,
      output: output,
      cacheRead: cacheRead,
      cacheWrite: cacheWrite,
      tierAbove: null,
    );
  }

  Map<String, dynamic> toJson() => {
    'i': _compactJsonNumber(input),
    'o': _compactJsonNumber(output),
    if (cacheRead != null) 'r': _compactJsonNumber(cacheRead!),
    if (cacheWrite != null) 'w': _compactJsonNumber(cacheWrite!),
    if (tiers.isNotEmpty) 't': [for (final tier in tiers) tier.toJson()],
  };

  static ModelCostSpec? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final input = _nonNegativeFiniteDouble(raw['i']);
    final output = _nonNegativeFiniteDouble(raw['o']);
    if (input == null || output == null) return null;
    final rawTiers = raw['t'];
    final tiers = <ModelCostTier>[];
    if (rawTiers is List) {
      for (final item in rawTiers) {
        final parsed = ModelCostTier.tryFromJson(item);
        if (parsed != null) tiers.add(parsed);
      }
      tiers.sort((a, b) => a.inputTokensAbove.compareTo(b.inputTokensAbove));
    }
    return ModelCostSpec(
      input: input,
      output: output,
      cacheRead: _nonNegativeFiniteDouble(raw['r']),
      cacheWrite: _nonNegativeFiniteDouble(raw['w']),
      tiers: List.unmodifiable(tiers),
    );
  }

  /// 解析 models.dev `cost` 对象（含 `tiers` 与旧版 `context_over_200k`）。
  static ModelCostSpec? fromModelsDevJson(Object? raw) {
    if (raw is! Map) return null;
    final input = _nonNegativeFiniteDouble(raw['input']);
    final output = _nonNegativeFiniteDouble(raw['output']);
    if (input == null || output == null) return null;
    final tiersByThreshold = <int, ModelCostTier>{};
    final rawTiers = raw['tiers'];
    if (rawTiers is List) {
      for (final item in rawTiers) {
        if (item is! Map) continue;
        final meta = item['tier'];
        if (meta is! Map || meta['type'] != 'context') continue;
        final size = _positiveInt(meta['size']);
        final tierInput = _nonNegativeFiniteDouble(item['input']);
        final tierOutput = _nonNegativeFiniteDouble(item['output']);
        if (size == null || tierInput == null || tierOutput == null) continue;
        tiersByThreshold[size] = ModelCostTier(
          inputTokensAbove: size,
          input: tierInput,
          output: tierOutput,
          cacheRead: _nonNegativeFiniteDouble(item['cache_read']),
          cacheWrite: _nonNegativeFiniteDouble(item['cache_write']),
        );
      }
    }
    if (tiersByThreshold.isEmpty) {
      final over200k = raw['context_over_200k'];
      if (over200k is Map) {
        final tierInput = _nonNegativeFiniteDouble(over200k['input']);
        final tierOutput = _nonNegativeFiniteDouble(over200k['output']);
        if (tierInput != null && tierOutput != null) {
          tiersByThreshold[200000] = ModelCostTier(
            inputTokensAbove: 200000,
            input: tierInput,
            output: tierOutput,
            cacheRead: _nonNegativeFiniteDouble(over200k['cache_read']),
            cacheWrite: _nonNegativeFiniteDouble(over200k['cache_write']),
          );
        }
      }
    }
    final tiers = tiersByThreshold.values.toList()
      ..sort((a, b) => a.inputTokensAbove.compareTo(b.inputTokensAbove));
    return ModelCostSpec(
      input: input,
      output: output,
      cacheRead: _nonNegativeFiniteDouble(raw['cache_read']),
      cacheWrite: _nonNegativeFiniteDouble(raw['cache_write']),
      tiers: List.unmodifiable(tiers),
    );
  }
}

enum CostEstimateStatus { estimated, unknownPrice, missingUsage }

/// 单次请求的费用估算结果；未知单价或用量不完整时绝不伪装精确数值。
class RequestCostEstimate {
  const RequestCostEstimate._({
    required this.status,
    this.inputUsd,
    this.outputUsd,
    this.cacheReadUsd,
    this.cacheWriteUsd,
    this.totalUsd,
    this.appliedTierAbove,
    this.matchedProviderId,
    this.matchedModelId,
  });

  const RequestCostEstimate.unknownPrice()
    : this._(status: CostEstimateStatus.unknownPrice);

  const RequestCostEstimate.missingUsage({
    String? matchedProviderId,
    String? matchedModelId,
  }) : this._(
         status: CostEstimateStatus.missingUsage,
         matchedProviderId: matchedProviderId,
         matchedModelId: matchedModelId,
       );

  const RequestCostEstimate.estimated({
    required double inputUsd,
    required double outputUsd,
    required double cacheReadUsd,
    required double cacheWriteUsd,
    required double totalUsd,
    int? appliedTierAbove,
    String? matchedProviderId,
    String? matchedModelId,
  }) : this._(
         status: CostEstimateStatus.estimated,
         inputUsd: inputUsd,
         outputUsd: outputUsd,
         cacheReadUsd: cacheReadUsd,
         cacheWriteUsd: cacheWriteUsd,
         totalUsd: totalUsd,
         appliedTierAbove: appliedTierAbove,
         matchedProviderId: matchedProviderId,
         matchedModelId: matchedModelId,
       );

  final CostEstimateStatus status;
  final double? inputUsd;
  final double? outputUsd;
  final double? cacheReadUsd;
  final double? cacheWriteUsd;
  final double? totalUsd;
  final int? appliedTierAbove;
  final String? matchedProviderId;
  final String? matchedModelId;

  bool get isEstimated => status == CostEstimateStatus.estimated;
}

/// 按运行或会话范围汇总的费用估算。
class RequestCostTotals {
  const RequestCostTotals({
    required this.totalUsd,
    required this.requestCount,
    required this.pricedRequests,
    required this.unknownPriceRequests,
    required this.missingUsageRequests,
    required this.includesPending,
    required this.byRequestId,
  });

  final double? totalUsd;
  final int requestCount;
  final int pricedRequests;
  final int unknownPriceRequests;
  final int missingUsageRequests;
  final bool includesPending;
  final Map<String, RequestCostEstimate> byRequestId;

  bool get isComplete =>
      requestCount > 0 && !includesPending && pricedRequests == requestCount;
}

const _tokensPerMillion = 1000000.0;

/// 估算单次模型请求的参考费用（USD）。
///
/// 优先使用服务端返回的 `responseModelId` 匹配目录单价，未命中时回退
/// `requestedModelId`；缺失必要单价或 Token 计数时返回对应未知状态。
RequestCostEstimate estimateRequestCost(
  ModelRequestRecord record, {
  required ModelCatalog catalog,
  String presetId = '',
}) {
  final matched = catalog.lookupCostMatch(
    presetId: presetId,
    requestedModelId: record.requestedModelId,
    responseModelId: record.responseModelId,
  );
  if (matched == null) {
    return const RequestCostEstimate.unknownPrice();
  }
  final usage = record.usage;
  if (usage == null) {
    return RequestCostEstimate.missingUsage(
      matchedProviderId: matched.providerId,
      matchedModelId: matched.modelId,
    );
  }

  final outputTokens = usage.value(UsageField.outputTokens);
  final responses = record.protocol == ApiProtocol.openaiResponses.name;
  final openAi =
      responses || record.protocol == ApiProtocol.openaiCompletions.name;
  final expectsWrites =
      openAi && openAiCacheWriteModels.contains(matched.modelId);
  // 缺少新模型的必要计数时，旧记录也不能把全部输入按普通价估算。
  if (outputTokens == null ||
      usage.invalidFields.contains(UsageField.cacheReadTokens) ||
      usage.invalidFields.contains(UsageField.cacheWriteTokens) ||
      (expectsWrites &&
          (usage.cacheWriteTokens == null || usage.cacheReadTokens == null))) {
    return RequestCostEstimate.missingUsage(
      matchedProviderId: matched.providerId,
      matchedModelId: matched.modelId,
    );
  }

  final promptTokens = usage.value(UsageField.promptTokens);
  final uncachedTokens = usage.value(UsageField.uncachedInputTokens);
  final cacheReadTokens = usage.value(UsageField.cacheReadTokens);
  final cacheWriteTokens = usage.value(UsageField.cacheWriteTokens);

  final effectiveCacheRead = cacheReadTokens ?? 0;
  final effectiveCacheWrite = cacheWriteTokens ?? 0;
  final int? effectiveUncached;
  if (uncachedTokens != null) {
    effectiveUncached = uncachedTokens;
  } else if (promptTokens != null &&
      effectiveCacheRead == 0 &&
      effectiveCacheWrite == 0) {
    effectiveUncached = promptTokens;
  } else {
    effectiveUncached = null;
  }

  if (effectiveUncached == null) {
    return RequestCostEstimate.missingUsage(
      matchedProviderId: matched.providerId,
      matchedModelId: matched.modelId,
    );
  }

  final totalInputForTier =
      promptTokens ??
      (effectiveUncached + effectiveCacheRead + effectiveCacheWrite);
  final rates = matched.cost.ratesForInputTokens(totalInputForTier);

  if (effectiveCacheRead > 0 && rates.cacheRead == null) {
    return const RequestCostEstimate.unknownPrice();
  }

  // Responses 的两个 TTL 是互斥写入分桶。缺少拆分或非官方目录
  // 时不把 12h 写入按短时单价估算，也不复用 Anthropic 的 1h 规则。
  final short = usage.cacheWrite30mTokens;
  final extended = usage.cacheWrite12hTokens;
  if (responses && effectiveCacheWrite > 0) {
    if (short == null ||
        extended == null ||
        short < 0 ||
        extended < 0 ||
        short + extended != effectiveCacheWrite) {
      return RequestCostEstimate.missingUsage(
        matchedProviderId: matched.providerId,
        matchedModelId: matched.modelId,
      );
    }
    if (matched.providerId != 'openai' || !expectsWrites) {
      return const RequestCostEstimate.unknownPrice();
    }
  }
  final longWrite = math.min(
    usage.cacheWrite1hTokens ?? 0,
    effectiveCacheWrite,
  );
  final shortWrite = effectiveCacheWrite - longWrite;
  if (!responses && shortWrite > 0 && rates.cacheWrite == null) {
    return const RequestCostEstimate.unknownPrice();
  }

  final inputUsd = (effectiveUncached * rates.input) / _tokensPerMillion;
  final outputUsd = (outputTokens * rates.output) / _tokensPerMillion;
  final cacheReadUsd = effectiveCacheRead == 0
      ? 0.0
      : (effectiveCacheRead * rates.cacheRead!) / _tokensPerMillion;
  // Anthropic 1h 提示缓存写入按 2 倍基础输入单价计费，5m 写入使用目录 cache_write 单价。
  final shortWriteUsd = responses || shortWrite == 0
      ? 0.0
      : (shortWrite * rates.cacheWrite!) / _tokensPerMillion;
  final longWriteUsd = (longWrite * rates.input * 2.0) / _tokensPerMillion;
  final cacheWriteUsd = responses && effectiveCacheWrite > 0
      ? (short! * 1.25 + extended! * 2.5) * rates.input / _tokensPerMillion
      : shortWriteUsd + longWriteUsd;
  final totalUsd = inputUsd + outputUsd + cacheReadUsd + cacheWriteUsd;

  return RequestCostEstimate.estimated(
    inputUsd: inputUsd,
    outputUsd: outputUsd,
    cacheReadUsd: cacheReadUsd,
    cacheWriteUsd: cacheWriteUsd,
    totalUsd: totalUsd,
    appliedTierAbove: rates.tierAbove,
    matchedProviderId: matched.providerId,
    matchedModelId: matched.modelId,
  );
}

/// 汇总同一组实际请求（由 [RequestUsageTotals] 去重过滤）的参考费用。
RequestCostTotals summarizeRequestCosts(
  RequestUsageTotals totals, {
  required ModelCatalog catalog,
  Map<String, String> presetIdByProfileId = const {},
}) {
  var sum = 0.0;
  var priced = 0;
  var unknownPrice = 0;
  var missingUsage = 0;
  final byId = <String, RequestCostEstimate>{};

  for (final record in totals.requests) {
    final estimate = estimateRequestCost(
      record,
      catalog: catalog,
      presetId: presetIdByProfileId[record.profileId] ?? '',
    );
    byId[record.id] = estimate;
    switch (estimate.status) {
      case CostEstimateStatus.estimated:
        priced++;
        sum += estimate.totalUsd!;
      case CostEstimateStatus.unknownPrice:
        unknownPrice++;
      case CostEstimateStatus.missingUsage:
        missingUsage++;
    }
  }

  return RequestCostTotals(
    totalUsd: priced > 0 ? sum : null,
    requestCount: totals.requestCount,
    pricedRequests: priced,
    unknownPriceRequests: unknownPrice,
    missingUsageRequests: missingUsage,
    includesPending: totals.includesPending,
    byRequestId: Map.unmodifiable(byId),
  );
}

/// 格式化美元参考费用；极小非零金额不误导为 `$0.00`。
String formatUsdCost(double usd) {
  if (!usd.isFinite || usd < 0) return '未知';
  if (usd == 0) return r'$0.00';
  if (usd < 0.0001) return r'< $0.0001';
  if (usd < 0.01) return '\$${usd.toStringAsFixed(4)}';
  if (usd < 1.0) return '\$${usd.toStringAsFixed(3)}';
  return '\$${usd.toStringAsFixed(2)}';
}
