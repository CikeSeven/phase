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
import '../tools/memory_history_redaction.dart';
import 'dreaming/dreaming_scheduler.dart';

/// 整理任务状态对应的巧月徽章色调。
QiaoyuePillTone consolidationStatusTone(ConsolidationJobStatus status) =>
    switch (status) {
      ConsolidationJobStatus.completed => QiaoyuePillTone.ready,
      ConsolidationJobStatus.failed => QiaoyuePillTone.warning,
      ConsolidationJobStatus.running ||
      ConsolidationJobStatus.queued ||
      ConsolidationJobStatus.awaitingApproval => QiaoyuePillTone.progress,
      ConsolidationJobStatus.cancelled ||
      ConsolidationJobStatus.rejected => QiaoyuePillTone.neutral,
    };

/// 格式化整理记录时间戳（月日 时:分:秒）。
String formatConsolidationTime(DateTime dt, {bool includeSeconds = false}) {
  final l = dt.toLocal();
  final hh = l.hour.toString().padLeft(2, '0');
  final mm = l.minute.toString().padLeft(2, '0');
  if (!includeSeconds) {
    return '${l.month}月${l.day}日 $hh:$mm';
  }
  final ss = l.second.toString().padLeft(2, '0');
  return '${l.month}月${l.day}日 $hh:$mm:$ss';
}

/// 概括单条整理任务的执行结果（列表行与详情顶部复用）。
String summarizeConsolidationJob(MemoryConsolidationJob job) {
  final approved = job.candidateOps.where((op) => op.approved == true).length;
  final pending = job.pendingOps.length;
  final error = job.errorMessage == null
      ? ''
      : redactMemoryHistoryText(job.errorMessage!);
  return switch (job.status) {
    ConsolidationJobStatus.running => '正在调用模型分析增量消息…',
    ConsolidationJobStatus.queued => '已入队，等待开始整理',
    ConsolidationJobStatus.awaitingApproval =>
      '生成 $pending 条待审批记忆建议（共 ${job.candidateOps.length} 条）',
    ConsolidationJobStatus.completed =>
      approved > 0 ? '整理成功，已写入 $approved 条记忆' : '整理成功，本次无需新增或调整记忆',
    ConsolidationJobStatus.failed => error.isNotEmpty ? error : '整理失败，未能完成本轮任务',
    ConsolidationJobStatus.cancelled => error.isNotEmpty ? error : '整理任务已取消',
    ConsolidationJobStatus.rejected =>
      job.candidateOps.isEmpty
          ? '建议已全部忽略'
          : '已忽略全部 ${job.candidateOps.length} 条记忆建议',
  };
}

/// 单条自动记忆整理任务详情底板：实时订阅任务状态、指标、报错原因与记忆操作明细。
Future<void> showMemoryConsolidationJobDetailSheet(
  BuildContext context, {
  required String jobId,
  String? conversationTitle,
}) => showAppOptionSheet<void>(
  context: context,
  backgroundColor: Colors.transparent,
  builder: (_) => _MemoryConsolidationJobDetailSheet(
    jobId: jobId,
    conversationTitle: conversationTitle,
  ),
);

class _MemoryConsolidationJobDetailSheet extends ConsumerStatefulWidget {
  const _MemoryConsolidationJobDetailSheet({
    required this.jobId,
    this.conversationTitle,
  });

  final String jobId;
  final String? conversationTitle;

  @override
  ConsumerState<_MemoryConsolidationJobDetailSheet> createState() =>
      _MemoryConsolidationJobDetailSheetState();
}

