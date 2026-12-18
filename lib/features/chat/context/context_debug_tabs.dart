import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/utils/logger.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/model_request_record.dart';
import '../../execution/execution_api.g.dart';
import '../../execution/execution_setup_controller.dart';
import '../conversation_export.dart';
import 'awareness/context_awareness_models.dart';
import 'context_budget_governance.dart';
import 'request_debug_snapshot.dart';
import 'request_debug_store.dart';

/// 合并内存与持久化 `model_requests` 中的已发送元数据历史（倒序，最新在前）。
///
/// 持久化记录同步回填 `contextSnapshot['personalization']` 与 `attemptIndex`；
/// 历史记录未记录个性化诊断时保持 `personalization == null`（UI 明确标注「未记录」）。
List<DispatchedRequestMetadataView> mergeDispatchedHistory({
  required String conversationId,
  required List<DispatchedRequestMetadataView> inMemory,
  required List<ModelRequestRecord> persistedRecords,
}) {
  final seen = <String>{for (final m in inMemory) m.requestId};
  final merged = List<DispatchedRequestMetadataView>.of(inMemory);
  for (final record in persistedRecords) {
    if (seen.contains(record.id)) continue;
    final raw = record.contextSnapshot['dispatchedDebug'];
    if (raw is! Map) continue;
    final rawPersonalization = record.contextSnapshot['personalization'];
    final persistedPersonalization = rawPersonalization is Map
        ? Map<String, dynamic>.from(rawPersonalization)
        : null;
    final parsed = DispatchedRequestMetadataView.fromPersistedJson(
      Map<String, dynamic>.from(raw),
      conversationId: conversationId,
      usage: record.usage,
      personalizationFallback: persistedPersonalization,
      attemptNumberFallback: record.attemptIndex,
    );
    if (parsed != null) {
      seen.add(record.id);
      merged.add(parsed);
    }
  }
  merged.sort((a, b) {
    final cmp = b.dispatchedAt.compareTo(a.dispatchedAt);
    if (cmp != 0) return cmp;
    return (b.attemptNumber ?? 0).compareTo(a.attemptNumber ?? 0);
  });
  return merged;
}

/// 10 种上下文装配状态的统一展示映射（标签、徽章色调、巧月图标）。
({String label, QiaoyuePillTone tone, QiaoyueIconData icon}) traceStatusMeta(
  ContextTraceStatus status,
) => switch (status) {
  ContextTraceStatus.selected => (
    label: '最终发送',
    tone: QiaoyuePillTone.ready,
    icon: QiaoyueIcons.confirm,
  ),
  ContextTraceStatus.snapshotReused => (
    label: '快照复用',
    tone: QiaoyuePillTone.progress,
    icon: QiaoyueIcons.refresh,
  ),
  ContextTraceStatus.disabled => (
    label: '未启用',
    tone: QiaoyuePillTone.neutral,
    icon: QiaoyueIcons.hide,
  ),
  ContextTraceStatus.notSearched => (
    label: '未检索',
    tone: QiaoyuePillTone.neutral,
    icon: QiaoyueIcons.searchX,
  ),
  ContextTraceStatus.belowThreshold => (
    label: '低于阈值',
    tone: QiaoyuePillTone.neutral,
    icon: QiaoyueIcons.remove,
  ),
  ContextTraceStatus.scopeMismatch => (
    label: '作用域不符',
    tone: QiaoyuePillTone.warning,
    icon: QiaoyueIcons.rejected,
  ),
  ContextTraceStatus.conflict => (
    label: '冲突',
    tone: QiaoyuePillTone.warning,
    icon: QiaoyueIcons.warning,
  ),
  ContextTraceStatus.deduplicated => (
    label: '去重',
    tone: QiaoyuePillTone.neutral,
    icon: QiaoyueIcons.copy,
  ),
  ContextTraceStatus.timeout => (
    label: '超时',
    tone: QiaoyuePillTone.warning,
    icon: QiaoyueIcons.timedOut,
  ),
  ContextTraceStatus.budgetTrimmed => (
    label: '预算裁剪',
    tone: QiaoyuePillTone.warning,
    icon: QiaoyueIcons.eraser,
  ),
};

/// 检索路径展示文案。
String formatRetrievalPath(String raw) => switch (raw) {
  'hybridVectorFts' => '向量+全文混合 (hybridVectorFts)',
  'ftsAndLexical' => '本地全文与词元 (ftsAndLexical)',
  _ => raw,
};

/// 向量降级原因展示文案。
String formatVectorFallbackReason(String raw) => switch (raw) {
  'none' => '无降级',
  'disabledBySetting' => '未开启混合检索 (disabledBySetting)',
  'unconfigured' => '未配置向量模型 (unconfigured)',
  'unauthorized' => '未授权远端出站 (unauthorized)',
  'unsupportedProtocol' => '协议不支持向量接口 (unsupportedProtocol)',
  'modelUnavailable' => '向量模型不可用 (modelUnavailable)',
  'noIndexedEntries' => '无已索引条目 (noIndexedEntries)',
  'invalidVector' => '向量无效 (invalidVector)',
  'timeout' => '向量检索超时 (timeout)',
  'requestFailed' => '向量请求失败 (requestFailed)',
  'previewLocalOnly' => '只读预览本地估算 (previewLocalOnly)',
  _ => raw,
};

/// 近期会话分段展示文案。
String formatDigestSegmentLabel(String segment) => switch (segment) {
  'overview' => '近期会话概览',
  'verbatim' => '补充原话',
  'mixed' => '概览+补充',
  _ => segment,
};

/// 工具回读名称展示文案。
String formatRecallToolLabel(String toolName) => switch (toolName) {
  'read_memory' => '记忆检索 (read_memory)',
  'search_history' => '历史搜索 (search_history)',
  'read_conversation' => '会话回读 (read_conversation)',
  'read_history' => '本会话回读 (read_history)',
  _ => toolName,
};

/// 10 类上下文预算分项卡片（本地估算，与服务端真实 Usage 严格分栏）。
class BreakdownCard extends StatelessWidget {
  const BreakdownCard({required this.breakdown, super.key});

  final ContextTokenBreakdown breakdown;

  @override
  Widget build(BuildContext context) {
    return QiaoyueGroupedCard(
      children: [
        for (final item in breakdown.labeledEntries)
          DebugKeyValueRow(label: item.label, value: '≈ ${item.tokens} token'),
        DebugKeyValueRow(
          label: '本地输入小计（1–9 类）',
          value: '≈ ${breakdown.totalInputTokens} token',
        ),
      ],
    );
  }
}

