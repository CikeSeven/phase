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
import 'chat_context_coordinator.dart';
import 'context_debug_tabs.dart';
import 'context_preview.dart';
import 'request_debug_store.dart';

/// 打开巧月「上下文调试」四标签面板（下一轮预览 / 本轮实际发送 / 预算与缓存 / 单次正文调试）。
Future<void> showContextDebugSheet(
  BuildContext context, {
  required String conversationId,
}) => showAppOptionSheet<void>(
  context: context,
  backgroundColor: Colors.transparent,
  builder: (_) => AppSheet(
    title: '上下文调试',
    subtitle: '默认仅展示脱敏元数据、预算分项与前缀摘要；正文调试默认关闭不落盘',
    child: ListView(
      padding: const EdgeInsets.fromLTRB(0, AppSpacing.xs, 0, AppSpacing.xl),
      children: [ContextDebugPanel(conversationId: conversationId)],
    ),
  ),
);

enum _ContextDebugTab { preview, dispatched, budget, body }

/// 四标签上下文装配诊断视图（保留全部个性化追踪与 Dreaming 整理统计）。
class ContextDebugPanel extends ConsumerStatefulWidget {
  const ContextDebugPanel({required this.conversationId, super.key});

  final String conversationId;

  @override
  ConsumerState<ContextDebugPanel> createState() => _ContextDebugPanelState();
}

