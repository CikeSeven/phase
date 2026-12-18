import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/memory_consolidation.dart';
import '../../data/models/memory_entry.dart';
import '../../data/repositories/memory_consolidation_repository.dart';
import '../../data/repositories/memory_governance.dart';
import '../../data/repositories/memory_repository.dart';
import 'dreaming/dreaming_scheduler.dart';
import 'memory_consolidation_records_sheet.dart';

/// 记忆治理入口菜单底板：整理记录、待审批候选、派生摘要、遗忘抑制、变更日志与 JSON 导入导出。
Future<void> showMemoryGovernanceMenuSheet(
  BuildContext context, {
  required int pendingApprovalCount,
  MemoryConsolidationStats? stats,
  bool dreamingRunning = false,
}) => showAppOptionSheet<void>(
  context: context,
  backgroundColor: Colors.transparent,
  builder: (sheetContext) => AppSheet(
    title: '记忆治理',
    fitContent: true,
    scrollableChild: true,
    child: Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: QiaoyueGroupedCard(
        children: [
          QiaoyueSettingsRow(
            key: const ValueKey('memory-gov-consolidation-records'),
            icon: QiaoyueIcons.logs,
            title: '整理记录',
            subtitle: dreamingRunning
                ? '正在整理记忆，查看实时进度与详情'
                : stats != null && stats.totalJobs > 0
                ? '完成 ${stats.completedJobs} · 失败 ${stats.failedJobs} · 待审 ${stats.pendingCandidateOps} 条'
                : '查看自动整理状态、成功结果与失败原因',
            trailing: dreamingRunning || (stats?.activeJobs ?? 0) > 0
                ? const QiaoyueStatusPill(
                    label: '整理中',
                    tone: QiaoyuePillTone.progress,
                  )
                : (stats?.failedJobs ?? 0) > 0
                ? QiaoyueStatusPill(
                    label: '失败 ${stats!.failedJobs}',
                    tone: QiaoyuePillTone.warning,
                  )
                : null,
            onTap: () {
              Navigator.pop(sheetContext);
              showMemoryConsolidationRecordsSheet(context);
            },
          ),
          QiaoyueSettingsRow(
            key: const ValueKey('memory-gov-approvals'),
            icon: QiaoyueIcons.awaitConfirm,
            title: '自动整理待审批',
            subtitle: pendingApprovalCount > 0
                ? '有 $pendingApprovalCount 条候选记忆待确认'
                : '当前没有待审批候选',
            trailing: pendingApprovalCount > 0
                ? QiaoyueStatusPill(
                    label: '$pendingApprovalCount',
                    tone: QiaoyuePillTone.progress,
                  )
                : null,
            onTap: () {
              Navigator.pop(sheetContext);
              showPendingConsolidationSheet(context);
            },
          ),
          QiaoyueSettingsRow(
            key: const ValueKey('memory-gov-summaries'),
            icon: QiaoyueIcons.summarize,
            title: '派生记忆摘要',
            subtitle: '按作用域查看有效性并一键重建',
            onTap: () {
              Navigator.pop(sheetContext);
              showMemorySummariesSheet(context);
            },
          ),
          QiaoyueSettingsRow(
            key: const ValueKey('memory-gov-suppressions'),
            icon: QiaoyueIcons.hide,
            title: '遗忘抑制清单',
            subtitle: '管理已抑制主题，避免自动整理反复提取',
            onTap: () {
              Navigator.pop(sheetContext);
              showMemorySuppressionsSheet(context);
            },
          ),
          QiaoyueSettingsRow(
            key: const ValueKey('memory-gov-logs'),
            icon: QiaoyueIcons.history,
            title: '变更日志',
            subtitle: '查看最近新增、更新、合并与删除记录',
            onTap: () {
              Navigator.pop(sheetContext);
              showMemoryChangeLogsSheet(context);
            },
          ),
          QiaoyueSettingsRow(
            key: const ValueKey('memory-gov-import-export'),
            icon: QiaoyueIcons.exportOut,
            title: '导入与导出',
            subtitle: '备份或恢复版本化 JSON 长期记忆',
            onTap: () {
              Navigator.pop(sheetContext);
              showMemoryImportExportSheet(context);
            },
          ),
        ],
      ),
    ),
  ),
);

/// 待审批的 Dreaming 候选记忆底板。
Future<void> showPendingConsolidationSheet(BuildContext context) =>
    showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const _PendingConsolidationSheet(),
    );

