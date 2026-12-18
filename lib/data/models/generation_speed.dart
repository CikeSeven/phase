import 'package:flutter/foundation.dart';

import 'model_request_record.dart';

/// 模型生成速度所使用的输出 token 计数来源。
enum OutputTokenSource {
  /// 来自服务端协议明确回报的用量（如 usage.outputTokens / Gemini 实时 usageMetadata）。
  reported,

  /// 由本地 BPE 分词器或校准估算得出（如流式期尚未收口，或网关未返回 usage）。
  estimated,
}

/// 模型生成速度计算所采用的耗时口径。
enum GenerationDurationBasis {
  /// 纯解码耗时（末帧时间 − 首字时间），已剔除首字延迟（TTFT）。
  decode,

  /// 整次请求耗时（末帧时间 − 发包时间），用于单块缓冲或静默隐藏推理场景防失真。
  total,
}

/// 单次模型请求的生成耗时与速率落库事实（纯数值，不含任何正文或凭据）。
@immutable
class ModelRequestTiming {
  const ModelRequestTiming({
    required this.totalDurationMs,
    required this.effectiveDurationMs,
    required this.durationBasis,
    required this.outputTokens,
    required this.localOutputTokens,
    required this.tokenSource,
    this.firstTokenLatencyMs,
    this.decodeDurationMs,
    this.reasoningTokens,
  });

  /// 首字延迟（TTFT，毫秒）；未能捕获首字事件时为 null。
  final int? firstTokenLatencyMs;

  /// 纯解码时长（末帧 − 首字，毫秒）；未能捕获首字事件时为 null。
  final int? decodeDurationMs;

  /// 整次模型尝试总耗时（毫秒）。
  final int totalDurationMs;

  /// 最终用于计算速度的有效分母时长（毫秒）。
  final int effectiveDurationMs;

  /// 有效分母的口径（纯解码 / 整次请求）。
  final GenerationDurationBasis durationBasis;

  /// 用于计算速度的输出 token 数（服务端实报优先，缺省取本地 BPE 计数）。
  final int outputTokens;

  /// 服务端报告的推理子项 token 数（可选，用于详情拆解）。
  final int? reasoningTokens;

  /// 本地统计的可见输出 token 数（正文 + 公开思考 + 工具调用参数）。
  final int localOutputTokens;

  /// [outputTokens] 的来源。
  final OutputTokenSource tokenSource;

  /// 计算得到的生成速度（tokens/sec）；输入无效时返回 null。
  double? get tokensPerSecond {
    if (outputTokens <= 0 || effectiveDurationMs <= 0) return null;
    final rate = (outputTokens * 1000.0) / effectiveDurationMs;
    if (!rate.isFinite || rate <= 0) return null;
    return rate;
  }

  Map<String, dynamic> toJson() => {
    if (firstTokenLatencyMs != null) 'firstTokenLatencyMs': firstTokenLatencyMs,
    if (decodeDurationMs != null) 'decodeDurationMs': decodeDurationMs,
    'totalDurationMs': totalDurationMs,
    'effectiveDurationMs': effectiveDurationMs,
    'durationBasis': durationBasis.name,
    'outputTokens': outputTokens,
    if (reasoningTokens != null) 'reasoningTokens': reasoningTokens,
    'localOutputTokens': localOutputTokens,
    'tokenSource': tokenSource.name,
  };

  static ModelRequestTiming? tryFromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final totalMs = _nonNegativeInt(raw['totalDurationMs']);
    final effectiveMs = _nonNegativeInt(raw['effectiveDurationMs']);
    final outputTokens = _nonNegativeInt(raw['outputTokens']);
    final localTokens = _nonNegativeInt(raw['localOutputTokens']) ?? 0;
    if (totalMs == null || effectiveMs == null || outputTokens == null) {
      return null;
    }
    final basisName = raw['durationBasis'] as String?;
    final sourceName = raw['tokenSource'] as String?;
    final basis = GenerationDurationBasis.values
        .where((e) => e.name == basisName)
        .firstOrNull;
    final source = OutputTokenSource.values
        .where((e) => e.name == sourceName)
        .firstOrNull;
    if (basis == null || source == null) return null;
    return ModelRequestTiming(
      firstTokenLatencyMs: _nonNegativeInt(raw['firstTokenLatencyMs']),
      decodeDurationMs: _nonNegativeInt(raw['decodeDurationMs']),
      totalDurationMs: totalMs,
      effectiveDurationMs: effectiveMs,
      durationBasis: basis,
      outputTokens: outputTokens,
      reasoningTokens: _nonNegativeInt(raw['reasoningTokens']),
      localOutputTokens: localTokens,
      tokenSource: source,
    );
  }

  static int? _nonNegativeInt(Object? value) =>
      value is int && value >= 0 ? value : null;

  @override
  bool operator ==(Object other) =>
      other is ModelRequestTiming &&
      other.firstTokenLatencyMs == firstTokenLatencyMs &&
      other.decodeDurationMs == decodeDurationMs &&
      other.totalDurationMs == totalDurationMs &&
      other.effectiveDurationMs == effectiveDurationMs &&
      other.durationBasis == durationBasis &&
      other.outputTokens == outputTokens &&
      other.reasoningTokens == reasoningTokens &&
      other.localOutputTokens == localOutputTokens &&
      other.tokenSource == tokenSource;

  @override
  int get hashCode => Object.hash(
    firstTokenLatencyMs,
    decodeDurationMs,
    totalDurationMs,
    effectiveDurationMs,
    durationBasis,
    outputTokens,
    reasoningTokens,
    localOutputTokens,
    tokenSource,
  );
}

