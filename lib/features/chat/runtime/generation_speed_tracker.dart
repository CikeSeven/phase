import 'dart:math' as math;

import '../../../data/models/api_protocol.dart';
import '../../../data/models/chat_chunk.dart';
import '../../../data/models/generation_speed.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/token_usage.dart';
import '../context/context_budget_governance.dart';

/// 单次模型请求尝试（attempt）的生成速度与首字延迟单调计时器。
///
/// 输入：协议类型 [protocol]、流式 [ChatChunk] 事件及可选的自定义时钟/分词器（供单测注入）。
/// 输出：流式期 250ms 节流的 [GenerationSpeedSnapshot]，以及收口期经权威用量与防失真护栏校准后的 [ModelRequestTiming]。
/// 副作用：无外部状态副作用，每次模型尝试独立实例化，自动隔离重试与工具执行耗时。
class GenerationSpeedTracker {
  GenerationSpeedTracker({
    required this.protocol,
    int Function()? nowMs,
    int Function(String text)? countTokens,
    this.requestId,
    this.runId,
    String? initialModelId,
  }) : _nowMs = nowMs ?? _defaultMonotonicClock(),
       _countTokens = countTokens ?? ContextBudgetGovernance.estimateTextTokens,
       _modelId = initialModelId;

  /// 流式增量分桶分词间隔（毫秒）：避免每帧对整段文本重复分词。
  static const int bucketIntervalMs = 250;

  /// 分桶尾部留白最大长度（字符）：保留末尾未结束词元到下一桶，避免跨块重复计数。
  static const int carryMaxChars = 32;

  /// 流式期开始展示实时速度前的最小解码时长（毫秒）与最小输出量，过滤首包瞬时尖峰。
  static const int liveMinElapsedMs = 250;
  static const int liveMinTokens = 3;

  /// 单块缓冲响应判定阈值（毫秒）：若全部内容几乎在一帧内吐出，改用整次请求耗时防止除以 ~1ms 飙高。
  static const int minSingleChunkDecodeMs = 150;

  /// 低于此时长（毫秒）的极短请求不产出无意义的瞬时速度。
  static const int minMeasurableDurationMs = 50;

  final ApiProtocol protocol;
  final int Function() _nowMs;
  final int Function(String text) _countTokens;
  final String? requestId;
  final String? runId;

  String? _modelId;
  int? _startedAtMs;
  int? _firstOutputAtMs;
  int _lastBucketFlushAtMs = 0;

  int _countedTextTokens = 0;
  int _countedReasoningTokens = 0;
  int _countedToolTokens = 0;

  String _pendingText = '';
  String _pendingReasoning = '';
  String _pendingTool = '';

  final Set<String> _countedToolNamePartIds = <String>{};

  TokenUsage? _latestUsage;
  int _liveServerOutputTokens = 0;
  bool _sawPostOutputUsage = false;
  bool _finished = false;
  ModelRequestTiming? _settledTiming;

