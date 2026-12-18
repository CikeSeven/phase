import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import '../../data/models/memory_entry.dart';
import '../../data/repositories/memory_governance.dart';
import '../../data/repositories/memory_repository.dart';
import '../chat/chat_controller.dart';
import '../projects/project_providers.dart';
import 'memory_consolidation_records_sheet.dart';
import 'memory_history_view.dart';
import 'memory_pending_view.dart';
import 'memory_ui_helpers.dart';

export 'memory_ui_helpers.dart' show memoryActionLabel, memoryActorLabel;

/// 记忆治理入口菜单底板（保留供外部兼容调用）。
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
    scrollableChild: false,
    child: Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: QiaoyueGroupedCard(
        children: [
          QiaoyueSettingsRow(
            key: const ValueKey('memory-gov-consolidation-records'),
            icon: QiaoyueIcons.logs,
            title: '后台活动',
            subtitle: dreamingRunning
                ? '正在整理记忆'
                : stats != null && stats.totalJobs > 0
                ? '完成 ${stats.completedJobs} · 失败 ${stats.failedJobs} · 待审 ${stats.pendingCandidateOps} 条'
                : '暂无整理记录',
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
            title: '待确认建议',
            subtitle: pendingApprovalCount > 0
                ? '$pendingApprovalCount 条待处理'
                : '无待处理建议',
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
            title: '结构化摘要',
            subtitle: '按全局、助手与项目查看或重建',
            onTap: () {
              Navigator.pop(sheetContext);
              showMemorySummariesSheet(context);
            },
          ),
          QiaoyueSettingsRow(
            key: const ValueKey('memory-gov-suppressions'),
            icon: QiaoyueIcons.hide,
            title: '不再记住的内容',
            subtitle: '查看或解除遗忘抑制规则',
            onTap: () {
              Navigator.pop(sheetContext);
              showMemorySuppressionsSheet(context);
            },
          ),
          QiaoyueSettingsRow(
            key: const ValueKey('memory-gov-logs'),
            icon: QiaoyueIcons.history,
            title: '记忆历史与撤销',
            subtitle: '查看差异、单次或批次撤销及清除副本',
            onTap: () {
              Navigator.pop(sheetContext);
              showMemoryChangeLogsSheet(context);
            },
          ),
          QiaoyueSettingsRow(
            key: const ValueKey('memory-gov-import-export'),
            icon: QiaoyueIcons.exportOut,
            title: '导入与导出',
            subtitle: 'JSON 备份与恢复',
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

/// 待确认建议底板。
Future<void> showPendingConsolidationSheet(BuildContext context) =>
    showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const AppSheet(
        title: '待确认建议',
        child: MemoryPendingView(inSheet: true),
      ),
    );

/// 全作用域摘要底板。
Future<void> showMemorySummariesSheet(BuildContext context) =>
    showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const AppSheet(
        title: '结构化摘要',
        child: MemorySummariesAndDataView(
          inSheet: true,
          showImportExport: false,
        ),
      ),
    );

/// 不再记住的内容（遗忘抑制）底板。
Future<void> showMemorySuppressionsSheet(BuildContext context) =>
    showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const AppSheet(
        title: '不再记住的内容',
        child: MemorySuppressionsView(inSheet: true),
      ),
    );

/// 记忆历史与撤销底板。
Future<void> showMemoryChangeLogsSheet(BuildContext context) =>
    showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const AppSheet(
        title: '记忆历史与撤销',
        child: MemoryHistoryView(inSheet: true),
      ),
    );

/// 版本化 JSON 导入导出底板。
Future<void> showMemoryImportExportSheet(BuildContext context) =>
    showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const AppSheet(
        title: '导入与导出',
        child: MemorySummariesAndDataView(inSheet: true, showSummaries: false),
      ),
    );

/// 视图 4：不再记住的内容（遗忘抑制规则）。
class MemorySuppressionsView extends ConsumerStatefulWidget {
  const MemorySuppressionsView({
    super.key,
    this.inSheet = false,
    this.filterScopeType,
    this.filterOwnerId,
  });

  final bool inSheet;
  final MemoryScopeType? filterScopeType;
  final String? filterOwnerId;

  @override
  ConsumerState<MemorySuppressionsView> createState() =>
      _MemorySuppressionsViewState();
}