/// 查询分类 4 项标记卡片（普通问答 / 自指信息 / 纯闲聊 / 显式回忆）。
class DebugQueryFlagsCard extends StatelessWidget {
  const DebugQueryFlagsCard({
    required this.isOrdinaryQa,
    required this.isSelfInfoQuery,
    required this.isPureChitChat,
    required this.explicitRecallCue,
    super.key,
  });

  final bool isOrdinaryQa;
  final bool isSelfInfoQuery;
  final bool isPureChitChat;
  final bool explicitRecallCue;

  @override
  Widget build(BuildContext context) {
    return QiaoyueGroupedCard(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _flagPill('flag-isOrdinaryQa', '普通问答', isOrdinaryQa),
              _flagPill('flag-isSelfInfoQuery', '自指信息', isSelfInfoQuery),
              _flagPill('flag-isPureChitChat', '纯闲聊', isPureChitChat),
              _flagPill('flag-explicitRecallCue', '显式回忆', explicitRecallCue),
            ],
          ),
        ),
      ],
    );
  }

  Widget _flagPill(String keyName, String label, bool active) =>
      QiaoyueStatusPill(
        key: ValueKey(keyName),
        label: '$label：${active ? '是' : '否'}',
        tone: active ? QiaoyuePillTone.progress : QiaoyuePillTone.neutral,
        showDot: active,
      );
}

/// 统一脱敏轨迹展示模型（兼容 Tab 1 的 [ContextTraceItem] 与 Tab 2 的持久化 JSON）。
class DebugTraceViewData {
  const DebugTraceViewData({
    required this.id,
    required this.sourceKind,
    required this.bucket,
    required this.displayLabel,
    required this.version,
    required this.estimatedTokens,
    required this.relevance,
    required this.selected,
    required this.status,
    required this.reason,
    this.truncated = false,
    this.winnerId,
    this.metadata = const {},
  });

  factory DebugTraceViewData.fromTraceItem(ContextTraceItem item) =>
      DebugTraceViewData(
        id: item.candidateId,
        sourceKind: item.sourceKind,
        bucket: item.bucket,
        displayLabel: '${item.sourceKind.label} · ${item.title}',
        version: item.version,
        estimatedTokens: item.estimatedTokens,
        relevance: item.relevance,
        selected: item.selected,
        status: item.status,
        reason: item.reason,
        truncated: item.truncated,
        winnerId: item.winnerId,
        metadata: item.metadata,
      );

  factory DebugTraceViewData.fromSafeJson(Map<String, dynamic> json) {
    final id = (json['id'] as String?) ?? '';
    final sourceName = (json['source'] as String?) ?? '';
    final sourceKind = ContextSourceKind.values.firstWhere(
      (s) => s.name == sourceName,
      orElse: () => ContextSourceKind.longTermMemory,
    );
    final bucketName = (json['bucket'] as String?) ?? '';
    final bucket = ContextBudgetBucket.values.firstWhere(
      (b) => b.name == bucketName,
      orElse: () => ContextBudgetBucket.longTermMemory,
    );
    final selected = json['selected'] == true;
    final statusName = json['status'] as String?;
    final status = statusName != null
        ? ContextTraceStatus.values.firstWhere(
            (s) => s.name == statusName,
            orElse: () => selected
                ? ContextTraceStatus.selected
                : ContextTraceStatus.budgetTrimmed,
          )
        : (selected
              ? ContextTraceStatus.selected
              : ContextTraceStatus.budgetTrimmed);
    final rawMeta = json['metadata'];
    final meta = rawMeta is Map
        ? Map<String, dynamic>.from(rawMeta)
        : const <String, dynamic>{};
    final sourceRef = meta['sourceRef'] as String?;
    final displayId = (sourceRef != null && sourceRef.isNotEmpty)
        ? sourceRef
        : id;
    return DebugTraceViewData(
      id: id,
      sourceKind: sourceKind,
      bucket: bucket,
      displayLabel: displayId.isNotEmpty
          ? '${sourceKind.label} · $displayId'
          : sourceKind.label,
      version: (json['version'] as String?) ?? '—',
      estimatedTokens: (json['tokens'] as num?)?.toInt() ?? 0,
      relevance: (json['relevance'] as num?)?.toDouble() ?? 0.0,
      selected: selected,
      status: status,
      reason: (json['reason'] as String?) ?? '',
      truncated: json['truncated'] == true,
      winnerId: json['winnerId'] as String?,
      metadata: meta,
    );
  }

  final String id;
  final ContextSourceKind sourceKind;
  final ContextBudgetBucket bucket;
  final String displayLabel;
  final String version;
  final int estimatedTokens;
  final double relevance;
  final bool selected;
  final ContextTraceStatus status;
  final String reason;
  final bool truncated;
  final String? winnerId;
  final Map<String, dynamic> metadata;

  String? get digestSegment => metadata['digestSegment'] as String?;
  String? get coverageLabel => metadata['coverageLabel'] as String?;
  String? get sourceRef => metadata['sourceRef'] as String?;
  bool get usedCache => metadata['usedCache'] == true;
  bool get isLocked => metadata['locked'] == true;
  String? get condition => metadata['condition'] as String?;
  String? get scoringPath => metadata['scoringPath'] as String?;
  String? get fallbackReason => metadata['fallbackReason'] as String?;
  String? get summaryOrigin => metadata['summaryOrigin'] as String?;
  String? get summarySourceLabel => metadata['summarySourceLabel'] as String?;

  List<String> get sourceEntryIds {
    final raw = metadata['sourceEntryIds'];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is String && item.isNotEmpty) item,
    ];
  }

  /// 判断是否匹配用户输入的授权记忆 ID（覆盖单条记忆及核心信息/个人摘要聚合来源 ID）。
  bool matchesMemoryId(String normalizedMemoryId) {
    if (normalizedMemoryId.isEmpty) return false;
    if (id == normalizedMemoryId || id == 'memory:$normalizedMemoryId') {
      return true;
    }
    if (sourceRef == 'memory:$normalizedMemoryId' ||
        (sourceRef?.startsWith('memory:$normalizedMemoryId@') ?? false)) {
      return true;
    }
    if (version.startsWith('m:$normalizedMemoryId:')) {
      return true;
    }
    if (sourceEntryIds.contains(normalizedMemoryId)) {
      return true;
    }
    return false;
  }
}

