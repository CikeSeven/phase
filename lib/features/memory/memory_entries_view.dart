import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/utils/id.dart';
import '../../core/widgets/app_choice_chip.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_dropdown.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_empty_state.dart';
import '../../core/widgets/app_icon_badge.dart';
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

enum _EntriesScopeFilter {
  all('全部'),
  global('全局'),
  assistant('助手'),
  project('项目');

  const _EntriesScopeFilter(this.label);
  final String label;
}

/// 视图 1：记忆条目管理（搜索、作用域/分类/仅已锁定筛选、行内锁定与启停、新增/编辑/可撤销删除）。
class MemoryEntriesView extends ConsumerStatefulWidget {
  const MemoryEntriesView({
    super.key,
    required this.pendingApprovals,
    required this.dreamingRunning,
    required this.queuedJobs,
    required this.onOpenPending,
    required this.onOpenActivity,
  });

  final int pendingApprovals;
  final bool dreamingRunning;
  final int queuedJobs;
  final VoidCallback onOpenPending;
  final VoidCallback onOpenActivity;

  @override
  ConsumerState<MemoryEntriesView> createState() => _MemoryEntriesViewState();
}

class _MemoryEntriesViewState extends ConsumerState<MemoryEntriesView> {
  final _search = TextEditingController();
  _EntriesScopeFilter _scopeFilter = _EntriesScopeFilter.all;
  String? _selectedOwnerId;
  MemoryCategory? _selectedCategory;
  bool _onlyLocked = false;
  String? _error;
  final _busyIds = <String>{};

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _toggleEnabled(MemoryEntry entry, bool enabled) async {
    if (_busyIds.contains(entry.id)) return;
    setState(() {
      _busyIds.add(entry.id);
      _error = null;
    });
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      // 仅传递 enabled 与显式动作，确保变更日志准确记录 enable / disable 而非 update。
      final updated = await repo.update(
        entry.id,
        enabled: enabled,
        expectedRevision: entry.revision,
        action: enabled ? 'enable' : 'disable',
      );
      await syncMemoryMutationSideEffects(
        ref,
        enqueueEntries: enabled ? [updated] : const [],
        cancelEntryIds: enabled ? const [] : [entry.id],
        invalidateEmbeddingCache: !enabled,
        invalidationReason: 'memory_disabled',
        notifyPrivacyOrPermissionChanged: !enabled,
      );
    } catch (e) {
      if (mounted) {
        setState(() => _error = e is Failure ? e.userMessage : '更新记忆状态失败');
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(entry.id));
    }
  }

  Future<void> _toggleLocked(MemoryEntry entry, bool locked) async {
    if (_busyIds.contains(entry.id)) return;
    setState(() {
      _busyIds.add(entry.id);
      _error = null;
    });
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      await repo.update(
        entry.id,
        locked: locked,
        expectedRevision: entry.revision,
        action: locked ? 'lock' : 'unlock',
      );
      await syncMemoryMutationSideEffects(
        ref,
        notifyPrivacyOrPermissionChanged: true,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(content: Text(locked ? '已锁定，后台整理不会改写' : '已解除锁定')),
        );
    } catch (e) {
      if (mounted) {
        setState(() => _error = e is Failure ? e.userMessage : '更新锁定状态失败');
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(entry.id));
    }
  }

  Future<void> _undoDeletedOperation(String operationId) async {
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final result = await repo.undoOperation(operationId);
      if (result.undone) {
        final restored = <MemoryEntry>[];
        for (final id in result.affectedMemoryIds) {
          final item = await repo.getById(id);
          if (item != null && item.enabled && !item.isExpired) {
            restored.add(item);
          }
        }
        await syncMemoryMutationSideEffects(
          ref,
          enqueueEntries: restored,
          invalidateEmbeddingCache: true,
          invalidationReason: 'memory_delete_undone',
          notifyPrivacyOrPermissionChanged: true,
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              result.undone ? '已恢复该记忆' : (result.reason ?? '无法撤销删除'),
            ),
          ),
        );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(e is Failure ? e.userMessage : '恢复记忆失败'),
          ),
        );
    }
  }

  Future<void> _delete(MemoryEntry entry) async {
    if (_busyIds.contains(entry.id)) return;
    var suppress = false;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AppDialog(
          title: '删除记忆？',
          icon: QiaoyueIcons.delete,
          tone: AppTone.error,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '删除后不再参与检索，${MemoryRepository.defaultUndoRetention.inDays} 天内可在「历史与撤销」恢复；原会话中的聊天记录仍保留。',
                style: TextStyle(
                  fontSize: 13.5,
                  height: 20 / 13.5,
                  color: context.qy.ink2,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '不再记住（加入遗忘抑制）',
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 19 / 13.5,
                        color: context.qy.ink,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  AppElasticSwitch(
                    key: const ValueKey('delete-memory-suppress-switch'),
                    value: suppress,
                    onChanged: (v) => setDialogState(() => suppress = v),
                  ),
                ],
              ),
              if (suppress) ...[
                const SizedBox(height: 6),
                Text(
                  '同时清除该条目的过往历史副本，并阻止后台整理再次提取。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 18 / 12,
                    color: context.qy.ink2,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: AppControlStyle.dangerPrimary(context, compact: true),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('删除'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busyIds.add(entry.id);
      _error = null;
    });
    try {
      final repo = await ref.read(memoryRepositoryProvider.future);
      final opId = generateId();
      await repo.delete(
        entry.id,
        expectedRevision: entry.revision,
        suppress: suppress,
        operationId: opId,
      );
      await syncMemoryMutationSideEffects(
        ref,
        cancelEntryIds: [entry.id],
        invalidateEmbeddingCache: true,
        invalidationReason: suppress ? 'memory_forgotten' : 'memory_deleted',
        notifyPrivacyOrPermissionChanged: true,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(suppress ? '已删除并加入不再记住规则' : '已删除记忆'),
            action: SnackBarAction(
              label: '撤销',
              onPressed: () => unawaited(_undoDeletedOperation(opId)),
            ),
          ),
        );
    } catch (e) {
      if (mounted) {
        setState(() => _error = e is Failure ? e.userMessage : '删除记忆失败');
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(entry.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final entriesAsync = ref.watch(memoriesProvider);
    final assistants = ref.watch(assistantsProvider).value ?? const [];
    final projects = ref.watch(projectsProvider).value ?? const [];
    final assistantNames = {for (final a in assistants) a.id: a.name};
    final projectNames = {for (final p in projects) p.id: p.name};

    return entriesAsync.when(
      loading: () => const Center(child: AppLoadingIndicator()),
      error: (e, _) => AppEmptyState(
        icon: QiaoyueIcons.error,
        title: '无法读取长期记忆',
        message: e is Failure ? e.userMessage : '读取失败',
        action: FilledButton.icon(
          style: AppControlStyle.inkPrimary(context, compact: true),
          onPressed: () => ref.invalidate(memoriesProvider),
          icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
          label: const Text('重试'),
        ),
      ),
      data: (items) {
        final ownerIdsForScope = <String>{
          if (_scopeFilter == _EntriesScopeFilter.assistant)
            for (final e in items)
              if (e.scopeType == MemoryScopeType.assistant &&
                  (e.ownerId ?? e.assistantId) != null)
                (e.ownerId ?? e.assistantId)!,
          if (_scopeFilter == _EntriesScopeFilter.project)
            for (final e in items)
              if (e.scopeType == MemoryScopeType.project && e.ownerId != null)
                e.ownerId!,
        }.toList();
        final effectiveOwnerId =
            _selectedOwnerId != null &&
                ownerIdsForScope.contains(_selectedOwnerId)
            ? _selectedOwnerId
            : null;

        final query = _search.text.trim().toLowerCase();
        final filtered = items.where((e) {
          switch (_scopeFilter) {
            case _EntriesScopeFilter.all:
              break;
            case _EntriesScopeFilter.global:
              if (e.scopeType != MemoryScopeType.global) return false;
            case _EntriesScopeFilter.assistant:
              if (e.scopeType != MemoryScopeType.assistant) return false;
              if (effectiveOwnerId != null &&
                  (e.ownerId ?? e.assistantId) != effectiveOwnerId) {
                return false;
              }
            case _EntriesScopeFilter.project:
              if (e.scopeType != MemoryScopeType.project) return false;
              if (effectiveOwnerId != null && e.ownerId != effectiveOwnerId) {
                return false;
              }
          }
          if (_onlyLocked && !e.locked) return false;
          if (_selectedCategory != null && e.category != _selectedCategory) {
            return false;
          }
          if (query.isEmpty) return true;
          return e.content.toLowerCase().contains(query) ||
              e.topic.toLowerCase().contains(query);
        }).toList();

        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (widget.dreamingRunning) ...[
                      QiaoyueStatusBanner(
                        icon: QiaoyueIcons.running,
                        title: widget.queuedJobs > 0
                            ? '正在整理记忆（排队 ${widget.queuedJobs} 项）…'
                            : '正在整理记忆…',
                        tone: QiaoyuePillTone.progress,
                        action: TextButton(
                          key: const ValueKey('view-dreaming-records-banner'),
                          onPressed: widget.onOpenActivity,
                          child: const Text('查看后台活动'),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    if (widget.pendingApprovals > 0) ...[
                      QiaoyueStatusBanner(
                        icon: QiaoyueIcons.awaitConfirm,
                        title: '有 ${widget.pendingApprovals} 条建议待确认',
                        tone: QiaoyuePillTone.progress,
                        action: TextButton(
                          key: const ValueKey('review-pending-memories'),
                          onPressed: widget.onOpenPending,
                          child: const Text('去处理'),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    QiaoyueSearchBar(
                      controller: _search,
                      hintText: '搜索记忆或主题',
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: 10),
                    QiaoyueSegmentedControl<_EntriesScopeFilter>(
                      value: _scopeFilter,
                      options: [
                        for (final f in _EntriesScopeFilter.values)
                          (value: f, label: f.label),
                      ],
                      onChanged: (value) => setState(() {
                        _scopeFilter = value;
                        _selectedOwnerId = null;
                      }),
                    ),
                    if (ownerIdsForScope.length > 1) ...[
                      const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            AppChoiceChip(
                              label: '全部${_scopeFilter.label}',
                              selected: effectiveOwnerId == null,
                              onSelected: (_) =>
                                  setState(() => _selectedOwnerId = null),
                            ),
                            for (final ownerId in ownerIdsForScope) ...[
                              const SizedBox(width: 6),
                              AppChoiceChip(
                                label:
                                    _scopeFilter ==
                                        _EntriesScopeFilter.assistant
                                    ? (assistantNames[ownerId] ?? '已删除的助手')
                                    : (projectNames[ownerId] ?? '已删除项目'),
                                selected: effectiveOwnerId == ownerId,
                                onSelected: (_) =>
                                    setState(() => _selectedOwnerId = ownerId),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                    if (items.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            AppChoiceChip(
                              key: const ValueKey('memory-filter-locked'),
                              label: '仅已锁定',
                              icon: QiaoyueIcons.lock,
                              selected: _onlyLocked,
                              onSelected: (v) =>
                                  setState(() => _onlyLocked = v),
                            ),
                            const SizedBox(width: 6),
                            AppChoiceChip(
                              label: '全部类别',
                              selected: _selectedCategory == null,
                              onSelected: (_) =>
                                  setState(() => _selectedCategory = null),
                            ),
                            for (final cat in MemoryCategory.values) ...[
                              const SizedBox(width: 6),
                              AppChoiceChip(
                                label: cat.label,
                                selected: _selectedCategory == cat,
                                onSelected: (_) =>
                                    setState(() => _selectedCategory = cat),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 10),
                      QiaoyueStatusBanner(
                        icon: QiaoyueIcons.error,
                        title: _error!,
                        tone: QiaoyuePillTone.warning,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (items.isEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 28, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: AppEmptyState(
                    title: '还没有长期记忆',
                    message: '手动添加，或在个性化设置中开启自动更新',
                    action: FilledButton.icon(
                      style: AppControlStyle.inkPrimary(context),
                      onPressed: () => showAppDialog<void>(
                        context: context,
                        builder: (_) => const MemoryEditor(),
                      ),
                      icon: const QiaoyueIcon(QiaoyueIcons.add, size: 18),
                      label: const Text('添加记忆'),
                    ),
                  ),
                ),
              )
            else if (filtered.isEmpty)
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverToBoxAdapter(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 28,
                    ),
                    decoration: BoxDecoration(
                      color: qy.surface,
                      borderRadius: AppRadius.panelAll,
                      border: Border.all(color: qy.line),
                    ),
                    child: Center(
                      child: Text(
                        '暂无匹配的记忆',
                        style: TextStyle(fontSize: 14, color: qy.ink2),
                      ),
                    ),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, AppSpacing.xl),
                sliver: SliverList.builder(
                  itemCount: filtered.length,
                  itemBuilder: (context, index) {
                    final entry = filtered[index];
                    final isFirst = index == 0;
                    final isLast = index == filtered.length - 1;
                    final busy = _busyIds.contains(entry.id);
                    final borderRadius = BorderRadius.vertical(
                      top: isFirst
                          ? const Radius.circular(AppRadius.panel)
                          : Radius.zero,
                      bottom: isLast
                          ? const Radius.circular(AppRadius.panel)
                          : Radius.zero,
                    );
                    final subtitleParts = <String>[
                      resolveMemoryScopeLabel(
                        entry.scopeType,
                        entry.ownerId ?? entry.assistantId,
                        assistantNames: assistantNames,
                        projectNames: projectNames,
                      ),
                      entry.category.label,
                      if (entry.topic.trim().isNotEmpty) entry.topic.trim(),
                      entry.sourceType.label,
                      if (entry.locked) '已锁定',
                      if (entry.pinned) '置顶',
                      if (entry.expiresAt != null)
                        '有效期至 ${formatMemoryShortDate(entry.expiresAt!)}',
                      formatMemoryShortDate(entry.updatedAt),
                      'v${entry.revision}',
                      if (!entry.enabled) '已停用',
                    ];

                    return Container(
                      decoration: BoxDecoration(
                        color: qy.surface,
                        borderRadius: borderRadius,
                        border: Border(
                          top: isFirst
                              ? BorderSide(color: qy.line)
                              : BorderSide.none,
                          left: BorderSide(color: qy.line),
                          right: BorderSide(color: qy.line),
                          bottom: isLast
                              ? BorderSide(color: qy.line)
                              : BorderSide.none,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!isFirst) const QiaoyueDashedDivider(indent: 14),
                          QiaoyueSettingsRow(
                            key: ValueKey('memory-entry-${entry.id}'),
                            title: entry.content,
                            subtitle: subtitleParts.join(' · '),
                            showChevron: false,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Tooltip(
                                  message: entry.locked ? '解除锁定' : '锁定记忆',
                                  child: Material(
                                    color: entry.locked
                                        ? qy.track
                                        : Colors.transparent,
                                    borderRadius: AppRadius.tagAll,
                                    clipBehavior: Clip.antiAlias,
                                    child: InkWell(
                                      key: ValueKey(
                                        'memory-lock-toggle-${entry.id}',
                                      ),
                                      onTap: busy
                                          ? null
                                          : () => _toggleLocked(
                                              entry,
                                              !entry.locked,
                                            ),
                                      child: SizedBox(
                                        width: 36,
                                        height: 36,
                                        child: Center(
                                          child: QiaoyueIcon(
                                            QiaoyueIcons.lock,
                                            size: 16,
                                            color: entry.locked
                                                ? qy.ink
                                                : qy.ink2,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                AppElasticSwitch(
                                  key: ValueKey(
                                    'memory-enable-toggle-${entry.id}',
                                  ),
                                  value: entry.enabled,
                                  onChanged: busy
                                      ? null
                                      : (v) => _toggleEnabled(entry, v),
                                ),
                              ],
                            ),
                            onTap: busy
                                ? null
                                : () => showAppDialog<void>(
                                    context: context,
                                    builder: (_) => MemoryEditor(
                                      entry: entry,
                                      onDelete: () => _delete(entry),
                                    ),
                                  ),
                            onLongPress: busy ? null : () => _delete(entry),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 记忆条目新增与编辑对话框（支持作用域、分类、主题、锁定、置顶、有效期与原对话追溯）。
class MemoryEditor extends ConsumerStatefulWidget {
  const MemoryEditor({this.entry, this.onDelete, super.key});

  final MemoryEntry? entry;
  final VoidCallback? onDelete;

  @override
  ConsumerState<MemoryEditor> createState() => _MemoryEditorState();
}

class _MemoryEditorState extends ConsumerState<MemoryEditor> {
  late final _content = TextEditingController(
    text: widget.entry?.content ?? '',
  );
  late final _topic = TextEditingController(text: widget.entry?.topic ?? '');
  late bool _enabled = widget.entry?.enabled ?? true;
  late bool _pinned = widget.entry?.pinned ?? false;
  late bool _locked = widget.entry?.locked ?? false;
  late MemoryCategory _category =
      widget.entry?.category ?? MemoryCategory.preference;
  DateTime? _expiresAt;
  bool _clearExpiresAt = false;
  String _scopeKey = 'global:';
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _expiresAt = widget.entry?.expiresAt;
  }

  @override
  void dispose() {
    _content.dispose();
    _topic.dispose();
    super.dispose();
  }

  ({MemoryScopeType type, String? ownerId}) _parseScopeKey(String key) {
    if (key.startsWith('assistant:')) {
      return (type: MemoryScopeType.assistant, ownerId: key.substring(10));
    }
    if (key.startsWith('project:')) {
      return (type: MemoryScopeType.project, ownerId: key.substring(8));
    }
    return (type: MemoryScopeType.global, ownerId: null);
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final repository = await ref.read(memoryRepositoryProvider.future);
      if (widget.entry case final entry?) {
        final contentChanged = _content.text.trim() != entry.content;
        final updated = await repository.update(
          entry.id,
          content: _content.text,
          topic: _topic.text,
          category: _category,
          enabled: _enabled,
          pinned: _pinned,
          locked: _locked,
          expiresAt: _expiresAt,
          clearExpiresAt: _clearExpiresAt,
          sourceType: contentChanged ? MemorySourceType.userEdited : null,
          expectedRevision: entry.revision,
        );
        await syncMemoryMutationSideEffects(
          ref,
          enqueueEntries: updated.enabled ? [updated] : const [],
          cancelEntryIds: updated.enabled ? const [] : [updated.id],
          invalidateEmbeddingCache: !updated.enabled || contentChanged,
          invalidationReason: 'memory_updated',
          notifyPrivacyOrPermissionChanged:
              !updated.enabled || updated.locked != entry.locked,
        );
      } else {
        final parsed = _parseScopeKey(_scopeKey);
        final created = await repository.add(
          content: _content.text,
          topic: _topic.text,
          scopeType: parsed.type,
          ownerId: parsed.ownerId,
          assistantId: parsed.type == MemoryScopeType.assistant
              ? parsed.ownerId
              : null,
          category: _category,
          pinned: _pinned,
          locked: _locked,
          expiresAt: _expiresAt,
        );
        await syncMemoryMutationSideEffects(
          ref,
          enqueueEntries: created.enabled ? [created] : const [],
        );
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e is Failure ? e.userMessage : '保存记忆失败';
          _saving = false;
        });
      }
    }
  }

  String? _sourceConversationId(MemoryEntry entry) => entry.effectiveSources
      .map((s) => s.conversationId)
      .whereType<String>()
      .where((id) => id.isNotEmpty)
      .firstOrNull;

  Future<void> _jumpToSource(MemoryEntry entry) async {
    final convId = _sourceConversationId(entry);
    if (convId == null) return;
    Navigator.pop(context);
    await ref
        .read(chatControllerProvider.notifier)
        .openConversationAndReveal(convId, messageId: entry.sourceMessageId);
    if (mounted) GoRouter.maybeOf(context)?.go('/');
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final assistants = ref.watch(assistantsProvider).value ?? const [];
    final projects = ref.watch(projectsProvider).value ?? const [];
    final entry = widget.entry;
    final scopeOptions = <String, String>{
      'global:': '全局',
      for (final a in assistants) 'assistant:${a.id}': '助手 · ${a.name}',
      for (final p in projects) 'project:${p.id}': '项目 · ${p.name}',
    };
    if (!scopeOptions.containsKey(_scopeKey)) {
      _scopeKey = 'global:';
    }

    return PopScope(
      canPop: !_saving,
      child: AppDialog(
        title: entry == null ? '添加记忆' : '编辑记忆',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (entry == null) ...[
              const QiaoyueFieldLabel('所属范围'),
              AppDropdown<String>(
                label: '所属范围',
                value: _scopeKey,
                options: scopeOptions,
                onChanged: _saving
                    ? null
                    : (id) => setState(() => _scopeKey = id),
              ),
              const SizedBox(height: 12),
            ],
            const QiaoyueFieldLabel('记忆分类'),
            AppDropdown<MemoryCategory>(
              label: '记忆分类',
              value: _category,
              options: {
                for (final cat in MemoryCategory.values) cat: cat.label,
              },
              onChanged: _saving
                  ? null
                  : (cat) => setState(() => _category = cat),
            ),
            const SizedBox(height: 12),
            const QiaoyueFieldLabel('主题标签'),
            TextField(
              controller: _topic,
              enabled: !_saving,
              maxLength: 40,
              decoration: const InputDecoration(
                hintText: '可选，如 称呼、代码风格',
                counterText: '',
              ),
            ),
            const SizedBox(height: 12),
            const QiaoyueFieldLabel('记忆内容', requiredField: true),
            TextField(
              controller: _content,
              enabled: !_saving,
              minLines: 3,
              maxLines: 8,
              maxLength: 2000,
              decoration: const InputDecoration(hintText: '写入长期偏好或项目事实'),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '锁定（后台整理不可改写）',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: qy.ink,
                    ),
                  ),
                ),
                AppElasticSwitch(
                  key: const ValueKey('memory-editor-locked'),
                  value: _locked,
                  onChanged: _saving
                      ? null
                      : (v) => setState(() => _locked = v),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '置顶（优先注入）',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: qy.ink,
                    ),
                  ),
                ),
                AppElasticSwitch(
                  value: _pinned,
                  onChanged: _saving
                      ? null
                      : (v) => setState(() => _pinned = v),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const QiaoyueFieldLabel('有效期'),
            AppDropdown<String>(
              label: '有效期',
              value: _expiresAt == null ? 'never' : 'keep',
              options: {
                'never': '长期有效',
                if (_expiresAt != null)
                  'keep':
                      '保持至 ${_expiresAt!.toLocal().year}-${_expiresAt!.toLocal().month}-${_expiresAt!.toLocal().day}',
                '7d': '7 天后过期',
                '30d': '30 天后过期',
                '90d': '90 天后过期',
              },
              onChanged: _saving
                  ? null
                  : (choice) => setState(() {
                      if (choice == 'never') {
                        _expiresAt = null;
                        _clearExpiresAt = true;
                      } else if (choice == '7d') {
                        _expiresAt = DateTime.now().add(
                          const Duration(days: 7),
                        );
                        _clearExpiresAt = false;
                      } else if (choice == '30d') {
                        _expiresAt = DateTime.now().add(
                          const Duration(days: 30),
                        );
                        _clearExpiresAt = false;
                      } else if (choice == '90d') {
                        _expiresAt = DateTime.now().add(
                          const Duration(days: 90),
                        );
                        _clearExpiresAt = false;
                      }
                    }),
            ),
            if (entry != null) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '启用该记忆',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                        color: qy.ink,
                      ),
                    ),
                  ),
                  AppElasticSwitch(
                    value: _enabled,
                    onChanged: _saving
                        ? null
                        : (v) => setState(() => _enabled = v),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '来源：${entry.sourceType.label} · v${entry.revision}',
                      style: TextStyle(fontSize: 12, color: qy.ink2),
                    ),
                  ),
                  if (_sourceConversationId(entry) != null)
                    TextButton(
                      key: const ValueKey('memory-jump-source'),
                      onPressed: _saving ? null : () => _jumpToSource(entry),
                      child: const Text('查看原对话'),
                    ),
                ],
              ),
            ],
            if (_error != null) QiaoyueFieldError(_error!),
          ],
        ),
        actions: [
          if (entry != null && widget.onDelete != null)
            TextButton(
              onPressed: _saving
                  ? null
                  : () {
                      Navigator.pop(context);
                      widget.onDelete!();
                    },
              style: TextButton.styleFrom(foregroundColor: qy.err),
              child: const Text('删除'),
            ),
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const AppLoadingIndicator.small()
                : const Text('保存'),
          ),
        ],
      ),
    );
  }
}
