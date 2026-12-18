import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/memory_consolidation.dart';
import '../../../data/models/model_cost.dart';
import '../../../data/models/model_request_record.dart';
import '../../../data/repositories/memory_consolidation_repository.dart';
import '../../../data/repositories/model_request_repository.dart';
import '../../memory/dreaming/dreaming_scheduler.dart';
import '../../memory/memory_consolidation_records_sheet.dart';
import 'awareness/context_awareness_models.dart';
import 'awareness/context_orchestrator.dart';

/// 打开巧月「上下文调试」面板，展示最近一次请求的脱敏上下文装配来源、预算分桶、裁剪原因与整理统计。
Future<void> showContextDebugSheet(
  BuildContext context, {
  required String conversationId,
}) => showAppOptionSheet<void>(
  context: context,
  backgroundColor: Colors.transparent,
  builder: (_) => AppSheet(
    title: '上下文调试',
    subtitle: '仅展示来源摘要、版本与预算占用，不含凭据或原始敏感正文',
    child: ListView(
      padding: const EdgeInsets.fromLTRB(0, AppSpacing.xs, 0, AppSpacing.xl),
      children: [ContextDebugPanel(conversationId: conversationId)],
    ),
  ),
);

/// 上下文装配诊断视图（供底部面板或独立容器复用）。
class ContextDebugPanel extends ConsumerWidget {
  const ContextDebugPanel({required this.conversationId, super.key});

  final String conversationId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final live = ref.watch(
      contextDiagnosticsStoreProvider.select((m) => m[conversationId]),
    );
    final requests =
        ref.watch(conversationRequestsProvider(conversationId)).value ??
        const <ModelRequestRecord>[];
    final persistedMeta = _latestPersistedMetadata(requests);
    final statsAsync = ref.watch(memoryConsolidationStatsProvider);
    final dreamingRunning = ref.watch(isDreamingRunningProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (live != null) ...[
          _LiveDiagnosticsSection(diagnostics: live),
        ] else if (persistedMeta != null) ...[
          _PersistedMetadataSection(metadata: persistedMeta),
        ] else ...[
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: qy.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: qy.line),
            ),
            child: Text(
              '本会话尚无个性化上下文装配记录。发送一条消息后可在此查看本轮命中来源与预算占比。',
              style: TextStyle(
                fontSize: 13.5,
                height: 20 / 13.5,
                color: qy.ink2,
              ),
            ),
          ),
        ],
        const SizedBox(height: 18),
        const QiaoyueSectionHeader(title: '自动记忆整理'),
        const SizedBox(height: 8),
        statsAsync.when(
          loading: () => _MutedCard(text: '正在读取整理统计…'),
          error: (_, _) => _MutedCard(text: '暂时无法读取整理统计'),
          data: (stats) => _DreamingStatsCard(
            stats: stats,
            isRunning: dreamingRunning,
            onOpenRecords: () => showMemoryConsolidationRecordsSheet(
              context,
              conversationId: conversationId,
            ),
          ),
        ),
      ],
    );
  }

  static Map<String, dynamic>? _latestPersistedMetadata(
    List<ModelRequestRecord> records,
  ) {
    for (final record in records) {
      final raw = record.contextSnapshot['personalization'];
      if (raw is Map<String, dynamic>) return raw;
      if (raw is Map) return Map<String, dynamic>.from(raw);
    }
    return null;
  }
}

class _LiveDiagnosticsSection extends StatelessWidget {
  const _LiveDiagnosticsSection({required this.diagnostics});

