import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/memory_entry.dart';
import '../../data/repositories/memory_governance.dart';
import '../../data/repositories/memory_repository.dart';
import '../chat/chat_controller.dart';
import '../memory/memory_entries_view.dart';
import '../memory/memory_ui_helpers.dart';

/// 「关于你」结构化主题卡片（个性化首页模块 4）。
///
/// 职责边界：
/// - 输入：全局有效 [MemoryEntry] 事实源与 `memory_summaries` 派生摘要；
/// - 输出：按主题分组展示要点、适用条件、实时锁定状态与来源数，支持单来源直改、多来源勾选原子提交、撤销与一键重建；
/// - 副作用：通过 [MemoryGovernanceX.applyAboutYouEdits] / [MemoryGovernanceX.undoBatch] /
///   [MemoryGovernanceX.rebuildDeterministicSummary] 维护事实源并同步向量与调试缓存。
class PersonalizationAboutYouCard extends ConsumerStatefulWidget {
  const PersonalizationAboutYouCard({
    required this.enabled,
    required this.onOpenAllMemories,
    super.key,
  });

  final bool enabled;
  final VoidCallback onOpenAllMemories;

  @override
  ConsumerState<PersonalizationAboutYouCard> createState() =>
      _PersonalizationAboutYouCardState();
}