class _PendingConsolidationSheet extends ConsumerStatefulWidget {
  const _PendingConsolidationSheet();

  @override
  ConsumerState<_PendingConsolidationSheet> createState() =>
      _PendingConsolidationSheetState();
}

class _PendingConsolidationSheetState
    extends ConsumerState<_PendingConsolidationSheet> {
  final _busyOpIds = <String>{};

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
      ref.invalidate(memoryConsolidationStatsProvider);
      if (!mounted) return;
      final feedback = approve
          ? (committed ? '已写入长期记忆' : '未写入长期记忆：来源分支或目标已变化、已删除或命中遗忘抑制，请检查后重新整理')
          : (suppress ? '已忽略并加入遗忘抑制' : '已忽略该候选');
      ScaffoldMessenger.of(context)
          .showSnackBar(buildAppSnackBar(content: Text(feedback)));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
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
    final jobsAsync = ref.watch(awaitingApprovalConsolidationJobsProvider);
    return AppSheet(
      title: '自动整理待审批',
      subtitle: '仅批准后的候选会写入加密长期记忆库',
      child: jobsAsync.when(
        loading: () => const Center(child: AppLoadingIndicator()),
        error: (e, _) => Center(
          child: Text(
            e is Failure ? e.userMessage : '读取整理任务失败',
            style: TextStyle(color: qy.err),
          ),
        ),
        data: (jobs) {
          final pending = [
            for (final job in jobs)
              if (job.status == ConsolidationJobStatus.awaitingApproval)
                for (final op in job.pendingOps) (job: job, op: op),
          ];
          if (pending.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  '当前没有待审批的记忆候选。',
                  style: TextStyle(fontSize: 13.5, color: qy.ink2),
                ),
              ),
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.only(bottom: AppSpacing.xl),
            itemCount: pending.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final item = pending[index];
              final op = item.op;
              final busy = _busyOpIds.contains(op.id);
              return Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: qy.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: qy.line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        QiaoyueStatusPill(
                          label: _opKindLabel(op.kind),
                          tone: QiaoyuePillTone.progress,
                          showDot: false,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${op.scopeType.label} · ${op.category.label}',
                          style: TextStyle(fontSize: 12, color: qy.ink2),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      op.content.isNotEmpty ? op.content : (op.targetId ?? '—'),
                      style: TextStyle(
                        fontSize: 14,
                        height: 20 / 14,
                        color: qy.ink,
                      ),
                    ),
                    if (op.reason.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        op.reason,
                        style: TextStyle(fontSize: 12, color: qy.ink2),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        FilledButton(
                          style: AppControlStyle.inkPrimary(
                            context,
                            compact: true,
                          ),
                          onPressed: busy
                              ? null
                              : () =>
                                    _decide(item.job.id, op.id, approve: true),
                          child: const Text('批准写入'),
                        ),
                        OutlinedButton(
                          style: AppControlStyle.secondaryOutlined(
                            context,
                            compact: true,
                          ),
                          onPressed: busy
                              ? null
                              : () =>
                                    _decide(item.job.id, op.id, approve: false),
                          child: const Text('忽略'),
                        ),
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => _decide(
                                  item.job.id,
                                  op.id,
                                  approve: false,
                                  suppress: true,
                                ),
                          style: TextButton.styleFrom(foregroundColor: qy.err),
                          child: const Text('不再提取'),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// 派生摘要查看与一键重建底板。
Future<void> showMemorySummariesSheet(BuildContext context) =>
    showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const _MemorySummariesSheet(),
    );

class _MemorySummariesSheet extends ConsumerStatefulWidget {
  const _MemorySummariesSheet();

  @override
  ConsumerState<_MemorySummariesSheet> createState() =>
      _MemorySummariesSheetState();
}

class _MemorySummariesSheetState extends ConsumerState<_MemorySummariesSheet> {
  bool _rebuilding = false;
  List<MemorySummary>? _summaries;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = await ref.read(memoryRepositoryProvider.future);
    final items = await repo.listSummaries();
    if (mounted) setState(() => _summaries = items);
  }

  Future<void> _rebuildGlobal() async {
    if (_rebuilding) return;
    setState(() => _rebuilding = true);
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final rebuilt = await repo.rebuildDeterministicSummary(
        scopeType: MemoryScopeType.global,
      );
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        buildAppSnackBar(
          content: Text(rebuilt == null ? '暂无可汇总的全局有效记忆' : '已重建全局记忆摘要'),
        ),
      );
    } finally {
      if (mounted) setState(() => _rebuilding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final items = _summaries;
    return AppSheet(
      title: '派生记忆摘要',
      subtitle: '源自明细记忆且带来源版本校验，源条目变更后自动失效',
      footer: OutlinedButton.icon(
        key: const ValueKey('rebuild-global-summary'),
        style: AppControlStyle.secondaryOutlined(context),
        onPressed: _rebuilding ? null : _rebuildGlobal,
        icon: _rebuilding
            ? const AppLoadingIndicator.small()
            : const QiaoyueIcon(QiaoyueIcons.refresh, size: 16),
        label: const Text('重建全局摘要'),
      ),
      child: items == null
          ? const Center(child: AppLoadingIndicator())
          : items.isEmpty
          ? Center(
              child: Text(
                '暂无已生成的派生记忆摘要。',
                style: TextStyle(fontSize: 13.5, color: qy.ink2),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.only(bottom: 16),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final s = items[index];
                return Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: qy.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: qy.line),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${s.scopeType.label} · v${s.version} · 涵盖 ${s.sourceEntryIds.length} 条',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: qy.ink,
                              ),
                            ),
                          ),
                          QiaoyueStatusPill(
                            label: s.valid ? '有效' : '已失效',
                            tone: s.valid
                                ? QiaoyuePillTone.ready
                                : QiaoyuePillTone.warning,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        s.content,
                        style: TextStyle(
                          fontSize: 13,
                          height: 19 / 13,
                          color: qy.ink2,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}

/// 遗忘抑制清单管理底板。
Future<void> showMemorySuppressionsSheet(BuildContext context) =>
    showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const _MemorySuppressionsSheet(),
    );

class _MemorySuppressionsSheet extends ConsumerStatefulWidget {
  const _MemorySuppressionsSheet();

  @override
  ConsumerState<_MemorySuppressionsSheet> createState() =>
      _MemorySuppressionsSheetState();
}

class _MemorySuppressionsSheetState
    extends ConsumerState<_MemorySuppressionsSheet> {
  List<MemorySuppression>? _items;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = await ref.read(memoryRepositoryProvider.future);
    final list = await repo.listSuppressions();
    if (mounted) setState(() => _items = list);
  }

  Future<void> _remove(String id) async {
    final repo = await ref.read(memoryRepositoryProvider.future);
    await repo.deleteSuppression(id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final items = _items;
    return AppSheet(
      title: '遗忘抑制清单',
      subtitle: '自动记忆整理会跳过匹配以下主题的候选记忆',
      child: items == null
          ? const Center(child: AppLoadingIndicator())
          : items.isEmpty
          ? Center(
              child: Text(
                '暂无遗忘抑制记录。',
                style: TextStyle(fontSize: 13.5, color: qy.ink2),
              ),
            )
          : ListView(
              padding: const EdgeInsets.only(bottom: 16),
              children: [
                QiaoyueGroupedCard(
                  children: [
                    for (final item in items)
                      QiaoyueSettingsRow(
                        title: item.topicLabel,
                        subtitle:
                            '${item.scopeType.label} · 关键词 ${item.keywords.take(5).join('、')}',
                        showChevron: false,
                        trailing: TextButton(
                          onPressed: () => _remove(item.id),
                          child: const Text('解除'),
                        ),
                      ),
                  ],
                ),
              ],
            ),
    );
  }
}

/// 记忆变更审计日志底板。
Future<void> showMemoryChangeLogsSheet(BuildContext context) =>
    showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const _MemoryChangeLogsSheet(),
    );

class _MemoryChangeLogsSheet extends ConsumerStatefulWidget {
  const _MemoryChangeLogsSheet();

  @override
  ConsumerState<_MemoryChangeLogsSheet> createState() =>
      _MemoryChangeLogsSheetState();
}

class _MemoryChangeLogsSheetState
    extends ConsumerState<_MemoryChangeLogsSheet> {
  List<MemoryChangeLog>? _logs;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = await ref.read(memoryRepositoryProvider.future);
    final items = await repo.listChangeLogs(limit: 60);
    if (mounted) setState(() => _logs = items);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final logs = _logs;
    return AppSheet(
      title: '记忆变更日志',
      child: logs == null
          ? const Center(child: AppLoadingIndicator())
          : logs.isEmpty
          ? Center(
              child: Text(
                '暂无记忆变更记录。',
                style: TextStyle(fontSize: 13.5, color: qy.ink2),
              ),
            )
          : ListView(
              padding: const EdgeInsets.only(bottom: 16),
              children: [
                QiaoyueGroupedCard(
                  children: [
                    for (final log in logs)
                      QiaoyueSettingsRow(
                        title: '${_actionLabel(log.action)} · ${log.summary}',
                        subtitle:
                            '${log.scopeType.label} · ${log.actor} · '
                            '${log.createdAt.toLocal().month}月${log.createdAt.toLocal().day}日',
                        showChevron: false,
                      ),
                  ],
                ),
              ],
            ),
    );
  }
}

/// 版本化 JSON 导入导出底板。
Future<void> showMemoryImportExportSheet(BuildContext context) =>
    showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const _MemoryImportExportSheet(),
    );