  final ContextAssemblyDiagnostics diagnostics;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final budget = diagnostics.budget;
    final selected = diagnostics.selectedTraces;
    final skipped = diagnostics.skippedTraces;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueSectionHeader(title: '本轮装配概览'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            _KeyValueRow(
              label: '状态',
              value: diagnostics.isTemporarySession
                  ? '临时会话（不读不写）'
                  : diagnostics.personalizationEnabled
                  ? '已启用个性化'
                  : '已停用个性化',
              pill: QiaoyueStatusPill(
                label: diagnostics.isTemporarySession
                    ? '临时'
                    : diagnostics.personalizationEnabled
                    ? '生效'
                    : '关闭',
                tone: diagnostics.isTemporarySession
                    ? QiaoyuePillTone.warning
                    : diagnostics.personalizationEnabled
                    ? QiaoyuePillTone.ready
                    : QiaoyuePillTone.neutral,
              ),
            ),
            _KeyValueRow(
              label: '动态预算使用',
              value:
                  '${budget.usedTokens} / ${budget.totalBudgetTokens} token'
                  '${budget.borrowedTokens > 0 ? '（跨桶借用 ${budget.borrowedTokens}）' : ''}',
            ),
            _KeyValueRow(
              label: '窗口 / 剩余空间',
              value:
                  '${budget.effectiveInputWindow} / ${budget.availableRemainingTokens} token',
            ),
            _KeyValueRow(
              label: '快照版本与耗时',
              value:
                  '${diagnostics.snapshotVersion} · ${diagnostics.durationMs} ms',
            ),
            if (diagnostics.isOrdinaryQa || diagnostics.explicitRecallCue)
              _KeyValueRow(
                label: '意图判定',
                value: diagnostics.explicitRecallCue
                    ? '显式回忆线索（放宽相关记忆与历史召回）'
                    : '普通问答（跳过无关历史与长期记忆）',
              ),
          ],
        ),
        if (budget.bucketBudgets.isNotEmpty) ...[
          const SizedBox(height: 16),
          const QiaoyueSectionHeader(title: '预算分桶'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              for (final bucket in ContextBudgetBucket.values)
                _KeyValueRow(
                  label: bucket.label,
                  value:
                      '${budget.bucketUsed[bucket] ?? 0} / ${budget.bucketBudgets[bucket] ?? 0} token',
                ),
            ],
          ),
        ],
        if (diagnostics.sourceErrors.isNotEmpty) ...[
          const SizedBox(height: 16),
          const QiaoyueSectionHeader(title: '降级与超时'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              for (final entry in diagnostics.sourceErrors.entries)
                _KeyValueRow(
                  label: entry.key.label,
                  value: entry.value,
                  danger: true,
                ),
            ],
          ),
        ],
        const SizedBox(height: 16),
        QiaoyueSectionHeader(title: '已注入来源（${selected.length}）'),
        const SizedBox(height: 8),
        if (selected.isEmpty)
          const _MutedCard(text: '本轮未注入额外动态上下文片段。')
        else
          QiaoyueGroupedCard(
            children: [for (final item in selected) _TraceRow(item: item)],
          ),
        if (skipped.isNotEmpty) ...[
          const SizedBox(height: 16),
          QiaoyueSectionHeader(title: '未入选或被裁减（${skipped.length}）'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [for (final item in skipped) _TraceRow(item: item)],
          ),
        ],
        const SizedBox(height: 6),
        Text(
          '授权指纹 ${diagnostics.authorizationFingerprint}',
          style: QiaoyueTypography.mono(
            fontSize: 11.5,
            height: 17,
            color: qy.ink2,
          ),
        ),
      ],
    );
  }
}

class _PersistedMetadataSection extends StatelessWidget {
  const _PersistedMetadataSection({required this.metadata});

  final Map<String, dynamic> metadata;

