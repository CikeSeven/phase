import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_choice_chip.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_dropdown.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_icon_badge.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/repositories/memory_consolidation_repository.dart';
import '../../../data/repositories/memory_repository.dart';
import '../chat/chat_controller.dart';
import '../projects/project_providers.dart';
import 'dreaming/dreaming_scheduler.dart';
import 'memory_consolidation_records_sheet.dart';
import 'memory_governance_sheets.dart';

/// 巧月长期记忆页：支持搜索、作用域分段、分类筛选、置顶/过期管理、来源回跳、遗忘抑制与治理入口。
class MemoriesPage extends ConsumerStatefulWidget {
  const MemoriesPage({super.key});
  @override
  ConsumerState<MemoriesPage> createState() => _MemoriesPageState();
}

class _MemoriesPageState extends ConsumerState<MemoriesPage> {
  static const _scopeAll = '__all__';
  static const _scopeGlobal = '__global__';
  static const _scopeProject = '__project__';

  final _search = TextEditingController();
  String _selectedScope = _scopeAll;
  MemoryCategory? _selectedCategory;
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
      await (await ref.read(memoryRepositoryProvider.future))
          .update(entry.id, content: entry.content, enabled: enabled);
    } catch (e) {
      if (mounted) {
        setState(() => _error = e is Failure ? e.userMessage : '更新记忆状态失败');
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(entry.id));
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
              const Text('删除后不再参与检索，摘要不会将它重新写回。历史对话里的文字仍然保留。'),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '加入遗忘抑制（阻止自动整理再次提取）',
                      style: TextStyle(
                        fontSize: 13,
                        height: 18 / 13,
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
      await (await ref.read(memoryRepositoryProvider.future))
          .delete(entry.id, suppress: suppress);
    } catch (e) {
      if (mounted) {
        setState(() => _error = e is Failure ? e.userMessage : '删除记忆失败');
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(entry.id));
    }
  }

  String _formatDate(DateTime dt) {
    final local = dt.toLocal();
    return '${local.month}月${local.day}日';
  }

  String _scopeName(
    MemoryEntry entry,
    Map<String, String> assistantNames,
    Map<String, String> projectNames,
  ) => switch (entry.scopeType) {
    MemoryScopeType.global => '全局',
    MemoryScopeType.assistant =>
      assistantNames[entry.ownerId ?? entry.assistantId] ?? '已删除的助手',
    MemoryScopeType.project => '项目·${projectNames[entry.ownerId] ?? '已删除项目'}',
  };

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final entries = ref.watch(memoriesProvider);
    final assistants = ref.watch(assistantsProvider).value ?? [];
    final projects = ref.watch(projectsProvider).value ?? [];
    final stats = ref.watch(memoryConsolidationStatsProvider).value;
    final dreamingRunning = ref.watch(isDreamingRunningProvider);
    final pendingApprovals = stats?.pendingCandidateOps ?? 0;
    final assistantNames = {for (final a in assistants) a.id: a.name};
    final projectNames = {for (final p in projects) p.id: p.name};

    return AppScaffold(
      title: '长期记忆',
      actions: [
        IconButton(
          key: const ValueKey('memory-governance-menu'),
          tooltip: '记忆治理',
          icon: const QiaoyueIcon(QiaoyueIcons.more),
          onPressed: () => showMemoryGovernanceMenuSheet(
            context,
            pendingApprovalCount: pendingApprovals,
            stats: stats,
            dreamingRunning: dreamingRunning,
          ),
        ),
        IconButton(
          tooltip: '添加记忆',
          icon: const QiaoyueIcon(QiaoyueIcons.add),
          onPressed: () => showAppDialog<void>(
            context: context,
            builder: (_) => const MemoryEditor(),
          ),
        ),
      ],
      body: entries.when(
        loading: () => const Center(child: AppLoadingIndicator()),
        error: (e, _) => AppEmptyState(
          icon: QiaoyueIcons.error,
          title: '无法读取长期记忆',
          message: e is Failure ? e.userMessage : '读取失败。',
          action: FilledButton.icon(
            style: AppControlStyle.inkPrimary(context, compact: true),
            onPressed: () => ref.invalidate(memoriesProvider),
            icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
            label: const Text('重试'),
          ),
        ),
        data: (items) {
          final globalCount = items
              .where((e) => e.scopeType == MemoryScopeType.global)
              .length;
          final projectCount = items
              .where((e) => e.scopeType == MemoryScopeType.project)
              .length;
          final assistantCounts = <String, int>{};
          for (final item in items) {
            if (item.scopeType == MemoryScopeType.assistant) {
              final aid = item.ownerId ?? item.assistantId;
              if (aid != null) {
                assistantCounts[aid] = (assistantCounts[aid] ?? 0) + 1;
              }
            }
          }
          final topAssistantIds = assistantCounts.entries.toList()
            ..sort((a, b) => b.value.compareTo(a.value));

          final scopeOptions = <({String value, String label})>[
            (value: _scopeAll, label: '全部 ${items.length}'),
            (value: _scopeGlobal, label: '全局 $globalCount'),
            if (projectCount > 0)
              (value: _scopeProject, label: '项目 $projectCount'),
            for (final entry in topAssistantIds.take(projectCount > 0 ? 1 : 2))
              (
                value: entry.key,
                label: '${assistantNames[entry.key] ?? '助手'} ${entry.value}',
              ),
          ];
          final activeScope = scopeOptions.any((o) => o.value == _selectedScope)
              ? _selectedScope
              : _scopeAll;

          final query = _search.text.trim().toLowerCase();
          final filtered = items.where((e) {
            if (activeScope == _scopeGlobal &&
                e.scopeType != MemoryScopeType.global) {
              return false;
            }
            if (activeScope == _scopeProject &&
                e.scopeType != MemoryScopeType.project) {
              return false;
            }
            if (activeScope != _scopeAll &&
                activeScope != _scopeGlobal &&
                activeScope != _scopeProject &&
                (e.ownerId ?? e.assistantId) != activeScope) {
              return false;
            }
            if (_selectedCategory != null && e.category != _selectedCategory) {
              return false;
            }
            if (query.isEmpty) return true;
            return e.content.toLowerCase().contains(query);
          }).toList();

          return CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (dreamingRunning || (stats?.activeJobs ?? 0) > 0) ...[
                        QiaoyueStatusBanner(
                          icon: QiaoyueIcons.running,
                          title: (stats?.queuedJobs ?? 0) > 0
                              ? '正在整理记忆（排队 ${stats!.queuedJobs} 项）…'
                              : '正在整理记忆…',
                          tone: QiaoyuePillTone.progress,
                          action: TextButton(
                            key: const ValueKey('view-dreaming-records-banner'),
                            onPressed: () =>
                                showMemoryConsolidationRecordsSheet(context),
                            child: const Text('查看记录'),
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      if (pendingApprovals > 0) ...[
                        QiaoyueStatusBanner(
                          icon: QiaoyueIcons.awaitConfirm,
                          title: '有 $pendingApprovals 条自动整理记忆待确认',
                          tone: QiaoyuePillTone.progress,
                          action: TextButton(
                            key: const ValueKey('review-pending-memories'),
                            onPressed: () =>
                                showPendingConsolidationSheet(context),
                            child: const Text('去审核'),
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      QiaoyueSearchBar(
                        controller: _search,
                        hintText: '搜索记忆',
                        onChanged: (_) => setState(() {}),
                      ),
                      const SizedBox(height: 12),
                      QiaoyueSegmentedControl<String>(
                        value: activeScope,
                        options: scopeOptions,
                        onChanged: (value) =>
                            setState(() => _selectedScope = value),
                      ),
                      if (items.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        SizedBox(
                          height: 36,
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            children: [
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
                        const SizedBox(height: 12),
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
                  padding: const EdgeInsets.fromLTRB(16, 32, 16, 0),
                  sliver: SliverToBoxAdapter(
                    child: AppEmptyState(
                      title: '还没有长期记忆',
                      message: '手动添加偏好，或在个性化设置与助手编辑中开启记忆写入。',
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
                        borderRadius: BorderRadius.circular(14),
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
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverList.builder(
                    itemCount: filtered.length,
                    itemBuilder: (context, index) {
                      final entry = filtered[index];
                      final isFirst = index == 0;
                      final isLast = index == filtered.length - 1;
                      final borderRadius = BorderRadius.vertical(
                        top: isFirst ? const Radius.circular(14) : Radius.zero,
                        bottom: isLast
                            ? const Radius.circular(14)
                            : Radius.zero,
                      );
                      final subtitleParts = <String>[
                        _scopeName(entry, assistantNames, projectNames),
                        entry.category.label,
                        if (entry.pinned) '置顶',
                        if (entry.expiresAt != null)
                          '有效期至 ${_formatDate(entry.expiresAt!)}',
                        _formatDate(entry.updatedAt),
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
                            if (!isFirst)
                              Divider(
                                height: 1,
                                thickness: 1,
                                indent: 16,
                                color: qy.line,
                              ),
                            QiaoyueSettingsRow(
                              title: entry.content,
                              subtitle: subtitleParts.join(' · '),
                              showChevron: false,
                              trailing: AppElasticSwitch(
                                value: entry.enabled,
                                onChanged: _busyIds.contains(entry.id)
                                    ? null
                                    : (v) => _toggleEnabled(entry, v),
                              ),
                              onTap: _busyIds.contains(entry.id)
                                  ? null
                                  : () => showAppDialog<void>(
                                      context: context,
                                      builder: (_) => MemoryEditor(
                                        entry: entry,
                                        onDelete: () => _delete(entry),
                                      ),
                                    ),
                              onLongPress: _busyIds.contains(entry.id)
                                  ? null
                                  : () => _delete(entry),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 36),
                sliver: SliverToBoxAdapter(
                  child: Text(
                    '删除后不再参与检索，历史对话里的文字仍然保留。点一条记忆可编辑、查看来源或删除。',
                    style: TextStyle(
                      fontSize: 12,
                      height: 18 / 12,
                      color: qy.ink2,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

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
  late bool _enabled = widget.entry?.enabled ?? true;
  late bool _pinned = widget.entry?.pinned ?? false;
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
        await repository.update(
          entry.id,
          content: _content.text,
          category: _category,
          enabled: _enabled,
          pinned: _pinned,
          expiresAt: _expiresAt,
          clearExpiresAt: _clearExpiresAt,
          expectedRevision: entry.revision,
        );
      } else {
        final parsed = _parseScopeKey(_scopeKey);
        await repository.add(
          content: _content.text,
          scopeType: parsed.type,
          ownerId: parsed.ownerId,
          assistantId: parsed.type == MemoryScopeType.assistant
              ? parsed.ownerId
              : null,
          category: _category,
          pinned: _pinned,
          expiresAt: _expiresAt,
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
    if (mounted) context.go('/');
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
                    '置顶该记忆（高优先注入）',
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