class _PersonalizationAboutYouCardState
    extends ConsumerState<PersonalizationAboutYouCard> {
  static const int _maxVisibleItems = 10;

  bool _rebuilding = false;
  final _busyEntryIds = <String>{};

  Future<void> _rebuildSummary() async {
    if (_rebuilding) return;
    setState(() => _rebuilding = true);
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final rebuilt = await repo.rebuildDeterministicSummary(
        scopeType: MemoryScopeType.global,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(rebuilt == null ? '暂无可汇总的全局记忆' : '已重建「关于你」摘要'),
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
      if (mounted) setState(() => _rebuilding = false);
    }
  }

  Future<void> _undoBatchWithFeedback(String batchId) async {
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final result = await repo.undoBatch(batchId);
      if (result.undoneCount > 0) {
        await repo.rebuildDeterministicSummary(
          scopeType: MemoryScopeType.global,
        );
        final restored = <MemoryEntry>[];
        final cancelled = <String>[];
        for (final op in result.results) {
          if (!op.undone) continue;
          for (final id in op.affectedMemoryIds) {
            final entry = await repo.getById(id);
            if (entry != null && entry.enabled && !entry.isExpired) {
              restored.add(entry);
            } else {
              cancelled.add(id);
            }
          }
        }
        await syncMemoryMutationSideEffects(
          ref,
          enqueueEntries: restored,
          cancelEntryIds: cancelled,
          invalidateEmbeddingCache: true,
          invalidationReason: 'about_you_undone',
          notifyPrivacyOrPermissionChanged: true,
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              result.undoneCount > 0 ? '已撤销修改并更新摘要' : '目标已有后续修改，未能撤销',
            ),
          ),
        );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '撤销修改失败'),
          ),
        );
    }
  }

  Future<void> _quickToggleLock(MemoryEntry entry) async {
    if (_busyEntryIds.contains(entry.id)) return;
    setState(() => _busyEntryIds.add(entry.id));
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final nextLocked = !entry.locked;
      final res = await repo.applyAboutYouEdits([
        AboutYouEntryEdit(
          memoryId: entry.id,
          expectedRevision: entry.revision,
          locked: nextLocked,
        ),
      ]);
      await syncMemoryMutationSideEffects(
        ref,
        notifyPrivacyOrPermissionChanged: true,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(nextLocked ? '已锁定，后台整理不会改写' : '已解除锁定'),
            action: res.batchId.isNotEmpty
                ? SnackBarAction(
                    label: '撤销',
                    onPressed: () =>
                        unawaited(_undoBatchWithFeedback(res.batchId)),
                  )
                : null,
          ),
        );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '更新锁定状态失败'),
          ),
        );
    } finally {
      if (mounted) setState(() => _busyEntryIds.remove(entry.id));
    }
  }

  Future<void> _openItemEditor(
    MemorySummaryItem item,
    List<MemoryEntry> sources,
  ) async {
    if (sources.isEmpty) return;
    final AboutYouEditResult? result;
    if (sources.length == 1) {
      result = await showAppOptionSheet<AboutYouEditResult>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (_) => _AboutYouSingleEditSheet(entry: sources.first),
      );
    } else {
      result = await showAppOptionSheet<AboutYouEditResult>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (_) => _AboutYouMultiSourceSheet(item: item, sources: sources),
      );
    }
    if (result == null || !mounted) return;
    final deletedCount = result.deletedIds.length;
    final updatedCount = result.updatedEntries.length;
    final label = deletedCount > 0 && updatedCount > 0
        ? '已更新 $updatedCount 条并删除 $deletedCount 条'
        : deletedCount > 0
        ? '已删除 $deletedCount 条记忆并更新摘要'
        : '已更新 $updatedCount 条记忆并重建摘要';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        buildAppSnackBar(
          content: Text(label),
          action: result.batchId.isNotEmpty
              ? SnackBarAction(
                  label: '撤销',
                  onPressed: () =>
                      unawaited(_undoBatchWithFeedback(result!.batchId)),
                )
              : null,
        ),
      );
  }

  List<MemorySummaryItem> _resolveDisplayItems({
    required List<MemoryEntry> activeGlobal,
    required Map<String, MemoryEntry> entryById,
    required MemorySummary? globalSummary,
  }) {
    if (globalSummary != null &&
        globalSummary.valid &&
        globalSummary.structuredItems.isNotEmpty) {
      final allValid = globalSummary.structuredItems.every((item) {
        if (item.sourceEntryIds.isEmpty) return false;
        for (final id in item.sourceEntryIds) {
          final entry = entryById[id];
          if (entry == null) return false;
          final expectedRev = item.sourceRevisions[id];
          if (expectedRev != null && entry.revision != expectedRev) {
            return false;
          }
        }
        return true;
      });
      if (allValid) return globalSummary.structuredItems;
    }

    // 摘要尚未生成或已失效时，纯本地按事实源优先级派生展示，不在 build() 写库。
    final sorted = [...activeGlobal]..sort(_comparePriority);
    return [
      for (final entry in sorted.take(_maxVisibleItems))
        MemorySummaryItem(
          id: entry.id,
          topic: entry.topic.trim().isNotEmpty
              ? entry.topic.trim()
              : entry.category.label,
          text: entry.content.replaceAll(RegExp(r'\s+'), ' ').trim(),
          sourceEntryIds: [entry.id],
          sourceRevisions: {entry.id: entry.revision},
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final entriesAsync = ref.watch(memoriesProvider);
    final repoAsync = ref.watch(memoryRepositoryProvider);

    return Column(
      key: const ValueKey('personalization-about-you-card'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QiaoyueSectionHeader(
          title: '关于你',
          trailing: InkWell(
            key: const ValueKey('about-you-rebuild-summary'),
            borderRadius: AppRadius.tagAll,
            onTap: _rebuilding ? null : _rebuildSummary,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_rebuilding)
                    const SizedBox(
                      width: 12,
                      height: 12,
                      child: AppLoadingIndicator.small(),
                    )
                  else
                    QiaoyueIcon(QiaoyueIcons.refresh, size: 13, color: qy.ink2),
                  const SizedBox(width: 4),
                  Text(
                    '重建摘要',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: qy.ink2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        entriesAsync.when(
          loading: () => _CardShell(
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(child: AppLoadingIndicator.small()),
            ),
          ),
          error: (e, _) => _CardShell(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                e is Failure ? e.userMessage : '读取记忆失败',
                style: TextStyle(fontSize: 13, color: qy.err),
              ),
            ),
          ),
          data: (allEntries) {
            final now = DateTime.now();
            final activeGlobal = [
              for (final e in allEntries)
                if (e.scopeType == MemoryScopeType.global &&
                    e.enabled &&
                    !e.isExpiredAt(now))
                  e,
            ];
            final entryById = {for (final e in activeGlobal) e.id: e};

            if (activeGlobal.isEmpty) {
              return _CardShell(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '暂无个人要点',
                          style: TextStyle(fontSize: 13.5, color: qy.ink2),
                        ),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('about-you-add-first'),
                        style: AppControlStyle.secondaryOutlined(
                          context,
                          compact: true,
                        ),
                        onPressed: () => showAppDialog<void>(
                          context: context,
                          builder: (_) => const MemoryEditor(),
                        ),
                        icon: const QiaoyueIcon(QiaoyueIcons.add, size: 14),
                        label: const Text('添加'),
                      ),
                    ],
                  ),
                ),
              );
            }

            final repo = repoAsync.asData?.value;
            if (repo == null) {
              return _buildItemsCard(
                context,
                activeGlobal: activeGlobal,
                entryById: entryById,
                globalSummary: null,
              );
            }

            return StreamBuilder<List<MemorySummary>>(
              stream: repo.watchSummaries(),
              builder: (context, snapshot) {
                final summaries = snapshot.data ?? const <MemorySummary>[];
                final globalSummary = summaries
                    .where((s) => s.scopeType == MemoryScopeType.global)
                    .firstOrNull;
                return _buildItemsCard(
                  context,
                  activeGlobal: activeGlobal,
                  entryById: entryById,
                  globalSummary: globalSummary,
                );
              },
            );
          },
        ),
      ],
    );
  }

  Widget _buildItemsCard(
    BuildContext context, {
    required List<MemoryEntry> activeGlobal,
    required Map<String, MemoryEntry> entryById,
    required MemorySummary? globalSummary,
  }) {
    final qy = context.qy;
    final items = _resolveDisplayItems(
      activeGlobal: activeGlobal,
      entryById: entryById,
      globalSummary: globalSummary,
    );
    final visible = items.take(_maxVisibleItems).toList();
    final grouped = <String, List<MemorySummaryItem>>{};
    for (final item in visible) {
      final topic = item.topic.trim().isEmpty ? '其他' : item.topic.trim();
      grouped.putIfAbsent(topic, () => []).add(item);
    }

    final rows = <Widget>[];
    for (final group in grouped.entries) {
      rows.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
          child: Text(
            group.key,
            style: TextStyle(
              fontSize: 12,
              height: 16 / 12,
              fontWeight: FontWeight.w600,
              color: qy.ink2,
            ),
          ),
        ),
      );
      for (final item in group.value) {
        final sources = [
          for (final id in item.sourceEntryIds)
            if (entryById[id] != null) entryById[id]!,
        ];
        if (sources.isEmpty) continue;
        final singleSource = sources.length == 1 ? sources.first : null;
        final allLocked = sources.every((e) => e.locked);
        final anyLocked = sources.any((e) => e.locked);
        final busy =
            singleSource != null && _busyEntryIds.contains(singleSource.id);

        rows.add(
          InkWell(
            key: ValueKey('about-you-item-${item.id}'),
            onTap: busy ? null : () => _openItemEditor(item, sources),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 10, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.text,
                          style: TextStyle(
                            fontSize: 14,
                            height: 20 / 14,
                            color: widget.enabled ? qy.ink : qy.ink2,
                          ),
                        ),
                        if ((item.condition != null &&
                                item.condition!.isNotEmpty) ||
                            anyLocked ||
                            sources.length > 1) ...[
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (item.condition != null &&
                                  item.condition!.isNotEmpty)
                                _SmallMetaTag(text: '适用：${item.condition!}'),
                              if (anyLocked)
                                _SmallMetaTag(
                                  icon: QiaoyueIcons.lock,
                                  text: allLocked ? '已锁定' : '部分锁定',
                                ),
                              if (sources.length > 1)
                                _SmallMetaTag(text: '${sources.length} 条来源'),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  if (singleSource != null)
                    Tooltip(
                      message: singleSource.locked ? '解除锁定' : '锁定事实',
                      child: Material(
                        color: singleSource.locked
                            ? qy.track
                            : Colors.transparent,
                        borderRadius: AppRadius.tagAll,
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          key: ValueKey('about-you-lock-${singleSource.id}'),
                          onTap: busy
                              ? null
                              : () => _quickToggleLock(singleSource),
                          child: SizedBox(
                            width: 34,
                            height: 34,
                            child: Center(
                              child: QiaoyueIcon(
                                QiaoyueIcons.lock,
                                size: 15,
                                color: singleSource.locked ? qy.ink : qy.ink2,
                              ),
                            ),
                          ),
                        ),
                      ),
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.only(top: 6, right: 6),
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

    if (activeGlobal.length > visible.length) {
      rows.add(const QiaoyueDashedDivider(indent: 14));
      rows.add(
        InkWell(
          onTap: widget.onOpenAllMemories,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '查看全部 ${activeGlobal.length} 条全局记忆',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: qy.ink2,
                      fontFeatures: QiaoyueTypography.tabularFeatures,
                    ),
                  ),
                ),
                QiaoyueIcon(
                  QiaoyueIcons.chevronRight,
                  size: 16,
                  color: qy.ink2,
                ),
              ],
            ),
          ),
        ),
      );
    }

    return _CardShell(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: rows,
      ),
    );
  }
}