  @override
  Widget build(BuildContext context) {
    final version = metadata['snapshotVersion'] as String? ?? '—';
    final budgetMap = metadata['budget'] is Map
        ? Map<String, dynamic>.from(metadata['budget'] as Map)
        : const <String, dynamic>{};
    final used = (budgetMap['usedTokens'] as num?)?.toInt() ?? 0;
    final budget = (budgetMap['totalBudgetTokens'] as num?)?.toInt() ?? 0;
    final selectedCount = (metadata['selectedCount'] as num?)?.toInt() ?? 0;
    final skippedCount = (metadata['skippedCount'] as num?)?.toInt() ?? 0;
    final durationMs = (metadata['durationMs'] as num?)?.toInt() ?? 0;
    final isTemp = metadata['isTemporarySession'] as bool? ?? false;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueSectionHeader(title: '最近持久化的装配记录'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            _KeyValueRow(label: '快照版本', value: version),
            _KeyValueRow(label: '会话隔离', value: isTemp ? '临时会话' : '常规会话'),
            _KeyValueRow(label: '预算占用', value: '$used / $budget token'),
            _KeyValueRow(
              label: '候选结果',
              value: '注入 $selectedCount 项 · 略过 $skippedCount 项',
            ),
            _KeyValueRow(label: '装配耗时', value: '$durationMs ms'),
          ],
        ),
      ],
    );
  }
}

class _DreamingStatsCard extends StatelessWidget {
  const _DreamingStatsCard({
    required this.stats,
    required this.isRunning,
    required this.onOpenRecords,
  });

  final MemoryConsolidationStats stats;
  final bool isRunning;
  final VoidCallback onOpenRecords;

  @override
  Widget build(BuildContext context) {
    final active = isRunning || stats.activeJobs > 0;
    return QiaoyueGroupedCard(
      children: [
        if (active)
          _KeyValueRow(
            label: '当前状态',
            value: stats.queuedJobs > 0
                ? '整理中 · 排队 ${stats.queuedJobs}'
                : '正在整理…',
            pill: const QiaoyueStatusPill(
              label: '整理中',
              tone: QiaoyuePillTone.progress,
            ),
          ),
        _KeyValueRow(
          label: '整理任务',
          value:
              '完成 ${stats.completedJobs} · 失败 ${stats.failedJobs} · 待审 ${stats.pendingCandidateOps} 条',
        ),
        _KeyValueRow(
          label: '今日消耗',
          value:
              '${stats.todayPromptTokens + stats.todayOutputTokens} token · 约 ${formatUsdCost(stats.todayEstimatedCostUsd)}',
        ),
        _KeyValueRow(
          label: '累计参考费用',
          value: formatUsdCost(stats.totalEstimatedCostUsd),
        ),
        if (stats.averageLatencyMs != null)
          _KeyValueRow(label: '平均耗时', value: '${stats.averageLatencyMs} ms'),
        QiaoyueSettingsRow(
          key: const ValueKey('context-debug-consolidation-records'),
          icon: QiaoyueIcons.logs,
          title: '查看整理记录',
          subtitle: stats.totalJobs > 0
              ? '共 ${stats.totalJobs} 条任务，查看每条状态与详情'
              : '查看每次整理状态、产出与失败原因',
          onTap: onOpenRecords,
        ),
      ],
    );
  }
}

class _TraceRow extends StatelessWidget {
  const _TraceRow({required this.item});

  final ContextTraceItem item;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              QiaoyueIcon(
                item.selected ? QiaoyueIcons.confirm : QiaoyueIcons.hide,
                size: 14,
                color: item.selected ? qy.ready : qy.ink2,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${item.sourceKind.label} · ${item.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 19 / 13.5,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '≈ ${item.estimatedTokens} t',
                style: TextStyle(
                  fontSize: 12,
                  color: qy.ink2,
                  fontFeatures: QiaoyueTypography.tabularFeatures,
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              Text(
                item.reason,
                style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
              ),
              if (item.truncated)
                const QiaoyueStatusPill(
                  label: '已截断',
                  tone: QiaoyuePillTone.warning,
                  showDot: false,
                ),
              Text(
                'v${item.version}',
                style: QiaoyueTypography.mono(
                  fontSize: 11,
                  height: 16,
                  color: qy.ink2,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _KeyValueRow extends StatelessWidget {
  const _KeyValueRow({
    required this.label,
    required this.value,
    this.pill,
    this.danger = false,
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

class _MutedCard extends StatelessWidget {
  const _MutedCard({required this.text});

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