class _MemorySuppressionsViewState
    extends ConsumerState<MemorySuppressionsView> {
  final _busyIds = <String>{};

  Future<void> _remove(MemorySuppression item) async {
    if (_busyIds.contains(item.id)) return;
    setState(() => _busyIds.add(item.id));
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      await repo.deleteSuppression(item.id);
      await syncMemoryMutationSideEffects(
        ref,
        notifyPrivacyOrPermissionChanged: true,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(content: Text('已解除「${item.topicLabel}」的遗忘抑制')),
        );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '解除抑制规则失败'),
          ),
        );
    } finally {
      if (mounted) setState(() => _busyIds.remove(item.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final repoAsync = ref.watch(memoryRepositoryProvider);
    final assistants = ref.watch(assistantsProvider).value ?? const [];
    final projects = ref.watch(projectsProvider).value ?? const [];
    final assistantNames = {for (final a in assistants) a.id: a.name};
    final projectNames = {for (final p in projects) p.id: p.name};
    final hPad = widget.inSheet ? 0.0 : 16.0;

    return repoAsync.when(
      loading: () => const Center(child: AppLoadingIndicator()),
      error: (e, _) => Center(
        child: Text(
          e is Failure ? e.userMessage : '读取抑制规则失败',
          style: TextStyle(color: qy.err),
        ),
      ),
      data: (repo) => StreamBuilder<List<MemorySuppression>>(
        stream: repo.watchSuppressions(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting &&
              !snapshot.hasData) {
            return const Center(child: AppLoadingIndicator());
          }
          final rawItems = snapshot.data ?? const <MemorySuppression>[];
          final items = widget.filterScopeType == null
              ? rawItems
              : [
                  for (final s in rawItems)
                    if (s.scopeType == widget.filterScopeType &&
                        (widget.filterOwnerId == null ||
                            s.ownerId == widget.filterOwnerId))
                      s,
                ];
          if (items.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  '暂无遗忘抑制规则',
                  style: TextStyle(fontSize: 14, color: qy.ink2),
                ),
              ),
            );
          }
          return ListView(
            padding: EdgeInsets.fromLTRB(hPad, 8, hPad, AppSpacing.xl),
            children: [
              QiaoyueGroupedCard(
                children: [
                  for (final item in items)
                    QiaoyueSettingsRow(
                      key: ValueKey('suppression-${item.id}'),
                      title: item.topicLabel,
                      subtitle: [
                        resolveMemoryScopeLabel(
                          item.scopeType,
                          item.ownerId,
                          assistantNames: assistantNames,
                          projectNames: projectNames,
                        ),
                        if (item.keywords.isNotEmpty)
                          item.keywords.take(5).join('、'),
                        formatMemoryShortDate(item.createdAt),
                      ].join(' · '),
                      showChevron: false,
                      trailing: TextButton(
                        onPressed: _busyIds.contains(item.id)
                            ? null
                            : () => _remove(item),
                        child: const Text('解除'),
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

typedef _SummaryScopeTarget = ({
  MemoryScopeType scopeType,
  String? ownerId,
  String label,
  String scopeKey,
  int activeEntryCount,
});

/// 视图 6：全作用域（全局 / 助手 / 项目）结构化摘要与 JSON 导入导出。
class MemorySummariesAndDataView extends ConsumerStatefulWidget {
  const MemorySummariesAndDataView({
    super.key,
    this.inSheet = false,
    this.showSummaries = true,
    this.showImportExport = true,
  });

  final bool inSheet;
  final bool showSummaries;
  final bool showImportExport;

  @override
  ConsumerState<MemorySummariesAndDataView> createState() =>
      _MemorySummariesAndDataViewState();
}

class _MemorySummariesAndDataViewState
    extends ConsumerState<MemorySummariesAndDataView> {
  final _importController = TextEditingController();
  final _rebuildingKeys = <String>{};
  bool _rebuildingAll = false;
  bool _ioBusy = false;
  String? _ioStatus;

  @override
  void dispose() {
    _importController.dispose();
    super.dispose();
  }

  Future<void> _rebuildScope(_SummaryScopeTarget target) async {
    if (_rebuildingAll || _rebuildingKeys.contains(target.scopeKey)) return;
    setState(() => _rebuildingKeys.add(target.scopeKey));
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final rebuilt = await repo.rebuildDeterministicSummary(
        scopeType: target.scopeType,
        ownerId: target.ownerId,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              rebuilt == null
                  ? '「${target.label}」暂无可汇总的有效记忆'
                  : '已重建「${target.label}」摘要',
            ),
          ),
        );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '重建摘要失败'),
          ),
        );
    } finally {
      if (mounted) setState(() => _rebuildingKeys.remove(target.scopeKey));
    }
  }

  Future<void> _rebuildAll(List<_SummaryScopeTarget> targets) async {
    if (_rebuildingAll || targets.isEmpty) return;
    setState(() => _rebuildingAll = true);
    var rebuiltCount = 0;
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      for (final target in targets) {
        final summary = await repo.rebuildDeterministicSummary(
          scopeType: target.scopeType,
          ownerId: target.ownerId,
        );
        if (summary != null) rebuiltCount++;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              rebuiltCount > 0 ? '已重建 $rebuiltCount 个作用域的摘要' : '暂无可汇总的有效记忆',
            ),
          ),
        );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '重建全部摘要失败'),
          ),
        );
    } finally {
      if (mounted) setState(() => _rebuildingAll = false);
    }
  }

  Future<void> _exportToClipboard() async {
    if (_ioBusy) return;
    setState(() {
      _ioBusy = true;
      _ioStatus = null;
    });
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final json = await repo.exportMemoriesJson();
      await Clipboard.setData(ClipboardData(text: json));
      if (!mounted) return;
      setState(() => _ioStatus = '已复制 JSON 到剪贴板（${json.length} 字符，不含撤销副本）');
    } catch (error) {
      if (!mounted) return;
      setState(() => _ioStatus = error is Failure ? error.userMessage : '导出失败');
    } finally {
      if (mounted) setState(() => _ioBusy = false);
    }
  }

  Future<void> _importFromText() async {
    if (_ioBusy) return;
    final raw = _importController.text.trim();
    if (raw.isEmpty) {
      setState(() => _ioStatus = '粘贴 JSON 内容后再导入');
      return;
    }
    setState(() {
      _ioBusy = true;
      _ioStatus = null;
    });
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final result = await repo.importMemoriesJson(
        raw,
        respectSuppressions: true,
      );
      if (!mounted) return;
      final parts = <String>[
        '已导入 ${result.importedCount} 条记忆',
        if (result.importedSuppressionsCount > 0)
          '${result.importedSuppressionsCount} 条抑制规则',
        if (result.skippedSuppressedCount > 0)
          '命中遗忘抑制跳过 ${result.skippedSuppressedCount} 条',
        if (result.skippedCount -
                result.skippedSuppressedCount +
                result.skippedSuppressionsCount >
            0)
          '跳过重复 ${result.skippedCount - result.skippedSuppressedCount + result.skippedSuppressionsCount} 条',
        if (result.errors.isNotEmpty) '${result.errors.length} 条格式无效',
      ];
      setState(() => _ioStatus = parts.join(' · '));
      if (result.importedCount > 0 || result.importedSuppressionsCount > 0) {
        _importController.clear();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _ioStatus = error is Failure ? error.userMessage : '导入失败');
    } finally {
      if (mounted) setState(() => _ioBusy = false);
    }
  }

  List<_SummaryScopeTarget> _collectScopeTargets({
    required List<MemoryEntry> entries,
    required List<MemorySummary> summaries,
    required Map<String, String> assistantNames,
    required Map<String, String> projectNames,
  }) {
    final now = DateTime.now();
    final activeCountByKey = <String, int>{};
    final targetMeta = <String, (MemoryScopeType, String?)>{
      memorySummaryScopeKey(MemoryScopeType.global, null): (
        MemoryScopeType.global,
        null,
      ),
    };

    for (final entry in entries) {
      final owner = entry.scopeType == MemoryScopeType.global
          ? null
          : (entry.ownerId ?? entry.assistantId)?.trim();
      if (entry.scopeType != MemoryScopeType.global &&
          (owner == null || owner.isEmpty)) {
        continue;
      }
      final key = memorySummaryScopeKey(entry.scopeType, owner);
      targetMeta.putIfAbsent(key, () => (entry.scopeType, owner));
      if (entry.enabled && !entry.isExpiredAt(now)) {
        activeCountByKey[key] = (activeCountByKey[key] ?? 0) + 1;
      }
    }

    for (final summary in summaries) {
      final owner = summary.scopeType == MemoryScopeType.global
          ? null
          : summary.ownerId?.trim();
      if (summary.scopeType != MemoryScopeType.global &&
          (owner == null || owner.isEmpty)) {
        continue;
      }
      final key = memorySummaryScopeKey(summary.scopeType, owner);
      targetMeta.putIfAbsent(key, () => (summary.scopeType, owner));
    }

    final targets = <_SummaryScopeTarget>[
      for (final item in targetMeta.entries)
        (
          scopeType: item.value.$1,
          ownerId: item.value.$2,
          label: resolveMemoryScopeLabel(
            item.value.$1,
            item.value.$2,
            assistantNames: assistantNames,
            projectNames: projectNames,
          ),
          scopeKey: item.key,
          activeEntryCount: activeCountByKey[item.key] ?? 0,
        ),
    ];

    targets.sort((a, b) {
      final scopeOrder = a.scopeType.index.compareTo(b.scopeType.index);
      if (scopeOrder != 0) return scopeOrder;
      return a.label.compareTo(b.label);
    });
    return targets;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final repoAsync = ref.watch(memoryRepositoryProvider);
    final entries = ref.watch(memoriesProvider).value ?? const [];
    final assistants = ref.watch(assistantsProvider).value ?? const [];
    final projects = ref.watch(projectsProvider).value ?? const [];
    final assistantNames = {for (final a in assistants) a.id: a.name};
    final projectNames = {for (final p in projects) p.id: p.name};
    final hPad = widget.inSheet ? 0.0 : 16.0;

    return repoAsync.when(
      loading: () => const Center(child: AppLoadingIndicator()),
      error: (e, _) => Center(
        child: Text(
          e is Failure ? e.userMessage : '读取记忆数据失败',
          style: TextStyle(color: qy.err),
        ),
      ),
      data: (repo) => StreamBuilder<List<MemorySummary>>(
        stream: repo.watchSummaries(),
        builder: (context, snapshot) {
          final summaries = snapshot.data ?? const <MemorySummary>[];
          final summaryByKey = {
            for (final s in summaries) s.effectiveScopeKey: s,
          };
          final targets = _collectScopeTargets(
            entries: entries,
            summaries: summaries,
            assistantNames: assistantNames,
            projectNames: projectNames,
          );

          return ListView(
            padding: EdgeInsets.fromLTRB(hPad, 8, hPad, AppSpacing.xl),
            children: [
              if (widget.showSummaries) ...[
                QiaoyueSectionHeader(
                  title: '全作用域摘要（${targets.length}）',
                  trailing: TextButton(
                    key: const ValueKey('rebuild-all-summaries'),
                    onPressed: _rebuildingAll
                        ? null
                        : () => _rebuildAll(targets),
                    child: _rebuildingAll
                        ? const AppLoadingIndicator.small()
                        : const Text('全部重建'),
                  ),
                ),
                const SizedBox(height: 8),
                for (var i = 0; i < targets.length; i++) ...[
                  if (i > 0) const SizedBox(height: 10),
                  _ScopeSummaryCard(
                    target: targets[i],
                    summary: summaryByKey[targets[i].scopeKey],
                    rebuilding:
                        _rebuildingAll ||
                        _rebuildingKeys.contains(targets[i].scopeKey),
                    onRebuild: () => _rebuildScope(targets[i]),
                  ),
                ],
              ],
              if (widget.showSummaries && widget.showImportExport)
                const SizedBox(height: 22),
              if (widget.showImportExport) ...[
                const QiaoyueSectionHeader(title: 'JSON 导入与导出'),
                const SizedBox(height: 8),
                FilledButton.icon(
                  key: const ValueKey('memory-export-json'),
                  style: AppControlStyle.inkPrimary(context),
                  onPressed: _ioBusy ? null : _exportToClipboard,
                  icon: const QiaoyueIcon(QiaoyueIcons.copy, size: 16),
                  label: const Text('导出 JSON 并复制'),
                ),
                const SizedBox(height: 14),
                const QiaoyueFieldLabel('从 JSON 导入'),
                TextField(
                  key: const ValueKey('memory-import-json-field'),
                  controller: _importController,
                  enabled: !_ioBusy,
                  minLines: 4,
                  maxLines: 8,
                  decoration: const InputDecoration(
                    hintText: '粘贴导出的 phase.memories.v1 JSON，自动去重并校验遗忘抑制',
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  key: const ValueKey('memory-import-json-submit'),
                  style: AppControlStyle.secondaryOutlined(context),
                  onPressed: _ioBusy ? null : _importFromText,
                  icon: const QiaoyueIcon(QiaoyueIcons.importIn, size: 16),
                  label: const Text('导入记忆'),
                ),
                if (_ioStatus != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _ioStatus!,
                    style: TextStyle(
                      fontSize: 13,
                      height: 19 / 13,
                      color: qy.ink2,
                    ),
                  ),
                ],
              ],
            ],
          );
        },
      ),
    );
  }
}