class _CardShell extends StatelessWidget {
  const _CardShell({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Material(
      color: qy.surface,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.panelAll,
        side: BorderSide(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

class _SmallMetaTag extends StatelessWidget {
  const _SmallMetaTag({required this.text, this.icon});

  final String text;
  final QiaoyueIconData? icon;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(color: qy.tag, borderRadius: AppRadius.tagAll),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            QiaoyueIcon(icon, size: 12, color: qy.ink3),
            const SizedBox(width: 4),
          ],
          Text(
            text,
            style: TextStyle(
              fontSize: 11.5,
              height: 16 / 11.5,
              color: qy.ink3,
              fontFeatures: QiaoyueTypography.tabularFeatures,
            ),
          ),
        ],
      ),
    );
  }
}

/// 单来源要点直接编辑底板：直接编辑对应 [MemoryEntry]，支持改文、改主题、锁定与可撤销删除。
class _AboutYouSingleEditSheet extends ConsumerStatefulWidget {
  const _AboutYouSingleEditSheet({required this.entry});

  final MemoryEntry entry;

  @override
  ConsumerState<_AboutYouSingleEditSheet> createState() =>
      _AboutYouSingleEditSheetState();
}

class _AboutYouSingleEditSheetState
    extends ConsumerState<_AboutYouSingleEditSheet> {
  late MemoryEntry _current = widget.entry;
  late final _contentController = TextEditingController(
    text: widget.entry.content,
  );
  late final _topicController = TextEditingController(text: widget.entry.topic);
  late bool _locked = widget.entry.locked;
  late bool _pinned = widget.entry.pinned;
  bool _suppressOnDelete = false;
  bool _busy = false;
  String? _conflictError;
  String? _latestServerContent;

  @override
  void dispose() {
    _contentController.dispose();
    _topicController.dispose();
    super.dispose();
  }

  Future<void> _refreshLatest() async {
    final repo = await ref.read(memoryRepositoryProvider.future);
    final latest = await repo.getById(_current.id);
    if (!mounted) return;
    if (latest == null) {
      setState(() {
        _conflictError = '该记忆已被删除';
        _latestServerContent = null;
      });
      return;
    }
    setState(() {
      _current = latest;
      _latestServerContent = latest.content;
      _conflictError = null;
    });
  }

  Future<void> _save() async {
    if (_busy) return;
    final trimmed = _contentController.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _conflictError = '记忆内容不能为空');
      return;
    }
    setState(() {
      _busy = true;
      _conflictError = null;
    });
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final result = await repo.applyAboutYouEdits([
        AboutYouEntryEdit(
          memoryId: _current.id,
          expectedRevision: _current.revision,
          content: trimmed,
          topic: _topicController.text.trim(),
          locked: _locked,
          pinned: _pinned,
        ),
      ]);
      final contentChanged = trimmed != _current.content;
      await syncMemoryMutationSideEffects(
        ref,
        enqueueEntries: result.updatedEntries,
        invalidateEmbeddingCache: contentChanged,
        invalidationReason: 'about_you_updated',
        notifyPrivacyOrPermissionChanged:
            _locked != _current.locked || contentChanged,
      );
      if (mounted) Navigator.pop(context, result);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _conflictError = error is Failure ? error.userMessage : '保存修改失败';
        _busy = false;
      });
    }
  }

  Future<void> _delete() async {
    if (_busy) return;
    final confirmed = await showQiaoyueConfirmDialog(
      context: context,
      title: '删除这条记忆？',
      message:
          '删除后立即从「关于你」与检索移除，${MemoryRepository.defaultUndoRetention.inDays} 天内可撤销；原会话聊天记录仍保留。',
      confirmLabel: '删除',
      danger: true,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _busy = true;
      _conflictError = null;
    });
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final result = await repo.applyAboutYouEdits([
        AboutYouEntryEdit(
          memoryId: _current.id,
          expectedRevision: _current.revision,
          delete: true,
          suppress: _suppressOnDelete,
        ),
      ]);
      await syncMemoryMutationSideEffects(
        ref,
        cancelEntryIds: [_current.id],
        invalidateEmbeddingCache: true,
        invalidationReason: _suppressOnDelete
            ? 'about_you_forgotten'
            : 'about_you_deleted',
        notifyPrivacyOrPermissionChanged: true,
      );
      if (mounted) Navigator.pop(context, result);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _conflictError = error is Failure ? error.userMessage : '删除记忆失败';
        _busy = false;
      });
    }
  }

  Future<void> _jumpToSource() async {
    final convId = _current.primaryConversationId;
    if (convId == null) return;
    Navigator.pop(context);
    await ref
        .read(chatControllerProvider.notifier)
        .openConversationAndReveal(convId, messageId: _current.sourceMessageId);
    if (mounted) GoRouter.maybeOf(context)?.go('/');
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AppSheet(
      title: '编辑要点',
      subtitle: '来源：${_current.sourceType.label} · v${_current.revision}',
      fitContent: true,
      scrollableChild: false,
      footer: Row(
        children: [
          TextButton(
            key: const ValueKey('about-you-single-delete'),
            onPressed: _busy ? null : _delete,
            style: TextButton.styleFrom(foregroundColor: qy.err),
            child: const Text('删除'),
          ),
          const Spacer(),
          OutlinedButton(
            style: AppControlStyle.secondaryOutlined(context, compact: true),
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          const SizedBox(width: 8),
          FilledButton(
            key: const ValueKey('about-you-single-save'),
            style: AppControlStyle.inkPrimary(context, compact: true),
            onPressed: _busy ? null : _save,
            child: _busy ? const AppLoadingIndicator.small() : const Text('保存'),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_conflictError != null) ...[
            QiaoyueStatusBanner(
              icon: QiaoyueIcons.warning,
              title: _conflictError!,
              tone: QiaoyuePillTone.warning,
              action: TextButton(
                onPressed: _busy ? null : _refreshLatest,
                child: const Text('刷新差异'),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (_latestServerContent != null) ...[
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.line),
              ),
              child: Text(
                '当前最新（v${_current.revision}）：$_latestServerContent',
                style: TextStyle(fontSize: 12.5, color: qy.ink3),
              ),
            ),
            const SizedBox(height: 10),
          ],
          const QiaoyueFieldLabel('主题'),
          TextField(
            controller: _topicController,
            enabled: !_busy,
            maxLength: 40,
            decoration: const InputDecoration(
              hintText: '可选主题，如 称呼、代码风格',
              counterText: '',
            ),
          ),
          const SizedBox(height: 12),
          const QiaoyueFieldLabel('记忆内容', requiredField: true),
          TextField(
            key: const ValueKey('about-you-single-content'),
            controller: _contentController,
            enabled: !_busy,
            minLines: 2,
            maxLines: 6,
            maxLength: 2000,
            decoration: const InputDecoration(hintText: '输入纠正后的事实或偏好'),
          ),
          const SizedBox(height: 10),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                title: '锁定（后台整理不可改写）',
                showChevron: false,
                trailing: AppElasticSwitch(
                  key: const ValueKey('about-you-single-locked'),
                  value: _locked,
                  onChanged: _busy ? null : (v) => setState(() => _locked = v),
                ),
                onTap: _busy ? null : () => setState(() => _locked = !_locked),
              ),
              QiaoyueSettingsRow(
                title: '置顶（高优先注入）',
                showChevron: false,
                trailing: AppElasticSwitch(
                  value: _pinned,
                  onChanged: _busy ? null : (v) => setState(() => _pinned = v),
                ),
                onTap: _busy ? null : () => setState(() => _pinned = !_pinned),
              ),
              QiaoyueSettingsRow(
                title: '删除时加入不再记住规则',
                showChevron: false,
                trailing: AppElasticSwitch(
                  value: _suppressOnDelete,
                  onChanged: _busy
                      ? null
                      : (v) => setState(() => _suppressOnDelete = v),
                ),
                onTap: _busy
                    ? null
                    : () => setState(
                        () => _suppressOnDelete = !_suppressOnDelete,
                      ),
              ),
            ],
          ),
          if (_current.primaryConversationId != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _busy ? null : _jumpToSource,
                icon: const QiaoyueIcon(QiaoyueIcons.externalOpen, size: 14),
                label: const Text('查看原对话'),
              ),
            ),
          ],
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