class _MemoryImportExportSheet extends ConsumerStatefulWidget {
  const _MemoryImportExportSheet();

  @override
  ConsumerState<_MemoryImportExportSheet> createState() =>
      _MemoryImportExportSheetState();
}

class _MemoryImportExportSheetState
    extends ConsumerState<_MemoryImportExportSheet> {
  final _importController = TextEditingController();
  bool _busy = false;
  String? _status;

  @override
  void dispose() {
    _importController.dispose();
    super.dispose();
  }

  Future<void> _exportToClipboard() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final json = await repo.exportMemoriesJson();
      await Clipboard.setData(ClipboardData(text: json));
      if (!mounted) return;
      setState(() => _status = '已复制版本化 JSON 到剪贴板（${json.length} 字符）');
    } catch (error) {
      if (!mounted) return;
      setState(() => _status = error is Failure ? error.userMessage : '导出失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importFromText() async {
    if (_busy) return;
    final raw = _importController.text.trim();
    if (raw.isEmpty) {
      setState(() => _status = '粘贴 JSON 内容后再导入');
      return;
    }
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final result = await repo.importMemoriesJson(raw);
      if (!mounted) return;
      final totalSkipped =
          result.skippedCount + result.skippedSuppressionsCount;
      setState(
        () => _status =
            '已导入 ${result.importedCount} 条记忆'
            '${result.importedSuppressionsCount > 0 ? '、${result.importedSuppressionsCount} 条遗忘抑制' : ''}'
            '，跳过重复 $totalSkipped 条'
            '${result.errors.isEmpty ? '' : '，${result.errors.length} 条校验未通过'}',
      );
      if (result.importedCount > 0 || result.importedSuppressionsCount > 0) {
        _importController.clear();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _status = error is Failure ? error.userMessage : '导入失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AppSheet(
      title: '导入与导出',
      subtitle: '格式：phase.memories.v1（含记忆条目与遗忘抑制）',
      child: ListView(
        padding: const EdgeInsets.only(bottom: 20),
        children: [
          FilledButton.icon(
            key: const ValueKey('memory-export-json'),
            style: AppControlStyle.inkPrimary(context),
            onPressed: _busy ? null : _exportToClipboard,
            icon: const QiaoyueIcon(QiaoyueIcons.copy, size: 16),
            label: const Text('导出 JSON 并复制'),
          ),
          const SizedBox(height: 16),
          const QiaoyueFieldLabel('从 JSON 导入'),
          TextField(
            key: const ValueKey('memory-import-json-field'),
            controller: _importController,
            enabled: !_busy,
            minLines: 4,
            maxLines: 8,
            decoration: const InputDecoration(hintText: '粘贴导出的 JSON 内容，自动去重导入'),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            key: const ValueKey('memory-import-json-submit'),
            style: AppControlStyle.secondaryOutlined(context),
            onPressed: _busy ? null : _importFromText,
            icon: const QiaoyueIcon(QiaoyueIcons.importIn, size: 16),
            label: const Text('导入记忆'),
          ),
          if (_status != null) ...[
            const SizedBox(height: 12),
            Text(
              _status!,
              style: TextStyle(fontSize: 13, height: 19 / 13, color: qy.ink2),
            ),
          ],
        ],
      ),
    );
  }
}

String _opKindLabel(ConsolidationCandidateOpKind kind) => kind.label;

String _actionLabel(String action) => switch (action) {
  'create' || 'add' => '新增',
  'update' => '更新',
  'replace' => '替换',
  'merge' => '合并',
  'suppress' => '删除并抑制',
  'delete' => '删除',
  _ => action,
};