class _ScopeSummaryCard extends StatelessWidget {
  const _ScopeSummaryCard({
    required this.target,
    required this.summary,
    required this.rebuilding,
    required this.onRebuild,
  });

  final _SummaryScopeTarget target;
  final MemorySummary? summary;
  final bool rebuilding;
  final VoidCallback onRebuild;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final hasSummary = summary != null && summary!.content.trim().isNotEmpty;
    final statusLabel = !hasSummary ? '未生成' : (summary!.valid ? '有效' : '已失效');
    final statusTone = !hasSummary
        ? QiaoyuePillTone.neutral
        : (summary!.valid ? QiaoyuePillTone.ready : QiaoyuePillTone.warning);

    return Container(
      key: ValueKey('scope-summary-${target.scopeKey}'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.panelAll,
        border: Border.all(color: qy.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  target.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14.5,
                    height: 20 / 14.5,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              QiaoyueStatusPill(label: statusLabel, tone: statusTone),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            [
              '有效记忆 ${target.activeEntryCount} 条',
              if (summary != null) 'v${summary!.version}',
              if (summary != null) '涵盖 ${summary!.sourceEntryIds.length} 条',
            ].join(' · '),
            style: TextStyle(
              fontSize: 12,
              height: 17 / 12,
              color: qy.ink2,
              fontFeatures: QiaoyueTypography.tabularFeatures,
            ),
          ),
          const SizedBox(height: 8),
          if (summary != null && summary!.structuredItems.isNotEmpty) ...[
            for (var i = 0; i < summary!.structuredItems.length; i++) ...[
              if (i > 0) const SizedBox(height: 4),
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: '[${summary!.structuredItems[i].topic}] ',
                      style: TextStyle(
                        fontSize: 13,
                        height: 19 / 13,
                        fontWeight: FontWeight.w600,
                        color: qy.ink,
                      ),
                    ),
                    TextSpan(
                      text: summary!.structuredItems[i].text,
                      style: TextStyle(
                        fontSize: 13,
                        height: 19 / 13,
                        color: qy.ink3,
                      ),
                    ),
                    if (summary!.structuredItems[i].condition != null &&
                        summary!.structuredItems[i].condition!.isNotEmpty)
                      TextSpan(
                        text: '（${summary!.structuredItems[i].condition}）',
                        style: TextStyle(
                          fontSize: 12,
                          height: 18 / 12,
                          color: qy.ink2,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ] else if (hasSummary) ...[
            Text(
              summary!.content,
              style: TextStyle(fontSize: 13, height: 19 / 13, color: qy.ink3),
            ),
          ] else ...[
            Text(
              target.activeEntryCount > 0 ? '尚未生成摘要，可立即重建' : '暂无有效记忆',
              style: TextStyle(fontSize: 13, height: 19 / 13, color: qy.ink2),
            ),
          ],
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton.icon(
              key: ValueKey('rebuild-summary-${target.scopeKey}'),
              style: AppControlStyle.secondaryOutlined(context, compact: true),
              onPressed: rebuilding || target.activeEntryCount == 0
                  ? null
                  : onRebuild,
              icon: rebuilding
                  ? const AppLoadingIndicator.small()
                  : const QiaoyueIcon(QiaoyueIcons.refresh, size: 14),
              label: const Text('重建摘要'),
            ),
          ),
        ],
      ),
    );
  }
}