class _MultiSourceDraft {
  _MultiSourceDraft({required MemoryEntry entry})
    : entry = entry,
      selected = false,
      delete = false,
      suppress = false,
      locked = entry.locked,
      controller = TextEditingController(text: entry.content);

  MemoryEntry entry;
  bool selected;
  bool delete;
  bool suppress;
  bool locked;
  bool changedRemotely = false;
  bool removedRemotely = false;
  final TextEditingController controller;

  void dispose() => controller.dispose();
}

/// 多来源要点编辑底板（严格遵循 D2）：先展示各条来源事实、条件与锁定状态，
/// 由用户勾选需要修改/锁定/删除的对象，原子校验所选 revision 后一次提交；未选项保持不变。
class _AboutYouMultiSourceSheet extends ConsumerStatefulWidget {
  const _AboutYouMultiSourceSheet({required this.item, required this.sources});

  final MemorySummaryItem item;
  final List<MemoryEntry> sources;

  @override
  ConsumerState<_AboutYouMultiSourceSheet> createState() =>
      _AboutYouMultiSourceSheetState();
}

class _AboutYouMultiSourceSheetState
    extends ConsumerState<_AboutYouMultiSourceSheet> {
  late final List<_MultiSourceDraft> _drafts = [
    for (final s in widget.sources) _MultiSourceDraft(entry: s),
  ];
  bool _submitting = false;
  String? _conflictMessage;

  @override
  void dispose() {
    for (final d in _drafts) {
      d.dispose();
    }
    super.dispose();
  }

  int get _selectedCount =>
      _drafts.where((d) => d.selected && !d.removedRemotely).length;

  Future<void> _refreshDifferences() async {
    final repo = await ref.read(memoryRepositoryProvider.future);
    for (final draft in _drafts) {
      final latest = await repo.getById(draft.entry.id);
      if (latest == null) {
        draft
          ..removedRemotely = true
          ..selected = false;
      } else if (latest.revision != draft.entry.revision) {
        draft
          ..entry = latest
          ..changedRemotely = true;
      }
    }
    if (mounted) {
      setState(() => _conflictMessage = null);
    }
  }

  Future<void> _submitSelected() async {
    if (_submitting) return;
    final selectedDrafts = [
      for (final d in _drafts)
        if (d.selected && !d.removedRemotely) d,
    ];
    if (selectedDrafts.isEmpty) {
      setState(() => _conflictMessage = '勾选至少一条来源后再提交');
      return;
    }

    final edits = <AboutYouEntryEdit>[];
    for (final d in selectedDrafts) {
      if (d.delete) {
        edits.add(
          AboutYouEntryEdit(
            memoryId: d.entry.id,
            expectedRevision: d.entry.revision,
            delete: true,
            suppress: d.suppress,
          ),
        );
      } else {
        final nextText = d.controller.text.trim();
        if (nextText.isEmpty) {
          setState(() => _conflictMessage = '所选来源的正文不能为空');
          return;
        }
        edits.add(
          AboutYouEntryEdit(
            memoryId: d.entry.id,
            expectedRevision: d.entry.revision,
            content: nextText,
            locked: d.locked,
          ),
        );
      }
    }

    setState(() {
      _submitting = true;
      _conflictMessage = null;
    });
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final result = await repo.applyAboutYouEdits(edits);
      await syncMemoryMutationSideEffects(
        ref,
        enqueueEntries: result.updatedEntries,
        cancelEntryIds: result.deletedIds,
        invalidateEmbeddingCache: true,
        invalidationReason: 'about_you_multi_updated',
        notifyPrivacyOrPermissionChanged: true,
      );
      if (mounted) Navigator.pop(context, result);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _conflictMessage = error is Failure ? error.userMessage : '提交所选修改失败';
        _submitting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AppSheet(
      title: '选择要修改的来源',
      subtitle: '综合自 ${_drafts.length} 条记忆，未勾选项保持不变',
      footer: Row(
        children: [
          Expanded(
            child: Text(
              '已勾选 $_selectedCount 条',
              style: TextStyle(
                fontSize: 13,
                color: qy.ink2,
                fontFeatures: QiaoyueTypography.tabularFeatures,
              ),
            ),
          ),
          OutlinedButton(
            style: AppControlStyle.secondaryOutlined(context, compact: true),
            onPressed: _submitting ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          const SizedBox(width: 8),
          FilledButton(
            key: const ValueKey('about-you-multi-submit'),
            style: AppControlStyle.inkPrimary(context, compact: true),
            onPressed: _submitting || _selectedCount == 0
                ? null
                : _submitSelected,
            child: _submitting
                ? const AppLoadingIndicator.small()
                : const Text('保存所选'),
          ),
        ],
      ),
      child: ListView(
        padding: const EdgeInsets.only(bottom: AppSpacing.xl),
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: qy.code,
              borderRadius: AppRadius.panelAll,
              border: Border.all(color: qy.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.item.text,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 20 / 13.5,
                    color: qy.ink,
                  ),
                ),
                if (widget.item.condition != null &&
                    widget.item.condition!.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    '适用条件：${widget.item.condition!}',
                    style: TextStyle(fontSize: 12, color: qy.ink2),
                  ),
                ],
              ],
            ),
          ),
          if (_conflictMessage != null) ...[
            const SizedBox(height: 10),
            QiaoyueStatusBanner(
              icon: QiaoyueIcons.warning,
              title: _conflictMessage!,
              tone: QiaoyuePillTone.warning,
              action: TextButton(
                key: const ValueKey('about-you-multi-refresh-diff'),
                onPressed: _submitting ? null : _refreshDifferences,
                child: const Text('刷新差异'),
              ),
            ),
          ],
          const SizedBox(height: 12),
          for (var i = 0; i < _drafts.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            _MultiSourceDraftCard(
              draft: _drafts[i],
              submitting: _submitting,
              onChanged: () => setState(() {}),
            ),
          ],
        ],
      ),
    );
  }
}

