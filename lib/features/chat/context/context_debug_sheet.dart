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
    contentPadding: EdgeInsets.zero,
    // 面板内独立 ScaffoldMessenger，确保导出/复制提示条浮于底板之上而非被遮罩遮挡。
    child: ScaffoldMessenger(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        resizeToAvoidBottomInset: false,
        body: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.l,
            AppSpacing.xs,
            AppSpacing.l,
            AppSpacing.xl,
          ),
          children: [ContextDebugPanel(conversationId: conversationId)],
        ),
      ),
    ),
  ),
);

enum _ContextDebugTab { preview, dispatched, budget, body }

/// 四标签上下文装配诊断视图：
/// - Tab 1 严格只读下一轮只读预览诊断（零远端请求，不借用上一轮实际发送记录）；
/// - Tab 2 按所选实际请求与快照版本展示个性化装配明细、10 类轨迹状态与记忆 ID 排查；
/// - Tab 3 对比本地 10 类估算与服务端真实 Usage；
/// - Tab 4 提供默认关闭、纯内存有上限的脱敏正文检查。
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
    final requests =
        ref.watch(conversationRequestsProvider(conversationId)).value ??
        const <ModelRequestRecord>[];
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
            statsAsync: statsAsync,
            dreamingRunning: dreamingRunning,
          ),
          _ContextDebugTab.dispatched => DispatchedRequestsTab(
            key: ValueKey('dispatched-$conversationId'),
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
              return const DebugMutedCard(text: '暂无下一轮预览诊断');
            }
            final diag = preview.personalizationDiagnostics;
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
                if (diag == null)
                  const DebugMutedCard(text: '暂无下一轮预览诊断')
                else
                  _PreviewPersonalizationSection(diagnostics: diag),
              ],
            );
          },
        ),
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
}

/// Tab 1 专用下一轮个性化只读预览诊断区（严格绑定 `preview.personalizationDiagnostics`）。
class _PreviewPersonalizationSection extends StatelessWidget {
  const _PreviewPersonalizationSection({required this.diagnostics});

  final ContextAssemblyDiagnostics diagnostics;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final budget = diagnostics.budget;
    final selected = diagnostics.selectedTraces;
    final skipped = diagnostics.skippedTraces;
    final hasBucketBreakdown =
        budget.bucketBudgets.isNotEmpty || budget.bucketUsed.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueSectionHeader(title: '下一轮个性化预览'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            DebugKeyValueRow(
              label: '预估口径',
              value: '本地估算（零远端请求）',
              pill: QiaoyueStatusPill(
                label: diagnostics.isLocalEstimate ? '本地估算' : '只读预览',
                tone: QiaoyuePillTone.progress,
                showDot: false,
              ),
            ),
            DebugKeyValueRow(
              label: '缓存命中',
              value: '${diagnostics.cacheHits} 项',
            ),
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
            if (diagnostics.retrievalPath != null)
              DebugKeyValueRow(
                label: '检索路径',
                value: formatRetrievalPath(diagnostics.retrievalPath!),
              ),
            if (diagnostics.vectorFallbackReason != null)
              DebugKeyValueRow(
                label: '向量状态',
                value: formatVectorFallbackReason(
                  diagnostics.vectorFallbackReason!,
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        const QiaoyueSectionHeader(title: '查询分类'),
        const SizedBox(height: 8),
        DebugQueryFlagsCard(
          isOrdinaryQa: diagnostics.isOrdinaryQa,
          isSelfInfoQuery: diagnostics.isSelfInfoQuery,
          isPureChitChat: diagnostics.isPureChitChat,
          explicitRecallCue: diagnostics.explicitRecallCue,
        ),
        if (hasBucketBreakdown) ...[
          const SizedBox(height: 12),
          const QiaoyueSectionHeader(title: '分桶预算'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              for (final bucket in ContextBudgetBucket.values)
                DebugKeyValueRow(
                  label: bucket.label,
                  value:
                      '${budget.bucketUsed[bucket] ?? 0} / ${budget.bucketBudgets[bucket] ?? 0} token',
                ),
            ],
          ),
        ],
        if (diagnostics.sourceErrors.isNotEmpty) ...[
          const SizedBox(height: 14),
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
        const SizedBox(height: 14),
        QiaoyueSectionHeader(title: '预计注入来源（${selected.length}）'),
        const SizedBox(height: 8),
        if (selected.isEmpty)
          const DebugMutedCard(text: '下一轮预计不注入额外动态上下文片段。')
        else
          QiaoyueGroupedCard(
            children: [
              for (final item in selected)
                DebugTraceRow(trace: DebugTraceViewData.fromTraceItem(item)),
            ],
          ),
        if (skipped.isNotEmpty) ...[
          const SizedBox(height: 14),
          QiaoyueSectionHeader(title: '预计跳过或裁剪（${skipped.length}）'),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              for (final item in skipped)
                DebugTraceRow(trace: DebugTraceViewData.fromTraceItem(item)),
            ],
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
