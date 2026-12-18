import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_choice_chip.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_empty_state.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/assistant.dart';
import '../../data/models/memory_consolidation.dart';
import '../../data/models/memory_entry.dart';
import '../../data/models/personalization.dart';
import '../../data/repositories/memory_consolidation_repository.dart';
import '../../data/repositories/memory_governance.dart';
import '../../data/repositories/memory_repository.dart';
import '../../data/repositories/personalization_repository.dart';
import '../chat/chat_controller.dart';
import '../memory/memory_entries_view.dart';
import '../memory/memory_governance_sheets.dart';
import '../memory/memory_history_view.dart';
import '../memory/memory_pending_view.dart';
import 'assistant_memory_policy_page.dart';

/// 助手专属记忆页的三个精简视图。
enum AssistantMemoriesTab {
  entries('记忆'),
  pending('待确认'),
  records('历史与抑制');

  const AssistantMemoriesTab(this.label);

  final String label;

  static AssistantMemoriesTab fromName(String? raw) =>
      values.where((v) => v.name == raw).firstOrNull ?? entries;
}

enum _AssistantRecordSubTab {
  history('变更历史'),
  suppressions('不再记住');

  const _AssistantRecordSubTab(this.label);

  final String label;
}

/// 单个助手专属记忆管理页（路由 `/assistants/:id/memories`）：
/// 聚焦该助手的专属记忆条目、结构化摘要、待确认建议以及变更历史与遗忘抑制，
/// 新增记忆默认锁定归属当前助手，零多余全局作用域切换。
///
/// 职责边界：
/// - 输入：目标助手 ID [assistantId] 与可选初始标签 [initialTab]；
/// - 输出：按该助手过滤的记忆管理界面与空态策略联动入口；
/// - 副作用：委托记忆仓储读写该助手记忆并支持一键重建助手摘要。
class AssistantMemoriesPage extends ConsumerStatefulWidget {
  const AssistantMemoriesPage({
    required this.assistantId,
    this.initialTab,
    super.key,
  });

  final String assistantId;
  final AssistantMemoriesTab? initialTab;

  @override
  ConsumerState<AssistantMemoriesPage> createState() =>
      _AssistantMemoriesPageState();
}

class _AssistantMemoriesPageState extends ConsumerState<AssistantMemoriesPage> {
  late AssistantMemoriesTab _activeTab =
      widget.initialTab ?? AssistantMemoriesTab.entries;
  _AssistantRecordSubTab _recordSubTab = _AssistantRecordSubTab.history;
  bool _rebuildingSummary = false;