/// 聊天输入栏速度指示器使用的不可变展示快照（覆盖实时流式与收口态）。
@immutable
class GenerationSpeedSnapshot {
  const GenerationSpeedSnapshot({
    required this.tokensPerSecond,
    required this.isStreaming,
    required this.tokenSource,
    required this.durationBasis,
    required this.outputTokens,
    this.reasoningTokens,
    this.firstTokenLatencyMs,
    this.decodeDurationMs,
    this.effectiveDurationMs,
    this.requestId,
    this.runId,
    this.modelId,
    this.runRequestCount = 1,
    this.runAverageTokensPerSecond,
    this.runTotalOutputTokens,
    this.runTotalDurationMs,
  });

  final double tokensPerSecond;
  final bool isStreaming;
  final OutputTokenSource tokenSource;
  final GenerationDurationBasis durationBasis;
  final int outputTokens;
  final int? reasoningTokens;
  final int? firstTokenLatencyMs;
  final int? decodeDurationMs;
  final int? effectiveDurationMs;
  final String? requestId;
  final String? runId;
  final String? modelId;

  /// 所属多步运行中包含有效测速的主请求次数。
  final int runRequestCount;

  /// 多步运行按 `Σ outputTokens / Σ effectiveDurationMs` 加权汇总的平均速率。
  final double? runAverageTokensPerSecond;
  final int? runTotalOutputTokens;
  final int? runTotalDurationMs;

  GenerationSpeedSnapshot copyWith({
    double? tokensPerSecond,
    bool? isStreaming,
    OutputTokenSource? tokenSource,
    GenerationDurationBasis? durationBasis,
    int? outputTokens,
    int? reasoningTokens,
    int? firstTokenLatencyMs,
    int? decodeDurationMs,
    int? effectiveDurationMs,
    String? requestId,
    String? runId,
    String? modelId,
    int? runRequestCount,
    double? runAverageTokensPerSecond,
    int? runTotalOutputTokens,
    int? runTotalDurationMs,
  }) => GenerationSpeedSnapshot(
    tokensPerSecond: tokensPerSecond ?? this.tokensPerSecond,
    isStreaming: isStreaming ?? this.isStreaming,
    tokenSource: tokenSource ?? this.tokenSource,
    durationBasis: durationBasis ?? this.durationBasis,
    outputTokens: outputTokens ?? this.outputTokens,
    reasoningTokens: reasoningTokens ?? this.reasoningTokens,
    firstTokenLatencyMs: firstTokenLatencyMs ?? this.firstTokenLatencyMs,
    decodeDurationMs: decodeDurationMs ?? this.decodeDurationMs,
    effectiveDurationMs: effectiveDurationMs ?? this.effectiveDurationMs,
    requestId: requestId ?? this.requestId,
    runId: runId ?? this.runId,
    modelId: modelId ?? this.modelId,
    runRequestCount: runRequestCount ?? this.runRequestCount,
    runAverageTokensPerSecond:
        runAverageTokensPerSecond ?? this.runAverageTokensPerSecond,
    runTotalOutputTokens: runTotalOutputTokens ?? this.runTotalOutputTokens,
    runTotalDurationMs: runTotalDurationMs ?? this.runTotalDurationMs,
  );

