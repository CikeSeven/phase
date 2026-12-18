import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_empty_state.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/memory_consolidation.dart';
import '../../data/models/memory_entry.dart';
import '../../data/repositories/memory_consolidation_repository.dart';
import '../chat/chat_controller.dart';
import '../projects/project_providers.dart';
import '../tools/memory_history_redaction.dart';
import 'dreaming/dreaming_scheduler.dart';
import 'memory_ui_helpers.dart';

typedef _PendingCandidateRef = ({
  MemoryConsolidationJob job,
  ConsolidationCandidateOp op,
});

/// 待确认建议视图：展示后台整理生成的待审候选、冲突说明，支持单条与批量批准/忽略，
/// 并明确区分已写入、已过期、已失效与写入失败状态。
class MemoryPendingView extends ConsumerStatefulWidget {
  const MemoryPendingView({
    super.key,
    this.inSheet = false,
    this.filterScopeType,
    this.filterOwnerId,
  });

  final bool inSheet;
  final MemoryScopeType? filterScopeType;
  final String? filterOwnerId;

  @override
  ConsumerState<MemoryPendingView> createState() => _MemoryPendingViewState();
}

class _MemoryPendingViewState extends ConsumerState<MemoryPendingView> {
  final _busyOpKeys = <String>{};
  final _selectedKeys = <String>{};
  bool _batchBusy = false;
  ({String title, String? detail, QiaoyuePillTone tone})? _lastReport;

  String _opKey(String jobId, String opId) => '$jobId::$opId';

  Future<({CandidateOpResolutionStatus status, String? detail})> _approveOne(
    String jobId,
    String opId,
  ) async {
    final consolidator = await ref.read(memoryConsolidatorProvider.future);
    final committed = await consolidator.approveCandidateOp(jobId, opId);
    if (committed) {
      return (status: CandidateOpResolutionStatus.approved, detail: null);
    }
    final consRepo = await ref.read(
      memoryConsolidationRepositoryProvider.future,
    );
    final latestJob = await consRepo.getJob(jobId);
    final latestOp = latestJob?.candidateOps
        .where((o) => o.id == opId)
        .firstOrNull;
    if (latestOp != null) {
      return (
        status: latestOp.effectiveStatus,
        detail: latestOp.resolutionDetail == null
            ? null
            : redactMemoryHistoryText(latestOp.resolutionDetail!),
      );
    }
    return (
      status: CandidateOpResolutionStatus.invalidated,
      detail: '该候选已被其他操作处理或已失效',
    );
  }