  @override
  void didUpdateWidget(AssistantMemoriesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialTab != null &&
        widget.initialTab != oldWidget.initialTab) {
      _activeTab = widget.initialTab!;
    }
  }

  void _openAddMemory(Assistant assistant) {
    showAppDialog<void>(
      context: context,
      builder: (_) => MemoryEditor(
        initialScopeType: MemoryScopeType.assistant,
        initialOwnerId: assistant.id,
        lockScope: true,
      ),
    );
  }

  Future<void> _rebuildSummary(Assistant assistant) async {
    if (_rebuildingSummary) return;
    setState(() => _rebuildingSummary = true);
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final rebuilt = await repo.rebuildDeterministicSummary(
        scopeType: MemoryScopeType.assistant,
        ownerId: assistant.id,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              rebuilt == null ? '暂无可汇总的有效专属记忆' : '已重建「${assistant.name}」摘要',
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
      if (mounted) setState(() => _rebuildingSummary = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final assistantsAsync = ref.watch(assistantsProvider);
    final assistant = assistantsAsync.value
        ?.where((a) => a.id == widget.assistantId)
        .firstOrNull;
    final memories = ref.watch(memoriesProvider).value ?? const [];
    final assistantEntries = [
      for (final m in memories)
        if (m.scopeType == MemoryScopeType.assistant &&
            (m.ownerId ?? m.assistantId) == widget.assistantId)
          m,
    ];
    final now = DateTime.now();
    final activeCount = assistantEntries
        .where((m) => m.enabled && !m.isExpiredAt(now))
        .length;
    final awaitingJobs =
        ref.watch(awaitingApprovalConsolidationJobsProvider).value ?? const [];
    var pendingCount = 0;
    for (final job in awaitingJobs) {
      if (job.status != ConsolidationJobStatus.awaitingApproval) continue;
      for (final op in job.pendingOps) {
        if (op.scopeType == MemoryScopeType.assistant &&
            op.ownerId == widget.assistantId) {
          pendingCount++;
        }
      }
    }

    return AppScaffold(
      title: '专属记忆',
      subtitle: assistant?.name,
      actions: [
        if (assistant != null)
          IconButton(
            key: const ValueKey('assistant-add-memory'),
            tooltip: '添加专属记忆',
            icon: const QiaoyueIcon(QiaoyueIcons.add),
            onPressed: () => _openAddMemory(assistant),
          ),
      ],
      body: assistantsAsync.when(
        skipLoadingOnReload: true,
        loading: () => const Center(child: AppLoadingIndicator()),
        error: (error, _) => AppEmptyState(
          icon: QiaoyueIcons.error,
          title: '无法读取助手',
          message: error is Failure ? error.userMessage : '读取失败。',
        ),
        data: (_) {
          if (assistant == null) {
            return const AppEmptyState(
              icon: QiaoyueIcons.assistant,
              title: '助手已不存在',
              message: '返回助手列表查看其余助手。',
            );
          }

          final global =
              ref.watch(personalizationSettingsProvider).value ??
              const GlobalPersonalizationSettings();
          final effective = resolveEffectiveContextPolicy(
            global: global,
            assistantPolicy: assistant.resolvedContextPolicy,
            legacyAssistantMemoryScope: assistant.memoryScope,
            hasProject: true,
          );
          final memoryRestricted =
              !effective.personalizationEnabled ||
              effective.memoryReadScope == MemoryAccessScope.none ||
              effective.memoryWriteDisabled;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: QiaoyueSegmentedControl<AssistantMemoriesTab>(
                  key: const ValueKey('assistant-memories-tab-segmented'),
                  value: _activeTab,
                  options: [
                    (
                      value: AssistantMemoriesTab.entries,
                      label: assistantEntries.isEmpty
                          ? '记忆'
                          : '记忆 (${assistantEntries.length})',
                    ),
                    (
                      value: AssistantMemoriesTab.pending,
                      label: pendingCount > 0 ? '待确认 ($pendingCount)' : '待确认',
                    ),
                    const (value: AssistantMemoriesTab.records, label: '历史与抑制'),
                  ],
                  onChanged: (next) => setState(() => _activeTab = next),
                ),
              ),
              Divider(height: 1, thickness: 1, color: qy.line),
              Expanded(
                child: switch (_activeTab) {
                  AssistantMemoriesTab.entries => MemoryEntriesView(
                    pendingApprovals: pendingCount,
                    dreamingRunning: false,
                    queuedJobs: 0,
                    lockedScopeType: MemoryScopeType.assistant,
                    lockedOwnerId: assistant.id,
                    topHeader: activeCount > 0
                        ? _AssistantSummarySection(
                            assistant: assistant,
                            activeEntryCount: activeCount,
                            rebuilding: _rebuildingSummary,
                            onRebuild: () =>
                                unawaited(_rebuildSummary(assistant)),
                          )
                        : null,
                    emptyStateBuilder: (context) => AppEmptyState(
                      icon: QiaoyueIcons.memory,
                      title: '还没有专属记忆',
                      message: memoryRestricted
                          ? '当前助手的记忆策略已关闭或禁止写入，可调整策略，或直接手动添加。'
                          : '手动添加，或在开启自动更新后由对话自动沉淀。',
                      action: Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        alignment: WrapAlignment.center,
                        children: [
                          FilledButton.icon(
                            key: const ValueKey('assistant-empty-add-memory'),
                            style: AppControlStyle.inkPrimary(
                              context,
                              compact: true,
                            ),
                            onPressed: () => _openAddMemory(assistant),
                            icon: const QiaoyueIcon(QiaoyueIcons.add, size: 16),
                            label: const Text('添加专属记忆'),
                          ),
                          if (memoryRestricted)
                            OutlinedButton.icon(
                              key: const ValueKey(
                                'assistant-empty-open-policy',
                              ),
                              style: AppControlStyle.secondaryOutlined(
                                context,
                                compact: true,
                              ),
                              onPressed: () => openAssistantMemoryPolicyPage(
                                context,
                                assistantId: assistant.id,
                              ),
                              icon: const QiaoyueIcon(
                                QiaoyueIcons.toolRules,
                                size: 15,
                              ),
                              label: const Text('调整记忆策略'),
                            ),
                        ],
                      ),
                    ),
                    onOpenPending: () => setState(
                      () => _activeTab = AssistantMemoriesTab.pending,
                    ),
                    onOpenActivity: () => setState(
                      () => _activeTab = AssistantMemoriesTab.records,
                    ),
                  ),
                  AssistantMemoriesTab.pending => MemoryPendingView(
                    filterScopeType: MemoryScopeType.assistant,
                    filterOwnerId: assistant.id,
                  ),
                  AssistantMemoriesTab.records => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                        child: Row(
                          children: [
                            for (final sub
                                in _AssistantRecordSubTab.values) ...[
                              if (sub != _AssistantRecordSubTab.values.first)
                                const SizedBox(width: 8),
                              AppChoiceChip(
                                key: ValueKey(
                                  'assistant-memory-subtab-${sub.name}',
                                ),
                                label: sub.label,
                                selected: _recordSubTab == sub,
                                onSelected: (_) =>
                                    setState(() => _recordSubTab = sub),
                              ),
                            ],
                          ],
                        ),
                      ),
                      Expanded(
                        child: switch (_recordSubTab) {
                          _AssistantRecordSubTab.history => MemoryHistoryView(
                            filterScopeType: MemoryScopeType.assistant,
                            filterOwnerId: assistant.id,
                          ),
                          _AssistantRecordSubTab.suppressions =>
                            MemorySuppressionsView(
                              filterScopeType: MemoryScopeType.assistant,
                              filterOwnerId: assistant.id,
                            ),
                        },
                      ),
                    ],
                  ),
                },
              ),
            ],
          );
        },
      ),
    );
  }
}

