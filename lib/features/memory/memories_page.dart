import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/icons/icons.dart';
import '../../data/models/memory_entry.dart';
import '../../data/repositories/memory_consolidation_repository.dart';
import '../../data/repositories/memory_repository.dart';
import 'dreaming/dreaming_scheduler.dart';
import 'memory_consolidation_records_sheet.dart';
import 'memory_entries_view.dart';
import 'memory_governance_sheets.dart';
import 'memory_history_view.dart';
import 'memory_pending_view.dart';

export 'memory_entries_view.dart' show MemoryEditor;

/// 记忆管理统一枢纽的 6 个视图。
enum MemoryHubTab {
  entries('记忆条目', QiaoyueIcons.memory),
  pending('待确认', QiaoyueIcons.awaitConfirm),
  history('历史与撤销', QiaoyueIcons.history),
  suppressions('不再记住', QiaoyueIcons.hide),
  activity('后台活动', QiaoyueIcons.logs),
  summariesAndData('摘要与数据', QiaoyueIcons.summarize);

  const MemoryHubTab(this.label, this.icon);

  final String label;
  final QiaoyueIconData icon;

  static MemoryHubTab fromName(String? raw) =>
      values.where((v) => v.name == raw).firstOrNull ?? entries;
}

/// 巧月长期记忆统一管理枢纽：整合记忆条目、待确认建议、历史与撤销、不再记住、后台活动及全作用域摘要与导入导出。
///
/// 职责边界：
/// - 输入：可选初始标签 [initialTab] 与初始作用域筛选 [initialScopeType] / [initialOwnerId]；
/// - 输出：切换呈现 6 大记忆治理视图并提供默认跟随当前作用域的新增记忆入口；
/// - 副作用：委托各子视图读写记忆库并同步向量与调试状态。
class MemoriesPage extends ConsumerStatefulWidget {
  const MemoriesPage({
    super.key,
    this.initialTab,
    this.initialScopeType,
    this.initialOwnerId,
  });

  final MemoryHubTab? initialTab;
  final MemoryScopeType? initialScopeType;
  final String? initialOwnerId;

  @override
  ConsumerState<MemoriesPage> createState() => _MemoriesPageState();
}

class _MemoriesPageState extends ConsumerState<MemoriesPage> {
  late MemoryHubTab _activeTab = widget.initialTab ?? MemoryHubTab.entries;
  late MemoryScopeType? _activeScopeType = widget.initialScopeType;
  late String? _activeOwnerId = widget.initialOwnerId;

  @override
  void didUpdateWidget(MemoriesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialTab != null &&
        widget.initialTab != oldWidget.initialTab) {
      _activeTab = widget.initialTab!;
    }
    if (widget.initialScopeType != oldWidget.initialScopeType ||
        widget.initialOwnerId != oldWidget.initialOwnerId) {
      _activeScopeType = widget.initialScopeType;
      _activeOwnerId = widget.initialOwnerId;
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final entriesCount = ref.watch(memoriesProvider).value?.length;
    final stats = ref.watch(memoryConsolidationStatsProvider).value;
    final dreamingRunning =
        ref.watch(isDreamingRunningProvider) || (stats?.activeJobs ?? 0) > 0;
    final pendingApprovals = stats?.pendingCandidateOps ?? 0;

    return AppScaffold(
      title: '长期记忆',
      actions: [
        IconButton(
          tooltip: '添加记忆',
          icon: const QiaoyueIcon(QiaoyueIcons.add),
          onPressed: () => showAppDialog<void>(
            context: context,
            builder: (_) => MemoryEditor(
              initialScopeType: _activeScopeType,
              initialOwnerId: _activeOwnerId,
            ),
          ),
        ),
      ],
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
            child: SingleChildScrollView(
              key: const ValueKey('memories-hub-tab-strip'),
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < MemoryHubTab.values.length; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    _MemoryHubTabChip(
                      tab: MemoryHubTab.values[i],
                      selected: _activeTab == MemoryHubTab.values[i],
                      badgeCount: switch (MemoryHubTab.values[i]) {
                        MemoryHubTab.entries => entriesCount,
                        MemoryHubTab.pending =>
                          pendingApprovals > 0 ? pendingApprovals : null,
                        _ => null,
                      },
                      highlightBadge:
                          MemoryHubTab.values[i] == MemoryHubTab.pending &&
                          pendingApprovals > 0,
                      activeDot:
                          MemoryHubTab.values[i] == MemoryHubTab.activity &&
                          dreamingRunning,
                      onTap: () =>
                          setState(() => _activeTab = MemoryHubTab.values[i]),
                    ),
                  ],
                ],
              ),
            ),
          ),
          Divider(height: 1, thickness: 1, color: qy.line),
          Expanded(
            child: switch (_activeTab) {
              MemoryHubTab.entries => MemoryEntriesView(
                pendingApprovals: pendingApprovals,
                dreamingRunning: dreamingRunning,
                queuedJobs: stats?.queuedJobs ?? 0,
                initialScopeType: widget.initialScopeType,
                initialOwnerId: widget.initialOwnerId,
                onActiveScopeChanged: (selection) {
                  _activeScopeType = selection.scopeType;
                  _activeOwnerId = selection.ownerId;
                },
                onOpenPending: () =>
                    setState(() => _activeTab = MemoryHubTab.pending),
                onOpenActivity: () =>
                    setState(() => _activeTab = MemoryHubTab.activity),
              ),
              MemoryHubTab.pending => const MemoryPendingView(),
              MemoryHubTab.history => const MemoryHistoryView(),
              MemoryHubTab.suppressions => const MemorySuppressionsView(),
              MemoryHubTab.activity => const MemoryConsolidationActivityView(),
              MemoryHubTab.summariesAndData =>
                const MemorySummariesAndDataView(),
            },
          ),
        ],
      ),
    );
  }
}

class _MemoryHubTabChip extends StatelessWidget {
  const _MemoryHubTabChip({
    required this.tab,
    required this.selected,
    required this.onTap,
    this.badgeCount,
    this.highlightBadge = false,
    this.activeDot = false,
  });

  final MemoryHubTab tab;
  final bool selected;
  final VoidCallback onTap;
  final int? badgeCount;
  final bool highlightBadge;
  final bool activeDot;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final fg = selected ? qy.ink : qy.ink2;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        key: ValueKey('memories-tab-${tab.name}'),
        color: selected ? qy.surface : qy.track,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.innerAll,
          side: BorderSide(color: selected ? qy.ink : Colors.transparent),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 38),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  QiaoyueIcon(tab.icon, size: 15, color: fg),
                  const SizedBox(width: 6),
                  Text(
                    tab.label,
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: fg,
                    ),
                  ),
                  if (activeDot) ...[
                    const SizedBox(width: 6),
                    ExcludeSemantics(
                      child: Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: qy.accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ],
                  if (badgeCount != null) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: highlightBadge ? qy.halo : qy.code,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Text(
                        '$badgeCount',
                        style: TextStyle(
                          fontSize: 11,
                          height: 15 / 11,
                          fontWeight: FontWeight.w600,
                          color: highlightBadge ? qy.accent : qy.ink2,
                          fontFeatures: QiaoyueTypography.tabularFeatures,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
