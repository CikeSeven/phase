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
import '../../data/models/memory_entry.dart';
import '../../data/repositories/memory_governance.dart';
import '../../data/repositories/memory_repository.dart';
import '../chat/chat_controller.dart';
import '../projects/project_providers.dart';
import 'memory_ui_helpers.dart';

class _HistoryOperationEntry {
  const _HistoryOperationEntry({
    required this.key,
    required this.primary,
    required this.logs,
  });

  final String key;
  final MemoryChangeLog primary;
  final List<MemoryChangeLog> logs;

  String? get operationId => primary.operationId;
  String? get batchId => primary.batchId;

  bool isUndoableAt(DateTime now) =>
      operationId != null &&
      operationId!.isNotEmpty &&
      logs.every((l) => l.isUndoableAt(now));

  bool get isUndone => logs.any((l) => l.isUndone);
  bool get hasSnapshot => logs.any((l) => l.hasSnapshot);
}

/// 记忆历史视图：审计日志、前后差异、冲突明细、单次与批次撤销、以及彻底清除可恢复副本。
class MemoryHistoryView extends ConsumerStatefulWidget {
  const MemoryHistoryView({
    super.key,
    this.inSheet = false,
    this.filterScopeType,
    this.filterOwnerId,
  });

  final bool inSheet;
  final MemoryScopeType? filterScopeType;
  final String? filterOwnerId;

  @override
  ConsumerState<MemoryHistoryView> createState() => _MemoryHistoryViewState();
}

class _MemoryHistoryViewState extends ConsumerState<MemoryHistoryView> {
  final _busyKeys = <String>{};
  bool _purging = false;
  String? _conflictNotice;

  Future<void> _syncRestoredEntries(
    MemoryRepository repo,
    List<String> affectedIds,
  ) async {
    final toEnqueue = <MemoryEntry>[];
    final toCancel = <String>[];
    for (final id in affectedIds) {
      final entry = await repo.getById(id);
      if (entry != null && entry.enabled && !entry.isExpired) {
        toEnqueue.add(entry);
      } else {
        toCancel.add(id);
      }
    }
    await syncMemoryMutationSideEffects(
      ref,
      enqueueEntries: toEnqueue,
      cancelEntryIds: toCancel,
      invalidateEmbeddingCache: true,
      invalidationReason: 'memory_undone',
      notifyPrivacyOrPermissionChanged: true,
    );
  }

