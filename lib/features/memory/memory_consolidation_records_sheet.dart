import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/memory_consolidation.dart';
import '../../data/models/model_cost.dart';
import '../../data/repositories/memory_consolidation_repository.dart';
import '../chat/conversation_providers.dart';
import 'dreaming/dreaming_scheduler.dart';
import 'memory_consolidation_job_detail_sheet.dart';

/// 整理记录列表底板：实时展示正在整理状态、任务成功/失败/待审批历史，点击可进入单条任务详情。
Future<void> showMemoryConsolidationRecordsSheet(
  BuildContext context, {
  String? conversationId,
}) => showAppOptionSheet<void>(
  context: context,
  backgroundColor: Colors.transparent,
  builder: (_) =>
      _MemoryConsolidationRecordsSheet(conversationId: conversationId),
);

class _MemoryConsolidationRecordsSheet extends ConsumerWidget {
  const _MemoryConsolidationRecordsSheet({this.conversationId});

  final String? conversationId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(memoryConsolidationStatsProvider).value;
    final isRunning = ref.watch(isDreamingRunningProvider);
    final subtitle = isRunning
        ? '正在整理记忆'
        : stats != null && stats.totalJobs > 0
        ? '完成 ${stats.completedJobs} · 失败 ${stats.failedJobs} · 待审 ${stats.pendingCandidateOps} 条'
        : null;

    return AppSheet(
      title: '整理记录',
      subtitle: subtitle,
      child: MemoryConsolidationActivityView(
        conversationId: conversationId,
        inSheet: true,
      ),
    );
  }
}

/// 后台记忆整理活动视图：可供记忆管理「后台活动」标签页与「整理记录」底板共用。
///
/// 展示实时运行状态、立即整理入口、累计耗时 / Token / 费用统计与全部任务明细列表。
class MemoryConsolidationActivityView extends ConsumerStatefulWidget {
  const MemoryConsolidationActivityView({
    super.key,
    this.conversationId,
    this.inSheet = false,
  });

  final String? conversationId;
  final bool inSheet;

  @override
  ConsumerState<MemoryConsolidationActivityView> createState() =>
      _MemoryConsolidationActivityViewState();
}