  Future<void> _decideSingle(
    _PendingCandidateRef item, {
    required bool approve,
    bool suppress = false,
  }) async {
    final key = _opKey(item.job.id, item.op.id);
    if (_batchBusy || _busyOpKeys.contains(key)) return;
    setState(() {
      _busyOpKeys.add(key);
      _lastReport = null;
    });
    try {
      if (approve) {
        final outcome = await _approveOne(item.job.id, item.op.id);
        ref.invalidate(memoryConsolidationStatsProvider);
        if (!mounted) return;
        _selectedKeys.remove(key);
        final message = switch (outcome.status) {
          CandidateOpResolutionStatus.approved => '已写入长期记忆',
          CandidateOpResolutionStatus.expired =>
            outcome.detail ?? '该建议已过期（来源分支或目标版本已变化）',
          CandidateOpResolutionStatus.invalidated =>
            outcome.detail ?? '该建议已失效（来源已变更或属于临时会话）',
          CandidateOpResolutionStatus.failed =>
            outcome.detail ?? '写入失败（可能命中遗忘抑制或目标已锁定）',
          CandidateOpResolutionStatus.rejected => '该建议已忽略',
          CandidateOpResolutionStatus.pending => '未写入长期记忆',
        };
        if (outcome.status != CandidateOpResolutionStatus.approved) {
          setState(() {
            _lastReport = (
              title: '${outcome.status.label}：未能提交该建议',
              detail: message,
              tone: outcome.status == CandidateOpResolutionStatus.failed
                  ? QiaoyuePillTone.warning
                  : QiaoyuePillTone.neutral,
            );
          });
        }
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(buildAppSnackBar(content: Text(message)));
      } else {
        final consolidator = await ref.read(memoryConsolidatorProvider.future);
        await consolidator.rejectCandidateOp(
          item.job.id,
          item.op.id,
          addSuppression: suppress,
        );
        if (suppress) {
          await syncMemoryMutationSideEffects(
            ref,
            notifyPrivacyOrPermissionChanged: true,
          );
        }
        ref.invalidate(memoryConsolidationStatsProvider);
        if (!mounted) return;
        _selectedKeys.remove(key);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            buildAppSnackBar(
              content: Text(suppress ? '已忽略并加入不再记住规则' : '已忽略该建议'),
            ),
          );
      }
    } catch (error) {
      if (!mounted) return;
      final msg = error is Failure ? error.userMessage : '处理建议失败';
      setState(() {
        _lastReport = (
          title: '处理失败',
          detail: msg,
          tone: QiaoyuePillTone.warning,
        );
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(msg)));
    } finally {
      if (mounted) setState(() => _busyOpKeys.remove(key));
    }
  }

  Future<void> _decideBatch(
    List<_PendingCandidateRef> targets, {
    required bool approve,
  }) async {
    if (_batchBusy || targets.isEmpty) return;
    setState(() {
      _batchBusy = true;
      _lastReport = null;
    });
    var approved = 0;
    var rejected = 0;
    var expired = 0;
    var invalidated = 0;
    var failed = 0;
    final failureNotes = <String>[];

    try {
      final consolidator = await ref.read(memoryConsolidatorProvider.future);
      for (final item in targets) {
        final key = _opKey(item.job.id, item.op.id);
        try {
          if (approve) {
            final outcome = await _approveOne(item.job.id, item.op.id);
            switch (outcome.status) {
              case CandidateOpResolutionStatus.approved:
                approved++;
              case CandidateOpResolutionStatus.expired:
                expired++;
                if (outcome.detail != null) {
                  failureNotes.add('已过期：${outcome.detail}');
                }
              case CandidateOpResolutionStatus.invalidated:
                invalidated++;
                if (outcome.detail != null) {
                  failureNotes.add('已失效：${outcome.detail}');
                }
              case CandidateOpResolutionStatus.failed:
                failed++;
                if (outcome.detail != null) {
                  failureNotes.add('写入失败：${outcome.detail}');
                }
              case CandidateOpResolutionStatus.rejected:
                rejected++;
              case CandidateOpResolutionStatus.pending:
                failed++;
            }
          } else {
            await consolidator.rejectCandidateOp(item.job.id, item.op.id);
            rejected++;
          }
          _selectedKeys.remove(key);
        } catch (error) {
          failed++;
          failureNotes.add(error is Failure ? error.userMessage : '执行失败');
        }
      }
      ref.invalidate(memoryConsolidationStatsProvider);
      if (!mounted) return;
      final parts = <String>[
        if (approved > 0) '已批准 $approved 条',
        if (rejected > 0) '已忽略 $rejected 条',
        if (expired > 0) '已过期 $expired 条',
        if (invalidated > 0) '已失效 $invalidated 条',
        if (failed > 0) '写入失败 $failed 条',
      ];
      final summary = parts.isEmpty ? '没有可处理的待确认建议' : parts.join(' · ');
      final hasIssues = expired > 0 || invalidated > 0 || failed > 0;
      setState(() {
        _lastReport = (
          title: summary,
          detail: failureNotes.isEmpty ? null : failureNotes.take(3).join('\n'),
          tone: failed > 0
              ? QiaoyuePillTone.warning
              : (hasIssues ? QiaoyuePillTone.neutral : QiaoyuePillTone.ready),
        );
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(summary)));
    } finally {
      if (mounted) setState(() => _batchBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final awaitingAsync = ref.watch(awaitingApprovalConsolidationJobsProvider);
    final recentJobs = ref.watch(consolidationJobsProvider).value ?? const [];
    final assistants = ref.watch(assistantsProvider).value ?? const [];
    final projects = ref.watch(projectsProvider).value ?? const [];
    final conversations = ref.watch(conversationsProvider).value ?? const [];
    final assistantNames = {for (final a in assistants) a.id: a.name};
    final projectNames = {for (final p in projects) p.id: p.name};
    final convTitles = {for (final c in conversations) c.id: c.title};

    return awaitingAsync.when(
      loading: () => const Center(child: AppLoadingIndicator()),
      error: (e, _) => AppEmptyState(
        icon: QiaoyueIcons.error,
        title: '无法读取待确认建议',
        message: e is Failure ? e.userMessage : '读取失败',
      ),
      data: (jobs) {
        bool matchesScope(ConsolidationCandidateOp op) {
          final filterType = widget.filterScopeType;
          if (filterType == null) return true;
          if (op.scopeType != filterType) return false;
          final filterOwner = widget.filterOwnerId;
          return filterOwner == null || op.ownerId == filterOwner;
        }

        final pending = <_PendingCandidateRef>[
          for (final job in jobs)
            if (job.status == ConsolidationJobStatus.awaitingApproval)
              for (final op in job.pendingOps)
                if (matchesScope(op)) (job: job, op: op),
        ];
        final validPendingKeys = {
          for (final item in pending) _opKey(item.job.id, item.op.id),
        };
        final activeSelected = _selectedKeys
            .where(validPendingKeys.contains)
            .toSet();
        final allSelected =
            pending.isNotEmpty && activeSelected.length == pending.length;
        final batchTargets = activeSelected.isEmpty
            ? pending
            : [
                for (final item in pending)
                  if (activeSelected.contains(_opKey(item.job.id, item.op.id)))
                    item,
              ];

        // 收集近期已过期、已失效或写入失败的建议，明确区分未生效原因。
        final nonApplied = <_PendingCandidateRef>[
          for (final job in recentJobs.take(15))
            for (final op in job.candidateOps)
              if (matchesScope(op) &&
                  (op.effectiveStatus == CandidateOpResolutionStatus.expired ||
                      op.effectiveStatus ==
                          CandidateOpResolutionStatus.invalidated ||
                      op.effectiveStatus == CandidateOpResolutionStatus.failed))
                (job: job, op: op),
        ];

        final horizontalPad = widget.inSheet ? 0.0 : 16.0;

        if (pending.isEmpty && nonApplied.isEmpty && _lastReport == null) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                '当前没有待确认的记忆建议',
                style: TextStyle(fontSize: 14, color: qy.ink2),
              ),
            ),
          );
        }

        return ListView(
          padding: EdgeInsets.fromLTRB(
            horizontalPad,
            8,
            horizontalPad,
            AppSpacing.xl,
          ),
          children: [
            if (_lastReport != null) ...[
              QiaoyueStatusBanner(
                icon: _lastReport!.tone == QiaoyuePillTone.warning
                    ? QiaoyueIcons.error
                    : _lastReport!.tone == QiaoyuePillTone.ready
                    ? QiaoyueIcons.success
                    : QiaoyueIcons.note,
                title: _lastReport!.title,
                message: _lastReport!.detail,
                tone: _lastReport!.tone,
              ),
              const SizedBox(height: 12),
            ],
            if (pending.isNotEmpty) ...[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: qy.surface,
                  borderRadius: AppRadius.panelAll,
                  border: Border.all(color: qy.line),
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    InkWell(
                      key: const ValueKey('pending-select-all'),
                      borderRadius: AppRadius.tagAll,
                      onTap: _batchBusy
                          ? null
                          : () => setState(() {
                              if (allSelected) {
                                _selectedKeys.clear();
                              } else {
                                _selectedKeys
                                  ..clear()
                                  ..addAll(validPendingKeys);
                              }
                            }),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 6,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            QiaoyueIcon(
                              allSelected
                                  ? QiaoyueIcons.taskCheck
                                  : QiaoyueIcons.taskOpen,
                              size: 16,
                              color: allSelected ? qy.ink : qy.ink2,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              activeSelected.isEmpty
                                  ? '全选（${pending.length}）'
                                  : '已选 ${activeSelected.length} / ${pending.length}',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: qy.ink,
                                fontFeatures: QiaoyueTypography.tabularFeatures,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    FilledButton(
                      key: const ValueKey('pending-batch-approve'),
                      style: AppControlStyle.inkPrimary(context, compact: true),
                      onPressed: _batchBusy
                          ? null
                          : () => _decideBatch(batchTargets, approve: true),
                      child: _batchBusy
                          ? const AppLoadingIndicator.small()
                          : Text(
                              activeSelected.isEmpty
                                  ? '全部批准'
                                  : '批准所选（${batchTargets.length}）',
                            ),
                    ),
                    OutlinedButton(
                      key: const ValueKey('pending-batch-reject'),
                      style: AppControlStyle.secondaryOutlined(
                        context,
                        compact: true,
                      ),
                      onPressed: _batchBusy
                          ? null
                          : () => _decideBatch(batchTargets, approve: false),
                      child: Text(
                        activeSelected.isEmpty
                            ? '全部忽略'
                            : '忽略所选（${batchTargets.length}）',
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              for (var i = 0; i < pending.length; i++) ...[
                if (i > 0) const SizedBox(height: 10),
                _PendingCandidateCard(
                  item: pending[i],
                  scopeLabel: resolveMemoryScopeLabel(
                    pending[i].op.scopeType,
                    pending[i].op.ownerId,
                    assistantNames: assistantNames,
                    projectNames: projectNames,
                  ),
                  conversationTitle: convTitles[pending[i].job.conversationId],
                  selected: activeSelected.contains(
                    _opKey(pending[i].job.id, pending[i].op.id),
                  ),
                  busy:
                      _batchBusy ||
                      _busyOpKeys.contains(
                        _opKey(pending[i].job.id, pending[i].op.id),
                      ),
                  onToggleSelect: () => setState(() {
                    final k = _opKey(pending[i].job.id, pending[i].op.id);
                    if (_selectedKeys.contains(k)) {
                      _selectedKeys.remove(k);
                    } else {
                      _selectedKeys.add(k);
                    }
                  }),
                  onApprove: () => _decideSingle(pending[i], approve: true),
                  onReject: () => _decideSingle(pending[i], approve: false),
                  onSuppress: () =>
                      _decideSingle(pending[i], approve: false, suppress: true),
                ),
              ],
            ] else ...[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 22,
                ),
                decoration: BoxDecoration(
                  color: qy.surface,
                  borderRadius: AppRadius.panelAll,
                  border: Border.all(color: qy.line),
                ),
                child: Center(
                  child: Text(
                    '当前没有待确认的记忆建议',
                    style: TextStyle(fontSize: 13.5, color: qy.ink2),
                  ),
                ),
              ),
            ],
            if (nonApplied.isNotEmpty) ...[
              const SizedBox(height: 20),
              QiaoyueSectionHeader(title: '近期未生效建议（${nonApplied.length}）'),
              const SizedBox(height: 8),
              QiaoyueGroupedCard(
                children: [
                  for (final item in nonApplied.take(12))
                    _ResolvedIssueRow(
                      op: item.op,
                      scopeLabel: resolveMemoryScopeLabel(
                        item.op.scopeType,
                        item.op.ownerId,
                        assistantNames: assistantNames,
                        projectNames: projectNames,
                      ),
                    ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

class _PendingCandidateCard extends StatelessWidget {
  const _PendingCandidateCard({
    required this.item,
    required this.scopeLabel,
    required this.conversationTitle,
    required this.selected,
    required this.busy,
    required this.onToggleSelect,
    required this.onApprove,
    required this.onReject,
    required this.onSuppress,
  });

  final _PendingCandidateRef item;
  final String scopeLabel;
  final String? conversationTitle;
  final bool selected;
  final bool busy;
  final VoidCallback onToggleSelect;
  final VoidCallback onApprove;
  final VoidCallback onReject;
  final VoidCallback onSuppress;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final op = item.op;
    final reason = redactMemoryHistoryText(op.reason);
    final metaParts = <String>[
      scopeLabel,
      op.category.label,
      if (op.topic.trim().isNotEmpty) op.topic.trim(),
      if (conversationTitle != null && conversationTitle!.trim().isNotEmpty)
        conversationTitle!.trim(),
    ];

    return Container(
      key: ValueKey('pending-op-${op.id}'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.panelAll,
        border: Border.all(color: selected ? qy.ink : qy.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                borderRadius: AppRadius.tagAll,
                onTap: busy ? null : onToggleSelect,
                child: Padding(
                  padding: const EdgeInsets.only(right: 10, top: 2, bottom: 4),
                  child: QiaoyueIcon(
                    selected ? QiaoyueIcons.taskCheck : QiaoyueIcons.taskOpen,
                    size: 18,
                    color: selected ? qy.ink : qy.ink2,
                  ),
                ),
              ),
              Expanded(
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
                          tone: QiaoyuePillTone.progress,
                          showDot: false,
                        ),
                        Text(
                          metaParts.join(' · '),
                          style: TextStyle(
                            fontSize: 12,
                            height: 18 / 12,
                            color: qy.ink2,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      op.content.trim().isNotEmpty
                          ? op.content.trim()
                          : (op.targetId ?? '—'),
                      style: TextStyle(
                        fontSize: 14.5,
                        height: 21 / 14.5,
                        color: qy.ink,
                      ),
                    ),
                    if (reason.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: qy.code,
                          borderRadius: AppRadius.tagAll,
                        ),
                        child: Text(
                          reason,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 18 / 12.5,
                            color: qy.ink3,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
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
                child: const Text('不再记住'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ResolvedIssueRow extends StatelessWidget {
  const _ResolvedIssueRow({required this.op, required this.scopeLabel});

  final ConsolidationCandidateOp op;
  final String scopeLabel;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final status = op.effectiveStatus;
    final tone = switch (status) {
      CandidateOpResolutionStatus.failed => QiaoyuePillTone.warning,
      CandidateOpResolutionStatus.expired ||
      CandidateOpResolutionStatus.invalidated => QiaoyuePillTone.neutral,
      _ => QiaoyuePillTone.neutral,
    };
    final detail = op.resolutionDetail == null
        ? null
        : redactMemoryHistoryText(op.resolutionDetail!);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              QiaoyueStatusPill(
                label: status.label,
                tone: tone,
                showDot: status == CandidateOpResolutionStatus.failed,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${op.kind.label} · $scopeLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: qy.ink2),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            op.content.trim().isNotEmpty
                ? op.content.trim()
                : (op.targetId ?? '—'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13.5, height: 19 / 13.5, color: qy.ink),
          ),
          if (detail != null && detail.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              detail,
              style: TextStyle(
                fontSize: 12,
                height: 17 / 12,
                color: status == CandidateOpResolutionStatus.failed
                    ? qy.err
                    : qy.ink2,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