/// 统一轨迹明细行（支持全部 10 种状态、胜出者追溯、近期会话分段与覆盖范围，320dp 2x 无溢出）。
class DebugTraceRow extends StatelessWidget {
  const DebugTraceRow({required this.trace, super.key});

  final DebugTraceViewData trace;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final meta = traceStatusMeta(trace.status);
    final iconColor = switch (meta.tone) {
      QiaoyuePillTone.ready => qy.ready,
      QiaoyuePillTone.progress => qy.accent,
      QiaoyuePillTone.warning => qy.err,
      QiaoyuePillTone.neutral => qy.ink2,
    };
    final segment = trace.digestSegment;
    final coverage = trace.coverageLabel;
    final sourceRef = trace.sourceRef;
    final summarySourceLabel = trace.summarySourceLabel;
    final summaryIsFallback =
        trace.summaryOrigin != null && trace.summaryOrigin != 'savedValid';
    final sourceEntryIds = trace.sourceEntryIds;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: QiaoyueIcon(meta.icon, size: 14, color: iconColor),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  trace.displayLabel,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '≈ ${trace.estimatedTokens} t',
                style: TextStyle(
                  fontSize: 12,
                  color: qy.ink2,
                  fontFeatures: QiaoyueTypography.tabularFeatures,
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              QiaoyueStatusPill(
                label: meta.label,
                tone: meta.tone,
                showDot: false,
              ),
              if (summarySourceLabel != null && summarySourceLabel.isNotEmpty)
                QiaoyueStatusPill(
                  label: '摘要：$summarySourceLabel',
                  tone: summaryIsFallback
                      ? QiaoyuePillTone.progress
                      : QiaoyuePillTone.ready,
                  showDot: false,
                ),
              if (segment != null && segment.isNotEmpty)
                QiaoyueStatusPill(
                  label: formatDigestSegmentLabel(segment),
                  tone: QiaoyuePillTone.progress,
                  showDot: false,
                ),
              if (trace.truncated)
                const QiaoyueStatusPill(
                  label: '已截断',
                  tone: QiaoyuePillTone.warning,
                  showDot: false,
                ),
              if (trace.usedCache)
                const QiaoyueStatusPill(
                  label: '缓存命中',
                  tone: QiaoyuePillTone.ready,
                  showDot: false,
                ),
              if (trace.isLocked)
                const QiaoyueStatusPill(
                  label: '已锁定',
                  tone: QiaoyuePillTone.neutral,
                  showDot: false,
                ),
              Text(
                trace.version,
                style: QiaoyueTypography.mono(
                  fontSize: 11,
                  height: 16,
                  color: qy.ink2,
                ),
              ),
            ],
          ),
          if (trace.reason.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              trace.reason,
              style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
            ),
          ],
          if (trace.winnerId != null && trace.winnerId!.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              '胜出：${trace.winnerId}',
              style: QiaoyueTypography.mono(
                fontSize: 11.5,
                height: 16,
                color: qy.accent,
              ),
            ),
          ],
          if ((coverage != null && coverage.isNotEmpty) ||
              (sourceRef != null && sourceRef.isNotEmpty) ||
              sourceEntryIds.isNotEmpty) ...[
            const SizedBox(height: 3),
            Wrap(
              spacing: 8,
              runSpacing: 2,
              children: [
                if (coverage != null && coverage.isNotEmpty)
                  Text(
                    '覆盖：$coverage',
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 16 / 11.5,
                      color: qy.ink2,
                    ),
                  ),
                if (sourceRef != null && sourceRef.isNotEmpty)
                  Text(
                    '来源：$sourceRef',
                    style: QiaoyueTypography.mono(
                      fontSize: 11,
                      height: 16,
                      color: qy.ink2,
                    ),
                  ),
                if (sourceEntryIds.isNotEmpty)
                  Text(
                    '来源 ID：${_formatSourceEntryIds(sourceEntryIds)}',
                    style: QiaoyueTypography.mono(
                      fontSize: 11,
                      height: 16,
                      color: qy.ink2,
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

String _formatSourceEntryIds(List<String> ids) {
  if (ids.length <= 4) return ids.join(', ');
  return '${ids.take(4).join(', ')} 等 ${ids.length} 条';
}

/// 解析后的单次请求个性化脱敏视图（纯只读，零原文/向量/密钥）。
class _ParsedPersonalizationView {
  const _ParsedPersonalizationView({
    required this.snapshotVersion,
    required this.authFingerprint,
    required this.isTemporarySession,
    required this.personalizationEnabled,
    required this.isOrdinaryQa,
    required this.isSelfInfoQuery,
    required this.isPureChitChat,
    required this.explicitRecallCue,
    required this.snapshotReused,
    required this.isLocalEstimate,
    required this.cacheHits,
    required this.durationMs,
    required this.usedTokens,
    required this.totalBudgetTokens,
    required this.borrowedTokens,
    required this.bucketUsed,
    required this.traces,
    required this.sourceErrors,
    required this.toolReadbacks,
    this.retrievalPath,
    this.vectorFallbackReason,
  });

  factory _ParsedPersonalizationView.fromJson(Map<String, dynamic> json) {
    final budgetMap = json['budget'] is Map
        ? Map<String, dynamic>.from(json['budget'] as Map)
        : const <String, dynamic>{};
    final rawBucketUsed = budgetMap['bucketUsed'];
    final bucketUsed = <ContextBudgetBucket, int>{};
    if (rawBucketUsed is Map) {
      for (final entry in rawBucketUsed.entries) {
        final keyName = entry.key.toString();
        final match = ContextBudgetBucket.values.where(
          (b) => b.name == keyName,
        );
        if (match.isNotEmpty) {
          bucketUsed[match.first] = (entry.value as num?)?.toInt() ?? 0;
        }
      }
    }
    final rawTraces = json['traces'];
    final traces = <DebugTraceViewData>[
      if (rawTraces is List)
        for (final item in rawTraces)
          if (item is Map)
            DebugTraceViewData.fromSafeJson(Map<String, dynamic>.from(item)),
    ];
    final rawErrors = json['sourceErrors'];
    final sourceErrors = <ContextSourceKind, String>{};
    if (rawErrors is Map) {
      for (final entry in rawErrors.entries) {
        final keyName = entry.key.toString();
        final match = ContextSourceKind.values.where((s) => s.name == keyName);
        if (match.isNotEmpty) {
          sourceErrors[match.first] = entry.value?.toString() ?? '';
        }
      }
    }
    final rawReadbacks = json['toolReadbacks'];
    final toolReadbacks = <_ToolReadbackView>[
      if (rawReadbacks is List)
        for (final item in rawReadbacks)
          if (item is Map)
            _ToolReadbackView.fromJson(Map<String, dynamic>.from(item)),
    ];
    return _ParsedPersonalizationView(
      snapshotVersion: (json['snapshotVersion'] as String?) ?? '—',
      authFingerprint: (json['authFingerprint'] as String?) ?? '',
      isTemporarySession: json['isTemporarySession'] == true,
      personalizationEnabled: json['personalizationEnabled'] != false,
      isOrdinaryQa: json['isOrdinaryQa'] == true,
      isSelfInfoQuery: json['isSelfInfoQuery'] == true,
      isPureChitChat: json['isPureChitChat'] == true,
      explicitRecallCue: json['explicitRecallCue'] == true,
      snapshotReused: json['snapshotReused'] == true,
      isLocalEstimate: json['isLocalEstimate'] == true,
      retrievalPath: json['retrievalPath'] as String?,
      vectorFallbackReason: json['vectorFallbackReason'] as String?,
      cacheHits: (json['cacheHits'] as num?)?.toInt() ?? 0,
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      usedTokens: (budgetMap['usedTokens'] as num?)?.toInt() ?? 0,
      totalBudgetTokens: (budgetMap['totalBudgetTokens'] as num?)?.toInt() ?? 0,
      borrowedTokens: (budgetMap['borrowedTokens'] as num?)?.toInt() ?? 0,
      bucketUsed: bucketUsed,
      traces: traces,
      sourceErrors: sourceErrors,
      toolReadbacks: toolReadbacks,
    );
  }

  final String snapshotVersion;
  final String authFingerprint;
  final bool isTemporarySession;
  final bool personalizationEnabled;
  final bool isOrdinaryQa;
  final bool isSelfInfoQuery;
  final bool isPureChitChat;
  final bool explicitRecallCue;
  final bool snapshotReused;
  final bool isLocalEstimate;
  final String? retrievalPath;
  final String? vectorFallbackReason;
  final int cacheHits;
  final int durationMs;
  final int usedTokens;
  final int totalBudgetTokens;
  final int borrowedTokens;
  final Map<ContextBudgetBucket, int> bucketUsed;
  final List<DebugTraceViewData> traces;
  final Map<ContextSourceKind, String> sourceErrors;
  final List<_ToolReadbackView> toolReadbacks;

  List<DebugTraceViewData> get recentConversationTraces => traces
      .where(
        (t) =>
            t.sourceKind == ContextSourceKind.recentConversations ||
            t.sourceKind == ContextSourceKind.crossConversationHistory,
      )
      .toList(growable: false);
}

class _ToolReadbackView {
  const _ToolReadbackView({
    required this.toolName,
    required this.estimatedTokens,
    required this.isError,
    this.sourceRef,
  });

  factory _ToolReadbackView.fromJson(Map<String, dynamic> json) =>
      _ToolReadbackView(
        toolName: (json['toolName'] as String?) ?? '',
        estimatedTokens: (json['estimatedTokens'] as num?)?.toInt() ?? 0,
        isError: json['isError'] == true,
        sourceRef: json['sourceRef'] as String?,
      );

  final String toolName;
  final int estimatedTokens;
  final bool isError;
  final String? sourceRef;
}

/// 标签页 2：本轮实际发送历史切换、逐请求个性化装配诊断、记忆 ID 排查与模块前缀指纹。
class DispatchedRequestsTab extends StatefulWidget {
  const DispatchedRequestsTab({required this.history, super.key});

  final List<DispatchedRequestMetadataView> history;

  @override
  State<DispatchedRequestsTab> createState() => _DispatchedRequestsTabState();
}

class _DispatchedRequestsTabState extends State<DispatchedRequestsTab> {
  int _selectedIndex = 0;
  ContextTraceStatus? _statusFilter;
  late final TextEditingController _memoryLookupController;
  String _memoryLookupQuery = '';

  @override
  void initState() {
    super.initState();
    _memoryLookupController = TextEditingController();
  }

  @override
  void dispose() {
    _memoryLookupController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    if (widget.history.isEmpty) {
      return const DebugMutedCard(text: '尚无已发送请求记录。发送消息后可按请求与快照版本排查实际装配明细。');
    }
    final index = _selectedIndex.clamp(0, widget.history.length - 1);
    final current = widget.history[index];
    final parsed = current.personalization != null
        ? _ParsedPersonalizationView.fromJson(current.personalization!)
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.history.length > 1) ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < widget.history.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: _requestPill(
                      qy: qy,
                      index: i,
                      selected: i == index,
                      item: widget.history[i],
                      total: widget.history.length,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        const QiaoyueSectionHeader(title: '发包概览'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            DebugKeyValueRow(label: '协议', value: current.protocol.name),
            DebugKeyValueRow(label: '模型', value: current.modelId),
            DebugKeyValueRow(
              label: '会话属性',
              value: current.isTemporarySession ? '临时会话（未落盘）' : '常规会话',
            ),
            if (current.attemptNumber != null)
              DebugKeyValueRow(
                label: '尝试序号',
                value: current.attemptNumber! > 1
                    ? '第 ${current.attemptNumber} 次（重试）'
                    : '第 1 次',
                pill: current.attemptNumber! > 1
                    ? const QiaoyueStatusPill(
                        label: '重试',
                        tone: QiaoyuePillTone.warning,
                        showDot: false,
                      )
                    : null,
              ),
            if (current.isSteerRebuilt)
              const DebugKeyValueRow(
                label: '插话重检',
                value: 'Steer 话题切换后重检',
                pill: QiaoyueStatusPill(
                  label: '插话重检',
                  tone: QiaoyuePillTone.progress,
                  showDot: false,
                ),
              ),
            DebugKeyValueRow(
              label: '快照版本',
              value: current.effectiveSnapshotVersion ?? '未记录',
              pill: parsed?.snapshotReused == true
                  ? const QiaoyueStatusPill(
                      label: '快照复用',
                      tone: QiaoyuePillTone.progress,
                      showDot: false,
                    )
                  : null,
            ),
            if (current.rawPayloadSha256 != null)
              DebugKeyValueRow(
                label: '原始载荷摘要',
                value: current.rawPayloadSha256!.length > 12
                    ? current.rawPayloadSha256!.substring(0, 12)
                    : current.rawPayloadSha256!,
              ),
          ],
        ),
        const SizedBox(height: 16),
        const QiaoyueSectionHeader(title: '本轮个性化诊断'),
        const SizedBox(height: 8),
        if (parsed == null)
          const DebugMutedCard(text: '该历史请求未记录个性化诊断')
        else
          _buildPersonalizationSection(qy: qy, parsed: parsed),
        const SizedBox(height: 16),
        QiaoyueSectionHeader(title: '模块顺序与前缀哈希（${current.modules.length}）'),
        const SizedBox(height: 8),
        if (current.modules.isEmpty)
          const DebugMutedCard(text: '该请求未记录协议模块明细')
        else
          QiaoyueGroupedCard(
            children: [
              for (var i = 0; i < current.modules.length; i++)
                _ModuleHashRow(
                  index: i,
                  module: current.modules[i],
                  isFirstChanged: current.prefixDiff?.firstChangedIndex == i,
                ),
            ],
          ),
        if (current.prefixDiff != null) ...[
          const SizedBox(height: 10),
          Text(
            '相较上次请求：${current.prefixDiff!.summary}',
            style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
          ),
        ],
      ],
    );
  }

  Widget _requestPill({
    required QiaoyueColors qy,
    required int index,
    required bool selected,
    required DispatchedRequestMetadataView item,
    required int total,
  }) {
    final seq = total - index;
    final tags = <String>[
      index == 0 ? '最新 #$seq' : '#$seq',
      if (item.attemptNumber != null && item.attemptNumber! > 1)
        '重试${item.attemptNumber}',
      if (item.isSteerRebuilt) '插话',
      if (item.personalization?['snapshotReused'] == true) '复用',
    ];
    return InkWell(
      key: ValueKey('dispatched-req-${item.requestId}'),
      borderRadius: BorderRadius.circular(10),
      onTap: () => setState(() {
        _selectedIndex = index;
        _statusFilter = null;
      }),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? qy.ink : qy.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: selected ? qy.ink : qy.line),
        ),
        child: Text(
          tags.join(' · '),
          style: TextStyle(
            fontSize: 12,
            height: 16 / 12,
            fontWeight: FontWeight.w600,
            color: selected ? qy.onInkBtn : qy.ink2,
          ),
        ),
      ),
    );
  }

  Widget _buildPersonalizationSection({
    required QiaoyueColors qy,
    required _ParsedPersonalizationView parsed,
  }) {
    final statusCounts = <ContextTraceStatus, int>{};
    for (final trace in parsed.traces) {
      statusCounts[trace.status] = (statusCounts[trace.status] ?? 0) + 1;
    }
    final filteredTraces = _statusFilter == null
        ? parsed.traces
        : parsed.traces
              .where((t) => t.status == _statusFilter)
              .toList(growable: false);
    final recentTraces = parsed.recentConversationTraces;
    final hasHistoryOrReadbacks =
        recentTraces.isNotEmpty || parsed.toolReadbacks.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QiaoyueGroupedCard(
          children: [
            DebugKeyValueRow(
              label: '个性化状态',
              value: parsed.isTemporarySession
                  ? '临时会话（不读不写）'
                  : parsed.personalizationEnabled
                  ? '已启用'
                  : '已停用',
              pill: QiaoyueStatusPill(
                label: parsed.isTemporarySession
                    ? '临时'
                    : parsed.personalizationEnabled
                    ? '生效'
                    : '关闭',
                tone: parsed.isTemporarySession
                    ? QiaoyuePillTone.warning
                    : parsed.personalizationEnabled
                    ? QiaoyuePillTone.ready
                    : QiaoyuePillTone.neutral,
              ),
            ),
            DebugKeyValueRow(
              label: '动态预算',
              value:
                  '${parsed.usedTokens} / ${parsed.totalBudgetTokens} token'
                  '${parsed.borrowedTokens > 0 ? '（借用 ${parsed.borrowedTokens}）' : ''}',
            ),
            if (parsed.retrievalPath != null)
              DebugKeyValueRow(
                label: '检索路径',
                value: formatRetrievalPath(parsed.retrievalPath!),
              ),
            if (parsed.vectorFallbackReason != null)
              DebugKeyValueRow(
                label: '向量状态',
                value: formatVectorFallbackReason(parsed.vectorFallbackReason!),
                danger:
                    parsed.vectorFallbackReason != 'none' &&
                    parsed.vectorFallbackReason != 'previewLocalOnly' &&
                    parsed.vectorFallbackReason != 'disabledBySetting',
              ),
            DebugKeyValueRow(
              label: '缓存命中与耗时',
              value: '${parsed.cacheHits} 项 · ${parsed.durationMs} ms',
            ),
            for (final bucket in ContextBudgetBucket.values)
              if ((parsed.bucketUsed[bucket] ?? 0) > 0)
                DebugKeyValueRow(
                  label: bucket.label,
                  value: '≈ ${parsed.bucketUsed[bucket]} token',
                ),
          ],
        ),
        const SizedBox(height: 10),
        DebugQueryFlagsCard(
          isOrdinaryQa: parsed.isOrdinaryQa,
          isSelfInfoQuery: parsed.isSelfInfoQuery,
          isPureChitChat: parsed.isPureChitChat,
          explicitRecallCue: parsed.explicitRecallCue,
        ),
        if (hasHistoryOrReadbacks) ...[
          const SizedBox(height: 14),
          const QiaoyueSectionHeader(title: '近期会话与工具回读'),
          const SizedBox(height: 8),
          _buildRecallAndReadbackCard(
            qy: qy,
            recentTraces: recentTraces,
            toolReadbacks: parsed.toolReadbacks,
          ),
        ],
        const SizedBox(height: 14),
        const QiaoyueSectionHeader(title: '授权记忆 ID 排查'),
        const SizedBox(height: 8),
        _buildMemoryIdLookupCard(qy: qy, parsed: parsed),
        if (parsed.sourceErrors.isNotEmpty) ...[
          const SizedBox(height: 14),
          const QiaoyueSectionHeader(title: '降级与超时'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              for (final entry in parsed.sourceErrors.entries)
                DebugKeyValueRow(
                  label: entry.key.label,
                  value: entry.value,
                  danger: true,
                ),
            ],
          ),
        ],
        const SizedBox(height: 14),
        QiaoyueSectionHeader(title: '决策轨迹（${parsed.traces.length}）'),
        const SizedBox(height: 8),
        if (statusCounts.isNotEmpty) ...[
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _statusFilterChip(
                qy: qy,
                status: null,
                label: '全部 (${parsed.traces.length})',
              ),
              for (final status in ContextTraceStatus.values)
                if (statusCounts.containsKey(status))
                  _statusFilterChip(
                    qy: qy,
                    status: status,
                    label:
                        '${traceStatusMeta(status).label} (${statusCounts[status]})',
                  ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        if (filteredTraces.isEmpty)
          const DebugMutedCard(text: '当前筛选下无决策轨迹记录。')
        else
          QiaoyueGroupedCard(
            children: [
              for (final trace in filteredTraces) DebugTraceRow(trace: trace),
            ],
          ),
        if (parsed.authFingerprint.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            '授权指纹 ${parsed.authFingerprint}',
            style: QiaoyueTypography.mono(
              fontSize: 11.5,
              height: 17,
              color: qy.ink2,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildRecallAndReadbackCard({
    required QiaoyueColors qy,
    required List<DebugTraceViewData> recentTraces,
    required List<_ToolReadbackView> toolReadbacks,
  }) {
    var overviewCount = 0;
    var overviewTokens = 0;
    var verbatimCount = 0;
    var verbatimTokens = 0;
    var mixedCount = 0;
    var mixedTokens = 0;
    for (final trace in recentTraces) {
      final seg = trace.digestSegment;
      if (seg == 'overview') {
        overviewCount++;
        overviewTokens += trace.estimatedTokens;
      } else if (seg == 'verbatim') {
        verbatimCount++;
        verbatimTokens += trace.estimatedTokens;
      } else if (seg == 'mixed') {
        mixedCount++;
        mixedTokens += trace.estimatedTokens;
      }
    }
    final readbackTokens = toolReadbacks.fold<int>(
      0,
      (sum, item) => sum + item.estimatedTokens,
    );

    return QiaoyueGroupedCard(
      children: [
        if (overviewCount > 0)
          DebugKeyValueRow(
            label: '近期会话概览',
            value: '$overviewCount 项 · ≈ $overviewTokens token',
          ),
        if (verbatimCount > 0)
          DebugKeyValueRow(
            label: '补充原话',
            value: '$verbatimCount 项 · ≈ $verbatimTokens token',
          ),
        if (mixedCount > 0)
          DebugKeyValueRow(
            label: '概览+补充',
            value: '$mixedCount 项 · ≈ $mixedTokens token',
          ),
        if (toolReadbacks.isNotEmpty)
          DebugKeyValueRow(
            label: '工具回读',
            value: '${toolReadbacks.length} 次 · ≈ $readbackTokens token',
          ),
        for (final rb in toolReadbacks)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: QiaoyueIcon(
                    rb.isError ? QiaoyueIcons.error : QiaoyueIcons.history,
                    size: 14,
                    color: rb.isError ? qy.err : qy.accent,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        formatRecallToolLabel(rb.toolName),
                        style: TextStyle(
                          fontSize: 13,
                          height: 18 / 13,
                          fontWeight: FontWeight.w500,
                          color: qy.ink,
                        ),
                      ),
                      if (rb.sourceRef != null && rb.sourceRef!.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          '来源：${rb.sourceRef}',
                          style: QiaoyueTypography.mono(
                            fontSize: 11,
                            height: 15,
                            color: qy.ink2,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Wrap(
                  spacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (rb.isError)
                      const QiaoyueStatusPill(
                        label: '失败',
                        tone: QiaoyuePillTone.warning,
                        showDot: false,
                      ),
                    Text(
                      '≈ ${rb.estimatedTokens} t',
                      style: QiaoyueTypography.mono(
                        fontSize: 11.5,
                        height: 16,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildMemoryIdLookupCard({
    required QiaoyueColors qy,
    required _ParsedPersonalizationView parsed,
  }) {
    final normalized = _normalizeMemoryLookupId(_memoryLookupQuery);
    final matches = normalized.isEmpty
        ? const <DebugTraceViewData>[]
        : parsed.traces
              .where((t) => t.matchesMemoryId(normalized))
              .toList(growable: false);

    return QiaoyueGroupedCard(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: TextField(
            key: const ValueKey('debug-memory-id-lookup'),
            controller: _memoryLookupController,
            onChanged: (value) => setState(() => _memoryLookupQuery = value),
            style: TextStyle(fontSize: 13, height: 18 / 13, color: qy.ink),
            decoration: InputDecoration(
              isDense: true,
              hintText: '输入已授权记忆 ID 排查原因',
              hintStyle: TextStyle(fontSize: 12.5, color: qy.ink2),
              prefixIcon: Padding(
                padding: const EdgeInsets.only(left: 10, right: 6),
                child: QiaoyueIcon(
                  QiaoyueIcons.search,
                  size: 15,
                  color: qy.ink2,
                ),
              ),
              prefixIconConstraints: const BoxConstraints(
                minWidth: 32,
                minHeight: 32,
              ),
              suffixIcon: _memoryLookupQuery.isEmpty
                  ? null
                  : IconButton(
                      tooltip: '清空',
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        _memoryLookupController.clear();
                        setState(() => _memoryLookupQuery = '');
                      },
                      icon: QiaoyueIcon(
                        QiaoyueIcons.close,
                        size: 14,
                        color: qy.ink2,
                      ),
                    ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 9,
              ),
              filled: true,
              fillColor: qy.bg,
              enabledBorder: OutlineInputBorder(
                borderRadius: AppRadius.innerAll,
                borderSide: BorderSide(color: qy.line),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: AppRadius.innerAll,
                borderSide: BorderSide(color: qy.ink),
              ),
            ),
          ),
        ),
        if (normalized.isNotEmpty)
          if (matches.isNotEmpty)
            for (final item in matches) DebugTraceRow(trace: item)
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
              child: Text(
                _missingMemoryPolicyReason(parsed, normalized),
                style: TextStyle(
                  fontSize: 12.5,
                  height: 18 / 12.5,
                  color: qy.ink2,
                ),
              ),
            ),
      ],
    );
  }

  /// 未在已授权轨迹中出现时，仅返回脱敏策略原因，绝不查询或泄露未授权条目正文/向量/密钥。
  static String _missingMemoryPolicyReason(
    _ParsedPersonalizationView parsed,
    String memoryId,
  ) {
    if (parsed.isTemporarySession) {
      return '记忆 #$memoryId 未在已授权候选轨迹中出现：当前为临时会话，已禁用记忆读取。';
    }
    if (!parsed.personalizationEnabled) {
      return '记忆 #$memoryId 未在已授权候选轨迹中出现：当前已暂停个性化。';
    }
    for (final trace in parsed.traces) {
      if (trace.id == 'source:longTermMemory' &&
          (trace.status == ContextTraceStatus.disabled ||
              trace.status == ContextTraceStatus.notSearched)) {
        return '记忆 #$memoryId 未在已授权候选轨迹中出现（${traceStatusMeta(trace.status).label}：${trace.reason}）。';
      }
    }
    final hasUnauthorizedPolicy = parsed.traces.any(
      (t) =>
          t.id == 'policy:memory:unauthorized' ||
          t.id == 'policy:memory:userProfile',
    );
    if (hasUnauthorizedPolicy) {
      return '记忆 #$memoryId 未在已授权候选轨迹中出现：可能受当前作用域或个人资料策略限制，或未命中本轮检索。';
    }
    return '记忆 #$memoryId 未在已授权候选轨迹中出现：可能未命中本轮检索、已停用/过期或不在当前授权范围内。';
  }

  static String _normalizeMemoryLookupId(String raw) {
    var trimmed = raw.trim();
    if (trimmed.startsWith('#')) {
      trimmed = trimmed.substring(1).trim();
    }
    if (trimmed.startsWith('memory:')) {
      trimmed = trimmed.substring('memory:'.length).trim();
    }
    return trimmed;
  }

  Widget _statusFilterChip({
    required QiaoyueColors qy,
    required ContextTraceStatus? status,
    required String label,
  }) {
    final selected = _statusFilter == status;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => setState(() => _statusFilter = selected ? null : status),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? qy.ink : qy.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: selected ? qy.ink : qy.line),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            height: 15 / 11.5,
            fontWeight: FontWeight.w600,
            color: selected ? qy.onInkBtn : qy.ink2,
          ),
        ),
      ),
    );
  }
}

class _ModuleHashRow extends StatelessWidget {
  const _ModuleHashRow({
    required this.index,
    required this.module,
    required this.isFirstChanged,
  });

  final int index;
  final RequestModuleHash module;
  final bool isFirstChanged;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      color: isFirstChanged ? qy.halo.withValues(alpha: 0.45) : null,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${index + 1}. ${module.name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    fontWeight: isFirstChanged
                        ? FontWeight.w600
                        : FontWeight.w500,
                    color: qy.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'sha256:${module.sha256.length > 10 ? module.sha256.substring(0, 10) : module.sha256}'
                  '${isFirstChanged ? ' · 首个变化模块' : ''}',
                  style: QiaoyueTypography.mono(
                    fontSize: 11,
                    height: 15,
                    color: isFirstChanged ? qy.accent : qy.ink2,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '≈ ${module.estimatedTokens} t',
            style: QiaoyueTypography.mono(
              fontSize: 11.5,
              height: 16,
              color: qy.ink2,
            ),
          ),
        ],
      ),
    );
  }
}