class _MultiSourceDraftCard extends StatelessWidget {
  const _MultiSourceDraftCard({
    required this.draft,
    required this.submitting,
    required this.onChanged,
  });

  final _MultiSourceDraft draft;
  final bool submitting;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final entry = draft.entry;
    final disabled = submitting || draft.removedRemotely;

    return Container(
      key: ValueKey('about-you-source-${entry.id}'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.panelAll,
        border: Border.all(
          color: draft.changedRemotely
              ? qy.errBorder
              : (draft.selected ? qy.ink : qy.line),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: disabled
                ? null
                : () {
                    draft.selected = !draft.selected;
                    onChanged();
                  },
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2, right: 10),
                  child: QiaoyueIcon(
                    draft.selected
                        ? QiaoyueIcons.taskCheck
                        : QiaoyueIcons.taskOpen,
                    size: 18,
                    color: disabled
                        ? qy.disFg
                        : (draft.selected ? qy.ink : qy.ink2),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.content,
                        style: TextStyle(
                          fontSize: 13.5,
                          height: 19 / 13.5,
                          color: draft.removedRemotely ? qy.ink2 : qy.ink,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          _SmallMetaTag(text: entry.sourceType.label),
                          _SmallMetaTag(text: 'v${entry.revision}'),
                          if (entry.topic.trim().isNotEmpty)
                            _SmallMetaTag(text: entry.topic.trim()),
                          if (entry.locked)
                            const _SmallMetaTag(
                              icon: QiaoyueIcons.lock,
                              text: '已锁定',
                            ),
                          if (draft.removedRemotely)
                            const QiaoyueStatusPill(
                              label: '已删除',
                              tone: QiaoyuePillTone.warning,
                              showDot: false,
                            ),
                          if (draft.changedRemotely)
                            const QiaoyueStatusPill(
                              label: '已刷新至最新',
                              tone: QiaoyuePillTone.progress,
                              showDot: false,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (draft.selected && !draft.removedRemotely) ...[
            const SizedBox(height: 10),
            const QiaoyueDashedDivider(),
            const SizedBox(height: 10),
            QiaoyueSegmentedControl<bool>(
              height: 38,
              value: draft.delete,
              options: const [
                (value: false, label: '修改此条'),
                (value: true, label: '删除此条'),
              ],
              onChanged: submitting
                  ? null
                  : (v) {
                      draft.delete = v;
                      onChanged();
                    },
            ),
            const SizedBox(height: 10),
            if (!draft.delete) ...[
              TextField(
                controller: draft.controller,
                enabled: !submitting,
                minLines: 2,
                maxLines: 5,
                maxLength: 2000,
                decoration: const InputDecoration(
                  hintText: '输入该来源的新正文',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '锁定（后台整理不可改写）',
                      style: TextStyle(fontSize: 13.5, color: qy.ink),
                    ),
                  ),
                  AppElasticSwitch(
                    value: draft.locked,
                    onChanged: submitting
                        ? null
                        : (v) {
                            draft.locked = v;
                            onChanged();
                          },
                  ),
                ],
              ),
            ] else ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '不再记住（加入遗忘抑制）',
                      style: TextStyle(fontSize: 13.5, color: qy.ink),
                    ),
                  ),
                  AppElasticSwitch(
                    value: draft.suppress,
                    onChanged: submitting
                        ? null
                        : (v) {
                            draft.suppress = v;
                            onChanged();
                          },
                  ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }
}

int _comparePriority(MemoryEntry a, MemoryEntry b) {
  if (a.locked != b.locked) return a.locked ? -1 : 1;
  if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
  if (a.isUserConfirmed != b.isUserConfirmed) {
    return a.isUserConfirmed ? -1 : 1;
  }
  if (a.legacyConfirmationUnknown != b.legacyConfirmationUnknown) {
    return a.legacyConfirmationUnknown ? -1 : 1;
  }
  return b.updatedAt.compareTo(a.updatedAt);
}