  Future<void> _undoOperation(String operationId) async {
    if (_busyKeys.contains(operationId)) return;
    setState(() {
      _busyKeys.add(operationId);
      _conflictNotice = null;
    });
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final result = await repo.undoOperation(operationId);
      if (result.undone) {
        await _syncRestoredEntries(repo, result.affectedMemoryIds);
      }
      if (!mounted) return;
      if (!result.undone && result.reason != null) {
        setState(() => _conflictNotice = result.reason);
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              result.undone ? '已撤销该变更' : (result.reason ?? '无法撤销该变更'),
            ),
          ),
        );
    } catch (error) {
      if (!mounted) return;
      final msg = error is Failure ? error.userMessage : '撤销记忆变更失败';
      setState(() => _conflictNotice = msg);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(msg)));
    } finally {
      if (mounted) setState(() => _busyKeys.remove(operationId));
    }
  }

  Future<void> _undoBatch(String batchId) async {
    final busyKey = 'batch:$batchId';
    if (_busyKeys.contains(busyKey)) return;
    setState(() {
      _busyKeys.add(busyKey);
      _conflictNotice = null;
    });
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final result = await repo.undoBatch(batchId);
      final affected = <String>{
        for (final op in result.results)
          if (op.undone) ...op.affectedMemoryIds,
      };
      if (affected.isNotEmpty) {
        await _syncRestoredEntries(repo, affected.toList());
      }
      if (!mounted) return;
      final skippedReasons = {
        for (final r in result.results)
          if (!r.undone && r.reason != null) r.reason!,
      };
      final msg = result.undoneCount > 0 && result.skippedCount == 0
          ? '已撤销整批 ${result.undoneCount} 项变更'
          : result.undoneCount > 0
          ? '已撤销 ${result.undoneCount} 项，跳过 ${result.skippedCount} 项'
          : '本批变更均已跳过（${skippedReasons.isNotEmpty ? skippedReasons.first : '已有后续修改'}）';
      if (skippedReasons.isNotEmpty) {
        setState(() => _conflictNotice = skippedReasons.join('；'));
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(msg)));
    } catch (error) {
      if (!mounted) return;
      final msg = error is Failure ? error.userMessage : '批量撤销失败';
      setState(() => _conflictNotice = msg);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(msg)));
    } finally {
      if (mounted) setState(() => _busyKeys.remove(busyKey));
    }
  }

  Future<void> _confirmPurgeSnapshots() async {
    if (_purging) return;
    final confirmed = await showQiaoyueConfirmDialog(
      context: context,
      title: '彻底清除可恢复副本？',
      message: '将永久销毁全部历史变更中的可恢复副本，清除后无法撤销之前的修改或删除；不含原文的审计元数据与遗忘抑制规则仍保留。',
      confirmLabel: '彻底清除',
      danger: true,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _purging = true;
      _conflictNotice = null;
    });
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final cleared = await repo.purgeUndoSnapshots();
      await syncMemoryMutationSideEffects(
        ref,
        notifyPrivacyOrPermissionChanged: true,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              cleared > 0 ? '已彻底清除 $cleared 条可恢复副本' : '当前没有待清除的可恢复副本',
            ),
          ),
        );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '清除可恢复副本失败'),
          ),
        );
    } finally {
      if (mounted) setState(() => _purging = false);
    }
  }

  List<_HistoryOperationEntry> _groupLogs(List<MemoryChangeLog> logs) {
    final grouped = <String, List<MemoryChangeLog>>{};
    final order = <String>[];
    for (final log in logs) {
      final opId = log.operationId;
      final key = (opId != null && opId.isNotEmpty)
          ? 'op:$opId'
          : 'log:${log.id}';
      if (!grouped.containsKey(key)) {
        order.add(key);
        grouped[key] = [log];
      } else {
        grouped[key]!.add(log);
      }
    }
    return [
      for (final key in order)
        () {
          final list = grouped[key]!;
          final primary =
              list.where((l) => l.action == 'merge').firstOrNull ?? list.first;
          return _HistoryOperationEntry(key: key, primary: primary, logs: list);
        }(),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final repoAsync = ref.watch(memoryRepositoryProvider);
    final assistants = ref.watch(assistantsProvider).value ?? const [];
    final projects = ref.watch(projectsProvider).value ?? const [];
    final assistantNames = {for (final a in assistants) a.id: a.name};
    final projectNames = {for (final p in projects) p.id: p.name};

    return repoAsync.when(
      loading: () => const Center(child: AppLoadingIndicator()),
      error: (e, _) => AppEmptyState(
        icon: QiaoyueIcons.error,
        title: '无法读取记忆历史',
        message: e is Failure ? e.userMessage : '读取失败',
      ),
      data: (repo) => StreamBuilder<List<MemoryChangeLog>>(
        stream: repo.watchChangeLogs(limit: 120),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting &&
              !snapshot.hasData) {
            return const Center(child: AppLoadingIndicator());
          }
          if (snapshot.hasError) {
            final err = snapshot.error;
            return AppEmptyState(
              icon: QiaoyueIcons.error,
              title: '无法读取记忆历史',
              message: err is Failure ? err.userMessage : '读取失败',
            );
          }
          final rawLogs = snapshot.data ?? const <MemoryChangeLog>[];
          final logs = widget.filterScopeType == null
              ? rawLogs
              : [
                  for (final l in rawLogs)
                    if (l.scopeType == widget.filterScopeType &&
                        (widget.filterOwnerId == null ||
                            l.ownerId == widget.filterOwnerId))
                      l,
                ];
          final now = DateTime.now();
          final operations = _groupLogs(logs);
          final hasRecoverableSnapshots = logs.any(
            (l) => l.hasSnapshot && l.action != 'undo' && l.action != 'purge',
          );

          // 统计每个批次下仍可撤销的操作数，≥2 项时提供整批撤销入口。
          final undoableCountByBatch = <String, int>{};
          final batchBannerRendered = <String>{};
          for (final op in operations) {
            final bid = op.batchId;
            if (bid != null && bid.isNotEmpty && op.isUndoableAt(now)) {
              undoableCountByBatch[bid] = (undoableCountByBatch[bid] ?? 0) + 1;
            }
          }

          final horizontalPad = widget.inSheet ? 0.0 : 16.0;

          if (operations.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  '暂无记忆变更历史',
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
              if (widget.filterScopeType == null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: qy.surface,
                    borderRadius: AppRadius.panelAll,
                    border: Border.all(color: qy.line),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '可撤销副本保留 ${MemoryRepository.defaultUndoRetention.inDays} 天',
                          style: TextStyle(
                            fontSize: 13,
                            height: 18 / 13,
                            color: qy.ink2,
                            fontFeatures: QiaoyueTypography.tabularFeatures,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        key: const ValueKey('memory-purge-snapshots'),
                        style: AppControlStyle.secondaryOutlined(
                          context,
                          danger: true,
                          compact: true,
                        ),
                        onPressed: _purging || !hasRecoverableSnapshots
                            ? null
                            : _confirmPurgeSnapshots,
                        icon: _purging
                            ? const AppLoadingIndicator.small()
                            : const QiaoyueIcon(QiaoyueIcons.eraser, size: 14),
                        label: const Text('彻底清除副本'),
                      ),
                    ],
                  ),
                ),
              if (_conflictNotice != null) ...[
                const SizedBox(height: 10),
                QiaoyueStatusBanner(
                  icon: QiaoyueIcons.warning,
                  title: '部分操作未能撤销',
                  message: _conflictNotice,
                  tone: QiaoyuePillTone.warning,
                ),
              ],
              if (widget.filterScopeType == null || _conflictNotice != null)
                const SizedBox(height: 12),
              for (var i = 0; i < operations.length; i++) ...[
                if (i > 0) const SizedBox(height: 10),
                if (operations[i].batchId != null &&
                    (undoableCountByBatch[operations[i].batchId!] ?? 0) >= 2 &&
                    batchBannerRendered.add(operations[i].batchId!)) ...[
                  _BatchUndoHeader(
                    batchId: operations[i].batchId!,
                    undoableCount:
                        undoableCountByBatch[operations[i].batchId!]!,
                    busy: _busyKeys.contains('batch:${operations[i].batchId!}'),
                    onUndoBatch: () => _undoBatch(operations[i].batchId!),
                  ),
                  const SizedBox(height: 6),
                ],
                _HistoryOperationCard(
                  entry: operations[i],
                  now: now,
                  scopeLabel: resolveMemoryScopeLabel(
                    operations[i].primary.scopeType,
                    operations[i].primary.ownerId,
                    assistantNames: assistantNames,
                    projectNames: projectNames,
                  ),
                  busy:
                      operations[i].operationId != null &&
                      _busyKeys.contains(operations[i].operationId!),
                  onUndo: operations[i].isUndoableAt(now)
                      ? () => _undoOperation(operations[i].operationId!)
                      : null,
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _BatchUndoHeader extends StatelessWidget {
  const _BatchUndoHeader({
    required this.batchId,
    required this.undoableCount,
    required this.busy,
    required this.onUndoBatch,
  });

  final String batchId;
  final int undoableCount;
  final bool busy;
  final VoidCallback onUndoBatch;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      key: ValueKey('history-batch-$batchId'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      child: Row(
        children: [
          QiaoyueIcon(QiaoyueIcons.history, size: 15, color: qy.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '同批次变更 · $undoableCount 项可撤销',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
                fontFeatures: QiaoyueTypography.tabularFeatures,
              ),
            ),
          ),
          OutlinedButton.icon(
            key: ValueKey('history-undo-batch-$batchId'),
            style: AppControlStyle.secondaryOutlined(context, compact: true),
            onPressed: busy ? null : onUndoBatch,
            icon: busy
                ? const AppLoadingIndicator.small()
                : const QiaoyueIcon(QiaoyueIcons.discard, size: 14),
            label: const Text('撤销整批'),
          ),
        ],
      ),
    );
  }
}

class _HistoryOperationCard extends StatelessWidget {
  const _HistoryOperationCard({
    required this.entry,
    required this.now,
    required this.scopeLabel,
    required this.busy,
    required this.onUndo,
  });

  final _HistoryOperationEntry entry;
  final DateTime now;
  final String scopeLabel;
  final bool busy;
  final VoidCallback? onUndo;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final log = entry.primary;
    final undoable = onUndo != null;
    final isAuditOnly = log.action == 'undo' || log.action == 'purge';
    final statusPill = _statusPill(log, undoable: undoable, now: now);
    final revText = switch ((log.previousRevision, log.newRevision)) {
      (final prev?, final next?) => 'v$prev → v$next',
      (null, final next?) => 'v$next',
      (final prev?, null) => 'v$prev',
      _ => null,
    };
    final metaParts = <String>[
      scopeLabel,
      memoryActorLabel(log.actor),
      formatMemoryDateTime(log.createdAt),
      ?revText,
      if (entry.logs.length > 1) '涉及 ${entry.logs.length} 条记忆',
    ];

    final diffWidgets = _buildDiffWidgets(context, entry);

    return Container(
      key: ValueKey('history-op-${entry.key}'),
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
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    QiaoyueStatusPill(
                      label: memoryActionLabel(log.action),
                      tone: _actionTone(log.action),
                      showDot: false,
                    ),
                    if (!isAuditOnly && statusPill != null) statusPill,
                  ],
                ),
              ),
              if (undoable) ...[
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  key: ValueKey('history-undo-${log.operationId}'),
                  style: AppControlStyle.secondaryOutlined(
                    context,
                    compact: true,
                  ),
                  onPressed: busy ? null : onUndo,
                  icon: busy
                      ? const AppLoadingIndicator.small()
                      : const QiaoyueIcon(QiaoyueIcons.discard, size: 14),
                  label: const Text('撤销'),
                ),
              ],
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
          ...diffWidgets,
        ],
      ),
    );
  }

  QiaoyuePillTone _actionTone(String action) => switch (action) {
    'delete' || 'suppress' || 'forget' || 'purge' => QiaoyuePillTone.warning,
    'create' || 'add' || 'approve' => QiaoyuePillTone.ready,
    _ => QiaoyuePillTone.neutral,
  };

  Widget? _statusPill(
    MemoryChangeLog log, {
    required bool undoable,
    required DateTime now,
  }) {
    if (entry.isUndone) {
      return const QiaoyueStatusPill(
        label: '已撤销',
        tone: QiaoyuePillTone.neutral,
        showDot: false,
      );
    }
    if (undoable) {
      final label = log.undoExpiresAt != null
          ? formatUndoRemaining(log.undoExpiresAt!, now: now)
          : '可撤销';
      return QiaoyueStatusPill(
        label: label,
        tone: QiaoyuePillTone.ready,
        showDot: false,
      );
    }
    if (!entry.hasSnapshot ||
        log.operationId == null ||
        log.operationId!.isEmpty) {
      return const QiaoyueStatusPill(
        label: '仅供查看',
        tone: QiaoyuePillTone.neutral,
        showDot: false,
      );
    }
    if (log.undoExpiresAt != null && !log.undoExpiresAt!.isAfter(now)) {
      return const QiaoyueStatusPill(
        label: '已过撤销期',
        tone: QiaoyuePillTone.neutral,
        showDot: false,
      );
    }
    return null;
  }

  List<Widget> _buildDiffWidgets(
    BuildContext context,
    _HistoryOperationEntry opEntry,
  ) {
    final qy = context.qy;
    final log = opEntry.primary;
    final before = log.beforeSnapshot;
    final after = log.afterSnapshot;

    if (before == null && after == null) {
      return [
        Text(
          log.summary.isNotEmpty ? log.summary : '无详细快照',
          style: TextStyle(fontSize: 13.5, height: 19 / 13.5, color: qy.ink3),
        ),
      ];
    }

    final beforeText = (before?['content'] as String?)?.trim() ?? '';
    final afterText = (after?['content'] as String?)?.trim() ?? '';
    final widgets = <Widget>[];

    if (before == null && afterText.isNotEmpty) {
      widgets.add(_DiffBlock(prefix: '+', text: afterText, added: true));
    } else if (after == null && beforeText.isNotEmpty) {
      widgets.add(_DiffBlock(prefix: '−', text: beforeText, added: false));
    } else if (beforeText != afterText) {
      if (beforeText.isNotEmpty) {
        widgets.add(_DiffBlock(prefix: '−', text: beforeText, added: false));
        widgets.add(const SizedBox(height: 6));
      }
      if (afterText.isNotEmpty) {
        widgets.add(_DiffBlock(prefix: '+', text: afterText, added: true));
      }
    } else if (afterText.isNotEmpty) {
      widgets.add(
        Text(
          afterText,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13.5, height: 19 / 13.5, color: qy.ink),
        ),
      );
    }

    final metaChanges = <String>[];
    if (before != null && after != null) {
      if (before['locked'] != after['locked']) {
        metaChanges.add(after['locked'] == true ? '已锁定' : '已解除锁定');
      }
      if (before['enabled'] != after['enabled']) {
        metaChanges.add(after['enabled'] == true ? '已启用' : '已停用');
      }
      if (before['pinned'] != after['pinned']) {
        metaChanges.add(after['pinned'] == true ? '已置顶' : '已取消置顶');
      }
      final bTopic = (before['topic'] as String?)?.trim() ?? '';
      final aTopic = (after['topic'] as String?)?.trim() ?? '';
      if (bTopic != aTopic) {
        metaChanges.add(
          '主题：${bTopic.isEmpty ? '无' : bTopic} → ${aTopic.isEmpty ? '无' : aTopic}',
        );
      }
      final bCat = before['category'] as String?;
      final aCat = after['category'] as String?;
      if (bCat != aCat && aCat != null) {
        metaChanges.add('分类：${MemoryCategory.fromName(aCat).label}');
      }
    }

    // 合并操作附带展示被吸收的次级条目内容。
    final secondaryDeleted = [
      for (final item in opEntry.logs)
        if (item.id != log.id &&
            item.beforeSnapshot != null &&
            item.afterSnapshot == null)
          (item.beforeSnapshot!['content'] as String?)?.trim() ?? '',
    ].where((t) => t.isNotEmpty).toList();
    if (secondaryDeleted.isNotEmpty) {
      metaChanges.add('合并吸收 ${secondaryDeleted.length} 条来源');
    }

    if (metaChanges.isNotEmpty) {
      if (widgets.isNotEmpty) widgets.add(const SizedBox(height: 6));
      widgets.add(
        Text(
          metaChanges.join(' · '),
          style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
        ),
      );
    }

    for (final sec in secondaryDeleted.take(3)) {
      widgets.add(const SizedBox(height: 4));
      widgets.add(_DiffBlock(prefix: '−', text: sec, added: false));
    }

    if (widgets.isEmpty) {
      widgets.add(
        Text(
          log.summary,
          style: TextStyle(fontSize: 13.5, height: 19 / 13.5, color: qy.ink3),
        ),
      );
    }
    return widgets;
  }
}

class _DiffBlock extends StatelessWidget {
  const _DiffBlock({
    required this.prefix,
    required this.text,
    required this.added,
  });

  final String prefix;
  final String text;
  final bool added;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: added ? qy.addBg : qy.errBg,
        borderRadius: AppRadius.tagAll,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            prefix,
            style: TextStyle(
              fontSize: 13,
              height: 19 / 13,
              fontWeight: FontWeight.w700,
              color: added ? qy.addInk : qy.delInk,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                height: 19 / 13,
                color: added ? qy.addInk : qy.delInk,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