/// 标签页 3：10 类本地预算估算 vs 服务端真实 Usage 与前缀缓存对比。
class BudgetAndCacheTab extends StatelessWidget {
  const BudgetAndCacheTab({required this.latest, super.key});

  final DispatchedRequestMetadataView? latest;

  @override
  Widget build(BuildContext context) {
    if (latest == null) {
      return const DebugMutedCard(
        text: '尚无已发送请求的预算与缓存对比数据。发送消息后将并列展示本地 10 类估算与服务端真实 usage。',
      );
    }
    final usage = latest!.usage;
    final hitRate = latest!.cacheHitRate;
    final hitText = hitRate == null
        ? '未知'
        : '${(hitRate * 100).toStringAsFixed(1)}%';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueSectionHeader(title: '服务端真实 Usage（与本地估算分离）'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            DebugKeyValueRow(
              label: '输入 Token（服务端）',
              value: usage?.promptTokens?.toString() ?? '未知',
            ),
            DebugKeyValueRow(
              label: '输出 Token（服务端）',
              value: usage?.outputTokens?.toString() ?? '未知',
            ),
            DebugKeyValueRow(
              label: '缓存读取 Token',
              value: usage?.cacheReadTokens?.toString() ?? '未知',
            ),
            DebugKeyValueRow(
              label: '缓存命中率',
              value: hitText,
              pill: hitRate == null
                  ? const QiaoyueStatusPill(
                      label: '未知',
                      tone: QiaoyuePillTone.neutral,
                      showDot: false,
                    )
                  : QiaoyueStatusPill(
                      label: hitRate >= 0.5 ? '高命中' : '部分命中',
                      tone: hitRate >= 0.5
                          ? QiaoyuePillTone.ready
                          : QiaoyuePillTone.warning,
                      showDot: false,
                    ),
            ),
            if (latest!.prefixDiff != null)
              DebugKeyValueRow(
                label: '前缀变化定位',
                value: latest!.prefixDiff!.summary,
                danger: !latest!.prefixDiff!.isPrefixStable,
              ),
          ],
        ),
        const SizedBox(height: 16),
        const QiaoyueSectionHeader(title: '本地 10 类上下文分项估算'),
        const SizedBox(height: 8),
        BreakdownCard(breakdown: latest!.breakdown),
      ],
    );
  }
}