class _ContextDebugPanelState extends ConsumerState<ContextDebugPanel> {
  _ContextDebugTab _tab = _ContextDebugTab.preview;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final conversationId = widget.conversationId;
    final live = ref.watch(
      contextDiagnosticsStoreProvider.select((m) => m[conversationId]),
    );
    final requests =
        ref.watch(conversationRequestsProvider(conversationId)).value ??
        const <ModelRequestRecord>[];
    final persistedMeta = _latestPersistedMetadata(requests);
    final statsAsync = ref.watch(memoryConsolidationStatsProvider);
    final previewAsync = ref.watch(
      nextTurnContextPreviewProvider(conversationId),
    );
    final store = ref.watch(requestDebugStoreProvider);
    final dispatchedHistory = mergeDispatchedHistory(
      conversationId: conversationId,
      inMemory: store.metadataFor(conversationId),
      persistedRecords: requests,
    );
    final dreamingRunning = ref.watch(isDreamingRunningProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _tabPill(qy, _ContextDebugTab.preview, '下一轮预览'),
              const SizedBox(width: 6),
              _tabPill(qy, _ContextDebugTab.dispatched, '本轮实际发送'),
              const SizedBox(width: 6),
              _tabPill(qy, _ContextDebugTab.budget, '预算与缓存'),
              const SizedBox(width: 6),
              _tabPill(qy, _ContextDebugTab.body, '单次正文调试'),
            ],
          ),
        ),
        const SizedBox(height: 14),
        switch (_tab) {
          _ContextDebugTab.preview => _buildPreviewTab(
            qy: qy,
            conversationId: conversationId,
            previewAsync: previewAsync,
            live: live,
            persistedMeta: persistedMeta,
            statsAsync: statsAsync,
            dreamingRunning: dreamingRunning,
          ),
          _ContextDebugTab.dispatched => DispatchedRequestsTab(
            history: dispatchedHistory,
          ),
          _ContextDebugTab.budget => BudgetAndCacheTab(
            latest: dispatchedHistory.isEmpty ? null : dispatchedHistory.first,
          ),
          _ContextDebugTab.body => BodyInspectionTab(
            conversationId: conversationId,
          ),
        },
      ],
    );
  }

  Widget _tabPill(QiaoyueColors qy, _ContextDebugTab tab, String label) {
    final selected = _tab == tab;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => setState(() => _tab = tab),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? qy.ink : qy.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: selected ? qy.ink : qy.line),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            height: 17 / 12.5,
            fontWeight: FontWeight.w600,
            color: selected ? qy.onInkBtn : qy.ink2,
          ),
        ),
      ),
    );
  }

  Widget _buildPreviewTab({
    required QiaoyueColors qy,
    required String conversationId,
    required AsyncValue<NextTurnContextPreview?> previewAsync,
    required ContextAssemblyDiagnostics? live,
    required Map<String, dynamic>? persistedMeta,
    required AsyncValue<MemoryConsolidationStats> statsAsync,
    required bool dreamingRunning,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        previewAsync.when(
          loading: () => const DebugMutedCard(text: '正在计算下一轮只读上下文预览…'),
          error: (_, _) => const DebugMutedCard(text: '暂时无法计算下一轮预览'),
          data: (preview) {
            if (preview == null) {
              return const DebugMutedCard(
                text: '新会话或尚未配置模型时暂无下一轮预览。发送一条消息后可查看完整分项预算。',
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (preview.budgetWarning != null) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: qy.errBg,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: qy.errBorder),
                    ),
                    child: Text(
                      preview.budgetWarning!,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 18 / 12.5,
                        color: qy.err,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                const QiaoyueSectionHeader(title: '下一轮只读预算预览（10 类分项）'),
                const SizedBox(height: 8),
                BreakdownCard(breakdown: preview.breakdown),
                if (preview.moduleOrder.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    '即将发送顺序：${preview.moduleOrder.join(' → ')}',
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 17,
                      color: qy.ink2,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
              ],
            );
          },
        ),
        if (live != null) ...[
          _LiveDiagnosticsSection(diagnostics: live),
        ] else if (persistedMeta != null) ...[
          _PersistedMetadataSection(metadata: persistedMeta),
        ] else ...[
          const DebugMutedCard(
            text: '本会话尚无个性化上下文装配记录。发送一条消息后可在此查看本轮命中来源与预算占比。',
          ),
        ],
        const SizedBox(height: 18),
        const QiaoyueSectionHeader(title: '自动记忆整理'),
        const SizedBox(height: 8),
        statsAsync.when(
          loading: () => const DebugMutedCard(text: '正在读取整理统计…'),
          error: (_, _) => const DebugMutedCard(text: '暂时无法读取整理统计'),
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
            DebugKeyValueRow(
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
            DebugKeyValueRow(
              label: '动态预算使用',
              value:
                  '${budget.usedTokens} / ${budget.totalBudgetTokens} token'
                  '${budget.borrowedTokens > 0 ? '（跨桶借用 ${budget.borrowedTokens}）' : ''}',
            ),
            DebugKeyValueRow(
              label: '窗口 / 剩余空间',
              value:
                  '${budget.effectiveInputWindow} / ${budget.availableRemainingTokens} token',
            ),
            DebugKeyValueRow(
              label: '快照版本与耗时',
              value:
                  '${diagnostics.snapshotVersion} · ${diagnostics.durationMs} ms',
            ),
          ],
        ),
        if (diagnostics.sourceErrors.isNotEmpty) ...[
          const SizedBox(height: 16),
          const QiaoyueSectionHeader(title: '降级与超时'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              for (final entry in diagnostics.sourceErrors.entries)
                DebugKeyValueRow(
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
          const DebugMutedCard(text: '本轮未注入额外动态上下文片段。')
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
            DebugKeyValueRow(label: '快照版本', value: version),
            DebugKeyValueRow(label: '会话隔离', value: isTemp ? '临时会话' : '常规会话'),
            DebugKeyValueRow(label: '预算占用', value: '$used / $budget token'),
            DebugKeyValueRow(
              label: '候选结果',
              value: '注入 $selectedCount 项 · 略过 $skippedCount 项',
            ),
            DebugKeyValueRow(label: '装配耗时', value: '$durationMs ms'),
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
          DebugKeyValueRow(
            label: '当前状态',
            value: stats.queuedJobs > 0
                ? '整理中 · 排队 ${stats.queuedJobs}'
                : '正在整理…',
            pill: const QiaoyueStatusPill(
              label: '整理中',
              tone: QiaoyuePillTone.progress,
            ),
          ),
        DebugKeyValueRow(
          label: '整理任务',
          value:
              '完成 ${stats.completedJobs} · 失败 ${stats.failedJobs} · 待审 ${stats.pendingCandidateOps} 条',
        ),
        DebugKeyValueRow(
          label: '今日消耗',
          value:
              '${stats.todayPromptTokens + stats.todayOutputTokens} token · 约 ${formatUsdCost(stats.todayEstimatedCostUsd)}',
        ),
        DebugKeyValueRow(
          label: '累计参考费用',
          value: formatUsdCost(stats.totalEstimatedCostUsd),
        ),
        if (stats.averageLatencyMs != null)
          DebugKeyValueRow(
            label: '平均耗时',
            value: '${stats.averageLatencyMs} ms',
          ),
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