class _AssistantSummarySection extends ConsumerWidget {
  const _AssistantSummarySection({
    required this.assistant,
    required this.activeEntryCount,
    required this.rebuilding,
    required this.onRebuild,
  });

  final Assistant assistant;
  final int activeEntryCount;
  final bool rebuilding;
  final VoidCallback onRebuild;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final repoAsync = ref.watch(memoryRepositoryProvider);
    final repo = repoAsync.asData?.value;
    if (repo == null) return const SizedBox.shrink();

    final scopeKey = memorySummaryScopeKey(
      MemoryScopeType.assistant,
      assistant.id,
    );

    return StreamBuilder<List<MemorySummary>>(
      stream: repo.watchSummaries(),
      builder: (context, snapshot) {
        final summaries = snapshot.data ?? const <MemorySummary>[];
        final summary = summaries
            .where((s) => s.effectiveScopeKey == scopeKey)
            .firstOrNull;
        final hasSummary = summary != null && summary.content.trim().isNotEmpty;
        final statusLabel = !hasSummary
            ? '未生成'
            : (summary.valid ? '有效' : '已失效');
        final statusTone = !hasSummary
            ? QiaoyuePillTone.neutral
            : (summary.valid ? QiaoyuePillTone.ready : QiaoyuePillTone.warning);

        return Container(
          key: const ValueKey('assistant-memory-summary-card'),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: qy.surface,
            borderRadius: AppRadius.panelAll,
            border: Border.all(color: qy.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  QiaoyueIcon(QiaoyueIcons.summarize, size: 16, color: qy.ink2),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '助手记忆摘要',
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 19 / 13.5,
                        fontWeight: FontWeight.w600,
                        color: qy.ink,
                      ),
                    ),
                  ),
                  QiaoyueStatusPill(
                    label: statusLabel,
                    tone: statusTone,
                    showDot: false,
                  ),
                  const SizedBox(width: 6),
                  InkWell(
                    key: const ValueKey('assistant-rebuild-summary'),
                    borderRadius: AppRadius.tagAll,
                    onTap: rebuilding ? null : onRebuild,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (rebuilding)
                            const SizedBox(
                              width: 12,
                              height: 12,
                              child: AppLoadingIndicator.small(),
                            )
                          else
                            QiaoyueIcon(
                              QiaoyueIcons.refresh,
                              size: 13,
                              color: qy.accent,
                            ),
                          const SizedBox(width: 4),
                          Text(
                            '重建',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: rebuilding ? qy.ink2 : qy.accent,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (summary != null && summary.structuredItems.isNotEmpty) ...[
                for (
                  var i = 0;
                  i < summary.structuredItems.take(6).length;
                  i++
                ) ...[
                  if (i > 0) const SizedBox(height: 4),
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '[${summary.structuredItems[i].topic}] ',
                          style: TextStyle(
                            fontSize: 13,
                            height: 19 / 13,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                        TextSpan(
                          text: summary.structuredItems[i].text,
                          style: TextStyle(
                            fontSize: 13,
                            height: 19 / 13,
                            color: qy.ink3,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ] else if (hasSummary) ...[
                Text(
                  summary.content,
                  style: TextStyle(
                    fontSize: 13,
                    height: 19 / 13,
                    color: qy.ink3,
                  ),
                ),
              ] else ...[
                Text(
                  '已有 $activeEntryCount 条有效专属记忆，点右上角「重建」生成摘要。',
                  style: TextStyle(
                    fontSize: 13,
                    height: 19 / 13,
                    color: qy.ink2,
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