/// 标签页 4：显式开启的单次正文调试（默认关闭、纯内存、5 条 / 2 MiB 硬上限、5 类钩子自动清空）。
class BodyInspectionTab extends ConsumerWidget {
  const BodyInspectionTab({required this.conversationId, super.key});

  final String conversationId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final store = ref.watch(requestDebugStoreProvider);
    final payloads = store.payloadsFor(conversationId);
    final usedKb = (store.globalPayloadBytes / 1024).toStringAsFixed(1);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QiaoyueGroupedCard(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '开启单次正文调试',
                          style: TextStyle(
                            fontSize: 14,
                            height: 20 / 14,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '默认关闭且不落盘；仅保留开启后的脱敏请求正文（单会话最多 5 条、全局 ≤ 2 MiB），关闭/切会话/退后台自动清空。',
                          style: TextStyle(
                            fontSize: 12,
                            height: 17 / 12,
                            color: qy.ink2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  AppElasticSwitch(
                    value: store.bodyCaptureEnabled,
                    onChanged: (enabled) => ref
                        .read(requestDebugStoreProvider.notifier)
                        .setBodyCaptureEnabled(enabled),
                  ),
                ],
              ),
            ),
            if (store.bodyCaptureEnabled)
              DebugKeyValueRow(
                label: '当前内存占用',
                value:
                    '${payloads.length} / ${RequestDebugStore.maxPayloadsPerConversation} 条 · $usedKb KiB / 2048 KiB',
              ),
          ],
        ),
        const SizedBox(height: 14),
        if (!store.bodyCaptureEnabled)
          const DebugMutedCard(text: '正文调试已关闭，当前内存中未留存任何请求正文（应用重启后亦保持默认关闭不落盘）。')
        else if (payloads.isEmpty)
          const DebugMutedCard(text: '正文调试已开启。请发送一条新消息，本页将展示脱敏后的请求头与请求正文。')
        else ...[
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => ref
                  .read(requestDebugStoreProvider.notifier)
                  .clearAllPayloads(),
              child: const Text('立即清空正文缓存'),
            ),
          ),
          for (final rec in payloads)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _RedactedPayloadCard(
                key: ValueKey('debug-payload-card-${rec.requestId}'),
                record: rec,
              ),
            ),
        ],
      ],
    );
  }
}