  @override
  bool operator ==(Object other) =>
      other is GenerationSpeedSnapshot &&
      other.tokensPerSecond == tokensPerSecond &&
      other.isStreaming == isStreaming &&
      other.tokenSource == tokenSource &&
      other.durationBasis == durationBasis &&
      other.outputTokens == outputTokens &&
      other.reasoningTokens == reasoningTokens &&
      other.firstTokenLatencyMs == firstTokenLatencyMs &&
      other.decodeDurationMs == decodeDurationMs &&
      other.effectiveDurationMs == effectiveDurationMs &&
      other.requestId == requestId &&
      other.runId == runId &&
      other.modelId == modelId &&
      other.runRequestCount == runRequestCount &&
      other.runAverageTokensPerSecond == runAverageTokensPerSecond &&
      other.runTotalOutputTokens == runTotalOutputTokens &&
      other.runTotalDurationMs == runTotalDurationMs;

  @override
  int get hashCode => Object.hash(
    tokensPerSecond,
    isStreaming,
    tokenSource,
    durationBasis,
    outputTokens,
    reasoningTokens,
    firstTokenLatencyMs,
    decodeDurationMs,
    effectiveDurationMs,
    requestId,
    runId,
    modelId,
    runRequestCount,
    runAverageTokensPerSecond,
    runTotalOutputTokens,
    runTotalDurationMs,
  );
}

/// 格式化生成速度（统一 1 位小数 + `tok/s`，搭配等宽数字避免抖宽）。
String formatTokensPerSecond(double tps) => '${tps.toStringAsFixed(1)} tok/s';

/// 格式化延迟与生成耗时（毫秒 / 秒 / 分秒自适应）。
String formatSpeedDuration(int durationMs) {
  if (durationMs < 0) return '0 ms';
  if (durationMs < 1000) return '$durationMs ms';
  if (durationMs < 10000) return '${(durationMs / 1000).toStringAsFixed(2)} s';
  if (durationMs < 60000) return '${(durationMs / 1000).toStringAsFixed(1)} s';
  final minutes = durationMs ~/ 60000;
  final seconds = ((durationMs % 60000) / 1000).round();
  return '$minutes 分 $seconds 秒';
}

/// 从会话历史请求记录中还原最近一次主聊天请求的落地速度（含多步运行加权平均）。
GenerationSpeedSnapshot? latestGenerationSpeedFromRequests(
  Iterable<ModelRequestRecord> records,
) {
  ModelRequestRecord? latest;
  DateTime? latestTime;
  for (final record in records) {
    if (!record.isActual || record.purpose != ModelRequestPurpose.chat) {
      continue;
    }
    final tps = record.timing?.tokensPerSecond;
    if (tps == null) continue;
    final stamp = record.finishedAt ?? record.startedAt ?? record.createdAt;
    if (latest == null ||
        stamp.isAfter(latestTime!) ||
        (stamp.isAtSameMomentAs(latestTime) &&
            record.id.compareTo(latest.id) > 0)) {
      latest = record;
      latestTime = stamp;
    }
  }
  if (latest == null) return null;
  final timing = latest.timing!;
  final tps = timing.tokensPerSecond!;

  int runRequests = 1;
  double? runAverageTps;
  int? runTotalOutput;
  int? runTotalDuration;
  final runId = latest.runId;
  if (runId != null) {
    var count = 0;
    var outputSum = 0;
    var durationSum = 0;
    for (final record in records) {
      if (!record.isActual ||
          record.purpose != ModelRequestPurpose.chat ||
          record.runId != runId) {
        continue;
      }
      final t = record.timing;
      if (t == null || t.tokensPerSecond == null) continue;
      count++;
      outputSum += t.outputTokens;
      durationSum += t.effectiveDurationMs;
    }
    if (count > 1 && outputSum > 0 && durationSum > 0) {
      runRequests = count;
      runTotalOutput = outputSum;
      runTotalDuration = durationSum;
      runAverageTps = (outputSum * 1000.0) / durationSum;
    }
  }

  return GenerationSpeedSnapshot(
    tokensPerSecond: tps,
    isStreaming: false,
    tokenSource: timing.tokenSource,
    durationBasis: timing.durationBasis,
    outputTokens: timing.outputTokens,
    reasoningTokens: timing.reasoningTokens,
    firstTokenLatencyMs: timing.firstTokenLatencyMs,
    decodeDurationMs: timing.decodeDurationMs,
    effectiveDurationMs: timing.effectiveDurationMs,
    requestId: latest.id,
    runId: latest.runId,
    modelId: latest.responseModelId ?? latest.requestedModelId,
    runRequestCount: runRequests,
    runAverageTokensPerSecond: runAverageTps,
    runTotalOutputTokens: runTotalOutput,
    runTotalDurationMs: runTotalDuration,
  );
}