  static int Function() _defaultMonotonicClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsedMilliseconds;
  }

  /// 是否已捕获首字输出事件（已度过 TTFT 阶段）。
  bool get hasFirstOutput => _firstOutputAtMs != null;

  /// 标记请求派发起点（幂等）。
  void start() {
    _startedAtMs ??= _nowMs();
  }

  /// 消费一条协议解码后的流式事件，推进首字时间、本地分桶计数与服务端实时用量。
  void onChunk(ChatChunk chunk) {
    if (_finished) return;
    _startedAtMs ??= _nowMs();
    switch (chunk) {
      case PartStart(:final kind, :final initialContent):
        // Anthropic redacted_thinking 与工具调用首块到达即代表模型已进入输出阶段。
        if (kind == PartKind.reasoning || kind == PartKind.toolCall) {
          _markFirstOutput();
        }
        if (initialContent != null && initialContent.isNotEmpty) {
          _markFirstOutput();
          if (kind == PartKind.reasoning) {
            _appendPending(_Channel.reasoning, initialContent);
          } else {
            _appendPending(_Channel.text, initialContent);
          }
        }
      case TextDelta(:final text):
        if (text.isNotEmpty) {
          _markFirstOutput();
          _appendPending(_Channel.text, text);
        }
      case ReasoningDelta(:final text):
        if (text.isNotEmpty) {
          _markFirstOutput();
          _appendPending(_Channel.reasoning, text);
        }
      case ToolCallDelta(
        :final partId,
        :final toolName,
        :final argumentsFragment,
      ):
        final hasNewName =
            toolName != null &&
            toolName.isNotEmpty &&
            _countedToolNamePartIds.add(partId);
        final hasArgs =
            argumentsFragment != null && argumentsFragment.isNotEmpty;
        if (hasNewName || hasArgs) {
          _markFirstOutput();
          if (hasNewName) _appendPending(_Channel.tool, toolName);
          if (hasArgs) _appendPending(_Channel.tool, argumentsFragment);
        }
      case PartEnd(:final part):
        // 正常流式场景由增量事件计数，PartEnd 不重复累加；仅兜底单帧完整快照无增量到达的场景。
        if (_countedLocalTotal == 0 &&
            _pendingText.isEmpty &&
            _pendingReasoning.isEmpty &&
            _pendingTool.isEmpty) {
          switch (part) {
            case TextPart(:final text) when text.isNotEmpty:
              _markFirstOutput();
              _appendPending(_Channel.text, text);
            case ReasoningPart(:final publicText) when publicText.isNotEmpty:
              _markFirstOutput();
              _appendPending(_Channel.reasoning, publicText);
            default:
              break;
          }
        }
      case UsageChunk(:final usage):
        _onUsageChunk(usage);
      case ResponseModel(:final modelId):
        if (modelId.isNotEmpty) _modelId = modelId;
      case ProviderDelta() || ResponseEnd() || ResponseError():
        break;
    }
  }

  /// 生成当前时刻的实时速度快照；尚未满足最小观察窗口时返回 null。
  GenerationSpeedSnapshot? liveSnapshot() {
    if (_finished || _firstOutputAtMs == null || _startedAtMs == null) {
      return null;
    }
    final now = _nowMs();
    if (now - _lastBucketFlushAtMs >= bucketIntervalMs) {
      _flushBuckets(carry: true, nowMs: now);
    }
    final decodeMs = math.max(0, now - _firstOutputAtMs!);
    final localTokens = _estimateTotalLocalTokens();
    final bool useServer =
        _sawPostOutputUsage &&
        _liveServerOutputTokens > 0 &&
        _liveServerOutputTokens >= localTokens;
    final tokens = useServer ? _liveServerOutputTokens : localTokens;
    if (decodeMs < liveMinElapsedMs || tokens < liveMinTokens) {
      return null;
    }
    final tps = (tokens * 1000.0) / decodeMs;
    if (!tps.isFinite || tps <= 0) return null;
    return GenerationSpeedSnapshot(
      tokensPerSecond: tps,
      isStreaming: true,
      tokenSource: useServer
          ? OutputTokenSource.reported
          : OutputTokenSource.estimated,
      durationBasis: GenerationDurationBasis.decode,
      outputTokens: tokens,
      reasoningTokens: _latestUsage?.value(UsageField.reasoningTokens),
      firstTokenLatencyMs: math.max(0, _firstOutputAtMs! - _startedAtMs!),
      decodeDurationMs: decodeMs,
      effectiveDurationMs: decodeMs,
      requestId: requestId,
      runId: runId,
      modelId: _modelId,
    );
  }

  /// 收口本次模型尝试，结合服务端最终用量与防失真护栏产出权威 [ModelRequestTiming]。
  ModelRequestTiming? finish({
    TokenUsage? finalUsage,
    bool responseComplete = false,
  }) {
    if (_finished) return _settledTiming;
    _finished = true;
    final startedAt = _startedAtMs;
    if (startedAt == null) return null;

    final now = _nowMs();
    _flushBuckets(carry: false, nowMs: now);
    final totalMs = math.max(0, now - startedAt);
    final usage = finalUsage ?? _latestUsage;
    final reportedOutput = usage?.value(UsageField.outputTokens);
    final reportedReasoning = usage?.value(UsageField.reasoningTokens);
    final localTotal = _countedLocalTotal;

    // Anthropic 在 message_start 首帧会返回占位 output_tokens（通常为 1）；
    // 若流式被提前取消且从未收到 message_delta 后续用量，不得拿占位值充当最终输出量。
    final canTrustReportedOutput =
        reportedOutput != null &&
        reportedOutput > 0 &&
        (protocol != ApiProtocol.anthropicMessages ||
            _sawPostOutputUsage ||
            responseComplete);

    final int outputTokens;
    final OutputTokenSource tokenSource;
    if (canTrustReportedOutput) {
      outputTokens = reportedOutput;
      tokenSource = OutputTokenSource.reported;
    } else if (reportedReasoning != null && reportedReasoning > localTotal) {
      // Gemini 思考期中断或 UsageDecoder 因额外分项保留 outputTokens=null 时的保底值。
      outputTokens = reportedReasoning;
      tokenSource = OutputTokenSource.estimated;
    } else if (localTotal > 0) {
      outputTokens = localTotal;
      tokenSource = OutputTokenSource.estimated;
    } else {
      return null;
    }

    final int? ttftMs = _firstOutputAtMs == null
        ? null
        : math.max(0, _firstOutputAtMs! - startedAt);
    final int? decodeMs = _firstOutputAtMs == null
        ? null
        : math.max(0, now - _firstOutputAtMs!);

    // 护栏 1：静默隐藏推理主导（如 Responses 加密思考未返回摘要，思考耗时落在 TTFT 区间内）。
    final hiddenReasoningDominant =
        reportedReasoning != null &&
        reportedReasoning > 0 &&
        _countedReasoningTokens == 0 &&
        ttftMs != null &&
        decodeMs != null &&
        ttftMs > decodeMs;

    // 护栏 2：非流式/代理整包缓冲（解码间隔极短），无法可靠剥离 TTFT。
    final singleChunkBuffered =
        decodeMs == null ||
        (decodeMs < minSingleChunkDecodeMs &&
            totalMs >= minSingleChunkDecodeMs);

    final bool fallbackToTotal = hiddenReasoningDominant || singleChunkBuffered;
    final effectiveDurationMs = fallbackToTotal ? totalMs : decodeMs;
    if (effectiveDurationMs < minMeasurableDurationMs) return null;

    _settledTiming = ModelRequestTiming(
      firstTokenLatencyMs: ttftMs,
      decodeDurationMs: decodeMs,
      totalDurationMs: totalMs,
      effectiveDurationMs: effectiveDurationMs,
      durationBasis: fallbackToTotal
          ? GenerationDurationBasis.total
          : GenerationDurationBasis.decode,
      outputTokens: outputTokens,
      reasoningTokens: reportedReasoning,
      localOutputTokens: localTotal,
      tokenSource: tokenSource,
    );
    return _settledTiming;
  }

  /// 将已收口的 [ModelRequestTiming] 转为输入栏展示快照。
  GenerationSpeedSnapshot? settledSnapshotFrom(ModelRequestTiming? timing) {
    final tps = timing?.tokensPerSecond;
    if (timing == null || tps == null) return null;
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
      requestId: requestId,
      runId: runId,
      modelId: _modelId,
    );
  }

  void _onUsageChunk(TokenUsage usage) {
    _latestUsage = usage;
    final reportedOutput = usage.value(UsageField.outputTokens);
    final reportedReasoning = usage.value(UsageField.reasoningTokens);

    if (protocol == ApiProtocol.googleGenerativeAi) {
      // Gemini 每帧下发实时累计 usageMetadata；思考期 candidatesTokenCount 尚未就绪时读取 thoughtsTokenCount。
      final liveCandidate = reportedOutput ?? reportedReasoning;
      if (liveCandidate != null && liveCandidate > 0) {
        if (_firstOutputAtMs == null) {
          _markFirstOutput();
        }
        _liveServerOutputTokens = math.max(
          _liveServerOutputTokens,
          liveCandidate,
        );
        _sawPostOutputUsage = true;
      }
      return;
    }

    // 非 Google 协议仅在首个输出到达之后才接受实时/收口服务端输出计数，
    // 自动规避 Anthropic message_start 首帧占位 output_tokens: 1 的干扰。
    if (_firstOutputAtMs != null &&
        reportedOutput != null &&
        reportedOutput > 0) {
      _liveServerOutputTokens = math.max(
        _liveServerOutputTokens,
        reportedOutput,
      );
      _sawPostOutputUsage = true;
    }
  }

  void _markFirstOutput() {
    if (_firstOutputAtMs != null) return;
    final now = _nowMs();
    _firstOutputAtMs = now;
    _lastBucketFlushAtMs = now;
  }

  void _appendPending(_Channel channel, String delta) {
    switch (channel) {
      case _Channel.text:
        _pendingText = _pendingText.isEmpty ? delta : '$_pendingText$delta';
      case _Channel.reasoning:
        _pendingReasoning = _pendingReasoning.isEmpty
            ? delta
            : '$_pendingReasoning$delta';
      case _Channel.tool:
        _pendingTool = _pendingTool.isEmpty ? delta : '$_pendingTool$delta';
    }
    final now = _nowMs();
    if (now - _lastBucketFlushAtMs >= bucketIntervalMs) {
      _flushBuckets(carry: true, nowMs: now);
    }
  }

  void _flushBuckets({required bool carry, required int nowMs}) {
    _lastBucketFlushAtMs = nowMs;
    if (_pendingText.isNotEmpty) {
      final split = _splitForBucket(_pendingText, carry: carry);
      if (split.head.isNotEmpty) {
        _countedTextTokens += _countTokens(split.head);
      }
      _pendingText = split.tail;
    }
    if (_pendingReasoning.isNotEmpty) {
      final split = _splitForBucket(_pendingReasoning, carry: carry);
      if (split.head.isNotEmpty) {
        _countedReasoningTokens += _countTokens(split.head);
      }
      _pendingReasoning = split.tail;
    }
    if (_pendingTool.isNotEmpty) {
      final split = _splitForBucket(_pendingTool, carry: carry);
      if (split.head.isNotEmpty) {
        _countedToolTokens += _countTokens(split.head);
      }
      _pendingTool = split.tail;
    }
  }

  ({String head, String tail}) _splitForBucket(
    String text, {
    required bool carry,
  }) {
    if (!carry) return (head: text, tail: '');
    final space = text.lastIndexOf(' ');
    final newline = text.lastIndexOf('\n');
    final cut = math.max(space, newline);
    if (cut > 0 && text.length - cut <= carryMaxChars) {
      return (head: text.substring(0, cut), tail: text.substring(cut));
    }
    return (head: text, tail: '');
  }

  int get _countedLocalTotal =>
      _countedTextTokens + _countedReasoningTokens + _countedToolTokens;

  int _estimateTotalLocalTokens() {
    var total = _countedLocalTotal;
    if (_pendingText.isNotEmpty) total += _countTokens(_pendingText);
    if (_pendingReasoning.isNotEmpty) total += _countTokens(_pendingReasoning);
    if (_pendingTool.isNotEmpty) total += _countTokens(_pendingTool);
    return total;
  }
}

enum _Channel { text, reasoning, tool }