class _RedactedPayloadCard extends ConsumerStatefulWidget {
  const _RedactedPayloadCard({required this.record, super.key});

  final RedactedRequestPayloadRecord record;

  @override
  ConsumerState<_RedactedPayloadCard> createState() =>
      _RedactedPayloadCardState();
}

class _RedactedPayloadCardState extends ConsumerState<_RedactedPayloadCard> {
  late String _prettyJson;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _prettyJson = widget.record.prettyJson();
  }

  @override
  void didUpdateWidget(covariant _RedactedPayloadCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.record, widget.record)) {
      _prettyJson = widget.record.prettyJson();
    }
  }

  Future<void> _exportJson() async {
    if (_exporting) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final setupApi = ref.read(executionSetupApiProvider);
    final fileName = widget.record.exportFileName();
    final content = _prettyJson;
    setState(() => _exporting = true);
    try {
      final storage = await ref.read(conversationExportStorageProvider.future);
      final saved = await storage.save(
        fileName: fileName,
        mimeType: 'application/json',
        content: content,
      );
      if (messenger == null || !messenger.mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(content: Text('已导出 JSON：${saved.displayPath}')),
        );
    } on Failure catch (error) {
      if (messenger == null || !messenger.mounted) return;
      final needsSettings =
          error is ExecutionFailure &&
          error.code == ExecutionFailureCode.permissionRequired;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error.userMessage),
            action: needsSettings
                ? SnackBarAction(
                    label: '前往设置',
                    onPressed: () async {
                      try {
                        await setupApi.openPermissionSettings(
                          PermissionScreen.appSettings,
                        );
                      } on PlatformException {
                        if (!messenger.mounted) return;
                        messenger
                          ..hideCurrentSnackBar()
                          ..showSnackBar(
                            buildAppSnackBar(
                              content: const Text('无法打开系统设置，请手动前往应用权限中开启'),
                            ),
                          );
                      }
                    },
                  )
                : null,
          ),
        );
    } catch (error, st) {
      // 仅记录异常类型，不输出请求正文内容或路径细节。
      AppLogger.error('导出脱敏请求正文失败 (${error.runtimeType})', null, st);
      if (messenger == null || !messenger.mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(content: const Text('导出 JSON 失败，请稍后重试')),
        );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final record = widget.record;
    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.panelAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${record.protocol.name} · ${record.modelId} (${(record.estimatedBytes / 1024).toStringAsFixed(1)} KiB)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 16,
                      color: qy.ink,
                    ),
                  ),
                ),
                IconButton(
                  key: ValueKey('export-debug-payload-${record.requestId}'),
                  tooltip: '导出为 JSON',
                  visualDensity: VisualDensity.compact,
                  onPressed: _exporting ? null : _exportJson,
                  icon: _exporting
                      ? AppLoadingIndicator.small(
                          size: 14,
                          color: qy.ink2,
                          semanticsLabel: '正在导出',
                        )
                      : QiaoyueIcon(
                          QiaoyueIcons.exportOut,
                          size: 14,
                          color: qy.ink2,
                        ),
                ),
                IconButton(
                  key: ValueKey('copy-debug-payload-${record.requestId}'),
                  tooltip: '复制脱敏正文',
                  visualDensity: VisualDensity.compact,
                  icon: QiaoyueIcon(
                    QiaoyueIcons.copy,
                    size: 14,
                    color: qy.ink2,
                  ),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: _prettyJson));
                    ScaffoldMessenger.maybeOf(context)
                      ?..hideCurrentSnackBar()
                      ..showSnackBar(
                        buildAppSnackBar(content: const Text('已复制脱敏请求正文')),
                      );
                  },
                ),
              ],
            ),
          ),
          const QiaoyueDashedDivider(),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(10),
              child: SelectableText(
                _prettyJson,
                style: QiaoyueTypography.mono(
                  fontSize: 11,
                  height: 16,
                  color: qy.ink2,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 调试页共用键值行（320dp 2x 字号不溢出）。
class DebugKeyValueRow extends StatelessWidget {
  const DebugKeyValueRow({
    required this.label,
    required this.value,
    this.pill,
    this.danger = false,
    super.key,
  });

  final String label;
  final String value;
  final Widget? pill;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 2,
            child: Text(
              label,
              style: TextStyle(fontSize: 13, height: 18 / 13, color: qy.ink2),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 3,
            child: Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              runSpacing: 4,
              children: [
                Text(
                  value,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    fontWeight: FontWeight.w500,
                    color: danger ? qy.err : qy.ink,
                    fontFeatures: QiaoyueTypography.tabularFeatures,
                  ),
                ),
                ?pill,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 调试页共用浅灰说明卡。
class DebugMutedCard extends StatelessWidget {
  const DebugMutedCard({required this.text, super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: qy.line),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 13, height: 19 / 13, color: qy.ink2),
      ),
    );
  }
}