class _MemoryConsolidationJobDetailSheetState
    extends ConsumerState<_MemoryConsolidationJobDetailSheet> {
  final _busyOpIds = <String>{};
  bool _retryingConversation = false;

  Future<void> _retryConversation(String conversationId) async {
    if (_retryingConversation) return;
    setState(() => _retryingConversation = true);
    try {
      final scheduler = await ref.read(dreamingSchedulerProvider.future);
      final summary = await scheduler.retryFailedConversation(conversationId);
      if (!mounted) return;
      ref.invalidate(memoryConsolidationStatsProvider);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(content: Text(summary.message ?? '已发起重试')),
        );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '重试失败'),
          ),
        );
    } finally {
      if (mounted) setState(() => _retryingConversation = false);
    }
  }

  Future<void> _decide(
    String jobId,
    String opId, {
    required bool approve,
    bool suppress = false,
  }) async {
    if (_busyOpIds.contains(opId)) return;
    setState(() => _busyOpIds.add(opId));
    try {
      final consolidator = await ref.read(memoryConsolidatorProvider.future);
      var committed = false;
      if (approve) {
        committed = await consolidator.approveCandidateOp(jobId, opId);
      } else {
        await consolidator.rejectCandidateOp(
          jobId,
          opId,
          addSuppression: suppress,
        );
      }
      if (!mounted) return;
      ref.invalidate(memoryConsolidationStatsProvider);
      final feedback = approve
          ? (committed ? '已写入长期记忆' : '未写入长期记忆：来源分支或目标已变化、已删除或命中遗忘抑制')
          : (suppress ? '已忽略并加入遗忘抑制' : '已忽略该候选');
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(feedback)));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '处理候选失败'),
          ),
        );
    } finally {
      if (mounted) setState(() => _busyOpIds.remove(opId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final jobAsync = ref.watch(consolidationJobProvider(widget.jobId));

    return AppSheet(
      title: '整理记录详情',
      subtitle: widget.conversationTitle,
      child: jobAsync.when(
        loading: () => const Center(child: AppLoadingIndicator()),
        error: (e, _) => Center(
          child: Text(
            e is Failure ? e.userMessage : '读取整理详情失败',
            style: TextStyle(color: qy.err),
          ),
        ),
        data: (job) {
          if (job == null) {
            return Center(
              child: Text(
                '该整理记录不存在或已清理。',
                style: TextStyle(fontSize: 13.5, color: qy.ink2),
              ),
            );
          }
          final redactedError = job.errorMessage == null
              ? ''
              : redactMemoryHistoryText(job.errorMessage!);
          final usage = job.usage;
          final tokenText = usage == null
              ? '—'
              : '输入 ${usage.promptTokens} · 输出 ${usage.outputTokens}';
          final costText = job.estimatedCostUsd == null
              ? '—'
              : formatUsdCost(job.estimatedCostUsd!);

          return ListView(
            padding: const EdgeInsets.only(bottom: AppSpacing.xl),
            children: [
              _StatusSummaryBanner(job: job),
              const SizedBox(height: 16),
              const QiaoyueSectionHeader(title: '执行概览'),
              const SizedBox(height: 8),
              QiaoyueGroupedCard(
                children: [
                  _DetailMetricRow(
                    label: '任务状态',
                    value: job.status.label,
                    pill: QiaoyueStatusPill(
                      label: job.status.label,
                      tone: consolidationStatusTone(job.status),
                    ),
                  ),
                  _DetailMetricRow(
                    label: '所属会话',
                    value: widget.conversationTitle?.trim().isNotEmpty == true
                        ? widget.conversationTitle!.trim()
                        : job.conversationId,
                  ),
                  _DetailMetricRow(
                    label: '增量范围',
                    value: '${job.messageIds.length} 条消息',
                  ),
                  _DetailMetricRow(
                    label: '整理模型',
                    value: job.modelId?.trim().isNotEmpty == true
                        ? job.modelId!.trim()
                        : '未发起模型调用',
                    mono: job.modelId?.trim().isNotEmpty == true,
                  ),
                  _DetailMetricRow(label: 'Token 用量', value: tokenText),
                  _DetailMetricRow(label: '参考费用', value: costText),
                  _DetailMetricRow(
                    label: '耗时',
                    value: job.latencyMs != null ? '${job.latencyMs} ms' : '—',
                  ),
                  _DetailMetricRow(
                    label: '创建时间',
                    value: formatConsolidationTime(
                      job.createdAt,
                      includeSeconds: true,
                    ),
                  ),
                  if (job.startedAt != null)
                    _DetailMetricRow(
                      label: '开始时间',
                      value: formatConsolidationTime(
                        job.startedAt!,
                        includeSeconds: true,
                      ),
                    ),
                  if (job.finishedAt != null)
                    _DetailMetricRow(
                      label: '结束时间',
                      value: formatConsolidationTime(
                        job.finishedAt!,
                        includeSeconds: true,
                      ),
                    ),
                ],
              ),
              if (redactedError.isNotEmpty) ...[
                const SizedBox(height: 16),
                const QiaoyueSectionHeader(title: '未完成原因'),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: qy.errBg,
                    borderRadius: AppRadius.panelAll,
                    border: Border.all(color: qy.errBorder),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: QiaoyueIcon(
                          QiaoyueIcons.error,
                          size: 16,
                          color: qy.err,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: SelectableText(
                          redactedError,
                          style: TextStyle(
                            fontSize: 13.5,
                            height: 20 / 13.5,
                            color: qy.err,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (job.status == ConsolidationJobStatus.failed) ...[
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    key: const ValueKey('consolidation-job-retry-session'),
                    style: AppControlStyle.secondaryOutlined(
                      context,
                      compact: true,
                    ),
                    onPressed: _retryingConversation
                        ? null
                        : () => _retryConversation(job.conversationId),
                    icon: _retryingConversation
                        ? const AppLoadingIndicator.small()
                        : const QiaoyueIcon(QiaoyueIcons.refresh, size: 15),
                    label: Text(_retryingConversation ? '正在重试…' : '重试此会话积压'),
                  ),
                ],
              ],
              const SizedBox(height: 16),
              QiaoyueSectionHeader(title: '整理产出（${job.candidateOps.length}）'),
              const SizedBox(height: 8),
              if (job.candidateOps.isEmpty)
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: qy.surface,
                    borderRadius: AppRadius.panelAll,
                    border: Border.all(color: qy.line),
                  ),
                  child: Text(
                    job.status == ConsolidationJobStatus.running ||
                            job.status == ConsolidationJobStatus.queued
                        ? '任务尚未返回结果，完成后将自动更新。'
                        : job.status == ConsolidationJobStatus.completed
                        ? '本次增量对话已完成分析，未识别出需要新增或调整的长期记忆。'
                        : '本次任务未产出记忆操作。',
                    style: TextStyle(
                      fontSize: 13,
                      height: 19 / 13,
                      color: qy.ink2,
                    ),
                  ),
                )
              else
                for (var i = 0; i < job.candidateOps.length; i++) ...[
                  if (i > 0) const SizedBox(height: 10),
                  _CandidateOpDetailCard(
                    op: job.candidateOps[i],
                    canReview:
                        job.status == ConsolidationJobStatus.awaitingApproval &&
                        job.candidateOps[i].approved == null,
                    busy: _busyOpIds.contains(job.candidateOps[i].id),
                    onApprove: () =>
                        _decide(job.id, job.candidateOps[i].id, approve: true),
                    onReject: () =>
                        _decide(job.id, job.candidateOps[i].id, approve: false),
                    onSuppress: () => _decide(
                      job.id,
                      job.candidateOps[i].id,
                      approve: false,
                      suppress: true,
                    ),
                  ),
                ],
            ],
          );
        },
      ),
    );
  }
}

class _StatusSummaryBanner extends StatelessWidget {
  const _StatusSummaryBanner({required this.job});

  final MemoryConsolidationJob job;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final isRunning = job.status == ConsolidationJobStatus.running;
    final isFailed = job.status == ConsolidationJobStatus.failed;
    final isCompleted = job.status == ConsolidationJobStatus.completed;
    final bg = isFailed
        ? qy.errBg
        : isCompleted
        ? qy.readyBg
        : isRunning || job.status == ConsolidationJobStatus.awaitingApproval
        ? qy.halo
        : qy.surface;
    final border = isFailed ? qy.errBorder : qy.line;
    final fg = isFailed
        ? qy.err
        : isCompleted
        ? qy.ready
        : isRunning || job.status == ConsolidationJobStatus.awaitingApproval
        ? qy.accent
        : qy.ink2;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: AppRadius.panelAll,
        border: Border.all(color: border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: isRunning
                ? const AppLoadingIndicator.small()
                : QiaoyueIcon(
                    isFailed
                        ? QiaoyueIcons.error
                        : isCompleted
                        ? QiaoyueIcons.confirm
                        : job.status == ConsolidationJobStatus.awaitingApproval
                        ? QiaoyueIcons.awaitConfirm
                        : QiaoyueIcons.pending,
                    size: 16,
                    color: fg,
                  ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              summarizeConsolidationJob(job),
              style: TextStyle(
                fontSize: 13.5,
                height: 20 / 13.5,
                fontWeight: FontWeight.w500,
                color: qy.ink,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailMetricRow extends StatelessWidget {
  const _DetailMetricRow({
    required this.label,
    required this.value,
    this.pill,
    this.mono = false,
  });

  final String label;
  final String value;
  final Widget? pill;
  final bool mono;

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
            child: Align(
              alignment: Alignment.centerRight,
              child:
                  pill ??
                  Text(
                    value,
                    textAlign: TextAlign.end,
                    style: mono
                        ? QiaoyueTypography.mono(
                            fontSize: 12.5,
                            height: 18,
                            color: qy.ink,
                          )
                        : TextStyle(
                            fontSize: 13,
                            height: 18 / 13,
                            fontWeight: FontWeight.w500,
                            color: qy.ink,
                            fontFeatures: QiaoyueTypography.tabularFeatures,
                          ),
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CandidateOpDetailCard extends StatelessWidget {
  const _CandidateOpDetailCard({
    required this.op,
    required this.canReview,
    required this.busy,
    required this.onApprove,
    required this.onReject,
    required this.onSuppress,
  });

  final ConsolidationCandidateOp op;
  final bool canReview;
  final bool busy;
  final VoidCallback onApprove;
  final VoidCallback onReject;
  final VoidCallback onSuppress;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final (decisionLabel, decisionTone) = switch (op.approved) {
      true => ('已写入', QiaoyuePillTone.ready),
      false => ('已忽略', QiaoyuePillTone.neutral),
      null => ('待审批', QiaoyuePillTone.progress),
    };
    final reason = redactMemoryHistoryText(op.reason);
    final metaParts = <String>[
      op.scopeType.label,
      op.category.label,
      if (op.pinned) '置顶',
      '置信度 ${(op.confidence * 100).round()}%',
      if (op.expiresAt != null)
        '有效期至 ${formatConsolidationTime(op.expiresAt!)}',
    ];

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.panelAll,
        border: Border.all(color: qy.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              QiaoyueStatusPill(
                label: op.kind.label,
                tone: QiaoyuePillTone.neutral,
                showDot: false,
              ),
              QiaoyueStatusPill(label: decisionLabel, tone: decisionTone),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            metaParts.join(' · '),
            style: TextStyle(
              fontSize: 12,
              height: 17 / 12,
              color: qy.ink2,
              fontFeatures: QiaoyueTypography.tabularFeatures,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            op.content.trim().isNotEmpty
                ? op.content.trim()
                : (op.targetId ?? '—'),
            style: TextStyle(fontSize: 14, height: 20 / 14, color: qy.ink),
          ),
          if (reason.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              '原因：$reason',
              style: TextStyle(
                fontSize: 12.5,
                height: 18 / 12.5,
                color: qy.ink2,
              ),
            ),
          ],
          if (canReview) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton(
                  style: AppControlStyle.inkPrimary(context, compact: true),
                  onPressed: busy ? null : onApprove,
                  child: const Text('批准写入'),
                ),
                OutlinedButton(
                  style: AppControlStyle.secondaryOutlined(
                    context,
                    compact: true,
                  ),
                  onPressed: busy ? null : onReject,
                  child: const Text('忽略'),
                ),
                TextButton(
                  onPressed: busy ? null : onSuppress,
                  style: TextButton.styleFrom(foregroundColor: qy.err),
                  child: const Text('不再提取'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