class _MemoryConsolidationActivityViewState
    extends ConsumerState<MemoryConsolidationActivityView> {
  bool _onlyCurrentConversation = false;
  bool _startingManual = false;

  Future<void> _runNow() async {
    if (_startingManual || ref.read(isDreamingRunningProvider)) return;
    setState(() => _startingManual = true);
    try {
      final scheduler = await ref.read(dreamingSchedulerProvider.future);
      final summary = await scheduler.triggerManual(
        conversationId: _onlyCurrentConversation ? widget.conversationId : null,
      );
      if (!mounted) return;
      ref.invalidate(memoryConsolidationStatsProvider);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(content: Text(summary.message ?? '已完成自动记忆整理')),
        );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '执行自动整理失败'),
          ),
        );
    } finally {
      if (mounted) setState(() => _startingManual = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final jobsAsync = ref.watch(consolidationJobsProvider);
    final stats = ref.watch(memoryConsolidationStatsProvider).value;
    final isRunning = _startingManual || ref.watch(isDreamingRunningProvider);
    final conversations = ref.watch(conversationsProvider).value ?? const [];
    final convTitles = {for (final c in conversations) c.id: c.title};
    final hasScopedConversation = widget.conversationId != null;
    final hPad = widget.inSheet ? 0.0 : 16.0;

    return jobsAsync.when(
      loading: () => const Center(child: AppLoadingIndicator()),
      error: (e, _) => Center(
        child: Text(
          e is Failure ? e.userMessage : '读取整理记录失败',
          style: TextStyle(color: qy.err),
        ),
      ),
      data: (allJobs) {
        final visibleJobs = hasScopedConversation && _onlyCurrentConversation
            ? [
                for (final j in allJobs)
                  if (j.conversationId == widget.conversationId) j,
              ]
            : allJobs;

        return Padding(
          padding: EdgeInsets.symmetric(horizontal: hPad),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 8),
              if (isRunning || (stats?.activeJobs ?? 0) > 0) ...[
                _LiveRunningBanner(stats: stats),
                const SizedBox(height: 10),
              ],
              _ActivityHeaderCard(
                stats: stats,
                runningNow: isRunning,
                onRunNow: () => unawaited(_runNow()),
              ),
              const SizedBox(height: 10),
              if (hasScopedConversation) ...[
                QiaoyueSegmentedControl<bool>(
                  value: _onlyCurrentConversation,
                  options: const [
                    (value: false, label: '全部记录'),
                    (value: true, label: '当前会话'),
                  ],
                  onChanged: (v) =>
                      setState(() => _onlyCurrentConversation = v),
                ),
                const SizedBox(height: 10),
              ],
              Expanded(
                child: visibleJobs.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            _onlyCurrentConversation ? '当前会话暂无整理记录' : '暂无整理记录',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13.5,
                              height: 20 / 13.5,
                              color: qy.ink2,
                            ),
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.only(bottom: AppSpacing.xl),
                        itemCount: visibleJobs.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final job = visibleJobs[index];
                          final convTitle = convTitles[job.conversationId]
                              ?.trim();
                          final resolvedTitle =
                              convTitle != null && convTitle.isNotEmpty
                              ? convTitle
                              : '已删除的会话';
                          final isCurrent =
                              hasScopedConversation &&
                              job.conversationId == widget.conversationId;
                          return _ConsolidationJobListCard(
                            job: job,
                            conversationTitle: resolvedTitle,
                            isCurrentConversation: isCurrent,
                            onTap: () => showMemoryConsolidationJobDetailSheet(
                              context,
                              jobId: job.id,
                              conversationTitle: resolvedTitle,
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ActivityHeaderCard extends StatelessWidget {
  const _ActivityHeaderCard({
    required this.stats,
    required this.runningNow,
    required this.onRunNow,
  });

  final MemoryConsolidationStats? stats;
  final bool runningNow;
  final VoidCallback onRunNow;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final hasStats = stats != null && stats!.totalJobs > 0;
    final metrics = hasStats
        ? [
            '完成 ${stats!.completedJobs}',
            '失败 ${stats!.failedJobs}',
            '待审 ${stats!.pendingCandidateOps} 条',
            if (stats!.averageLatencyMs != null)
              '均耗 ${stats!.averageLatencyMs} ms',
            '今日 ${stats!.todayTotalTokens} token（约 ${formatUsdCost(stats!.todayEstimatedCostUsd)}）',
          ].join(' · ')
        : '尚无后台整理执行统计';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.panelAll,
        border: Border.all(color: qy.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            metrics,
            style: TextStyle(
              fontSize: 12.5,
              height: 18 / 12.5,
              color: qy.ink2,
              fontFeatures: QiaoyueTypography.tabularFeatures,
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            key: const ValueKey('memory-activity-run-now'),
            style: AppControlStyle.secondaryOutlined(context, compact: true),
            onPressed: runningNow ? null : onRunNow,
            icon: runningNow
                ? const AppLoadingIndicator.small()
                : const QiaoyueIcon(QiaoyueIcons.refresh, size: 15),
            label: Text(
              runningNow
                  ? ((stats?.queuedJobs ?? 0) > 0
                        ? '正在整理…（排队 ${stats!.queuedJobs}）'
                        : '正在整理…')
                  : '立即整理',
            ),
          ),
        ],
      ),
    );
  }
}

class _LiveRunningBanner extends StatelessWidget {
  const _LiveRunningBanner({required this.stats});

  final MemoryConsolidationStats? stats;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final running = stats?.runningJobs ?? 0;
    final queued = stats?.queuedJobs ?? 0;
    final detail = running > 0 || queued > 0
        ? '整理中 $running 项${queued > 0 ? ' · 排队 $queued 项' : ''}'
        : '正在检查增量消息并执行整理…';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: qy.halo,
        borderRadius: AppRadius.panelAll,
        border: Border.all(color: qy.line),
      ),
      child: Row(
        children: [
          const AppLoadingIndicator.small(),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              detail,
              style: TextStyle(
                fontSize: 13,
                height: 18 / 13,
                fontWeight: FontWeight.w500,
                color: qy.accent,
                fontFeatures: QiaoyueTypography.tabularFeatures,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ConsolidationJobListCard extends StatelessWidget {
  const _ConsolidationJobListCard({
    required this.job,
    required this.conversationTitle,
    required this.isCurrentConversation,
    required this.onTap,
  });

  final MemoryConsolidationJob job;
  final String conversationTitle;
  final bool isCurrentConversation;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final isRunning = job.status == ConsolidationJobStatus.running;
    final isFailed = job.status == ConsolidationJobStatus.failed;
    final activityTime = job.finishedAt ?? job.startedAt ?? job.createdAt;
    final totalTokens = job.usage?.totalTokens;
    final metaParts = <String>[
      formatConsolidationTime(activityTime),
      '${job.messageIds.length} 条消息',
      if (job.modelId != null && job.modelId!.trim().isNotEmpty)
        job.modelId!.trim(),
      if (job.latencyMs != null) '${job.latencyMs} ms',
      if (totalTokens != null && totalTokens > 0) '$totalTokens token',
      if (job.estimatedCostUsd != null && job.estimatedCostUsd! > 0)
        formatUsdCost(job.estimatedCostUsd!),
    ];

    return Material(
      key: ValueKey('consolidation-job-${job.id}'),
      color: qy.surface,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.panelAll,
        side: BorderSide(color: isFailed ? qy.errBorder : qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (isRunning) ...[
                          const AppLoadingIndicator.small(),
                          const SizedBox(width: 6),
                        ],
                        QiaoyueStatusPill(
                          label: job.status.label,
                          tone: consolidationStatusTone(job.status),
                        ),
                        if (isCurrentConversation) ...[
                          const SizedBox(width: 6),
                          const QiaoyueStatusPill(
                            label: '当前会话',
                            tone: QiaoyuePillTone.neutral,
                            showDot: false,
                          ),
                        ],
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            conversationTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              height: 20 / 14,
                              fontWeight: FontWeight.w600,
                              color: qy.ink,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      summarizeConsolidationJob(job),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        height: 18 / 13,
                        color: isFailed ? qy.err : qy.ink3,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      metaParts.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 17 / 12,
                        color: qy.ink2,
                        fontFeatures: QiaoyueTypography.tabularFeatures,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: QiaoyueIcon(
                  QiaoyueIcons.chevronRight,
                  size: 16,
                  color: qy.ink2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
