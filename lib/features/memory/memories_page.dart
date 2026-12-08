import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_dropdown.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_icon_badge.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/repositories/memory_repository.dart';
import '../chat/chat_controller.dart';

/// 巧月长期记忆页（严格对应 Set-Memory.dc.html）：
/// 搜索框、带计数的作用域分段条、分组卡片列表与行内启用开关。
class MemoriesPage extends ConsumerStatefulWidget {
  const MemoriesPage({super.key});
  @override
  ConsumerState<MemoriesPage> createState() => _MemoriesPageState();
}

class _MemoriesPageState extends ConsumerState<MemoriesPage> {
  static const _scopeAll = '__all__';
  static const _scopeGlobal = '__global__';

  final _search = TextEditingController();
  String _selectedScope = _scopeAll;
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
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AppDialog(
        title: '删除记忆？',
        icon: LucideIcons.trash2,
        tone: AppTone.error,
        content: const Text('删除后不再参与检索，摘要不会将它重新写回。历史对话里的文字仍然保留。'),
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
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busyIds.add(entry.id);
      _error = null;
    });
    try {
      await (await ref.read(memoryRepositoryProvider.future)).delete(entry.id);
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

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final entries = ref.watch(memoriesProvider);
    final assistants = ref.watch(assistantsProvider).value ?? [];
    final names = {for (final a in assistants) a.id: a.name};

    return AppScaffold(
      title: '长期记忆',
      actions: [
        IconButton(
          tooltip: '添加记忆',
          icon: const Icon(LucideIcons.plus),
          onPressed: () => showAppDialog<void>(
            context: context,
            builder: (_) => const MemoryEditor(),
          ),
        ),
      ],
      body: entries.when(
        loading: () => const Center(child: AppLoadingIndicator()),
        error: (e, _) => AppEmptyState(
          icon: LucideIcons.circleAlert,
          title: '无法读取长期记忆',
          message: e is Failure ? e.userMessage : '读取失败。',
          action: FilledButton.icon(
            style: AppControlStyle.inkPrimary(context, compact: true),
            onPressed: () => ref.invalidate(memoriesProvider),
            icon: const Icon(LucideIcons.rotateCw, size: 16),
            label: const Text('重试'),
          ),
        ),
        data: (items) {
          final globalCount = items.where((e) => e.assistantId == null).length;
          final assistantCounts = <String, int>{};
          for (final item in items) {
            final aid = item.assistantId;
            if (aid != null) {
              assistantCounts[aid] = (assistantCounts[aid] ?? 0) + 1;
            }
          }
          final topAssistantIds = assistantCounts.entries.toList()
            ..sort((a, b) => b.value.compareTo(a.value));

          final scopeOptions = <({String value, String label})>[
            (value: _scopeAll, label: '全部 ${items.length}'),
            (value: _scopeGlobal, label: '全局 $globalCount'),
            for (final entry in topAssistantIds.take(2))
              (
                value: entry.key,
                label: '${names[entry.key] ?? '助手'} ${entry.value}',
              ),
          ];
          final activeScope = scopeOptions.any((o) => o.value == _selectedScope)
              ? _selectedScope
              : _scopeAll;

          final query = _search.text.trim().toLowerCase();
          final filtered = items.where((e) {
            if (activeScope == _scopeGlobal && e.assistantId != null) {
              return false;
            }
            if (activeScope != _scopeAll &&
                activeScope != _scopeGlobal &&
                e.assistantId != activeScope) {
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
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          '在助手里设置读写范围；写入时按会话的权限模式处理。',
                          style: TextStyle(
                            fontSize: 13,
                            height: 20 / 13,
                            color: qy.ink2,
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      QiaoyueSearchBar(
                        controller: _search,
                        hintText: '搜索记忆',
                        onChanged: (_) => setState(() {}),
                      ),
                      const SizedBox(height: 14),
                      QiaoyueSegmentedControl<String>(
                        value: activeScope,
                        options: scopeOptions,
                        onChanged: (value) =>
                            setState(() => _selectedScope = value),
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        QiaoyueStatusBanner(
                          icon: LucideIcons.circleAlert,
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
                      message: '手动添加偏好，或在助手编辑中开启记忆写入。',
                      action: FilledButton.icon(
                        style: AppControlStyle.inkPrimary(context),
                        onPressed: () => showAppDialog<void>(
                          context: context,
                          builder: (_) => const MemoryEditor(),
                        ),
                        icon: const Icon(LucideIcons.plus, size: 18),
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
                              subtitle:
                                  '${entry.assistantId == null ? '全局' : names[entry.assistantId] ?? '已删除的助手'} · '
                                  '${_formatDate(entry.updatedAt)}'
                                  '${entry.enabled ? '' : ' · 已停用'}',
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
                    '删除后不再参与检索，历史对话里的文字仍然保留。点一条记忆可编辑或删除。',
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
  String? _assistantId;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _content.dispose();
    super.dispose();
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
          enabled: _enabled,
        );
      } else {
        await repository.add(content: _content.text, assistantId: _assistantId);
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

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final assistants = ref.watch(assistantsProvider);
    final entry = widget.entry;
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
                value: _assistantId ?? '',
                options: {
                  '': '全局',
                  for (final a in assistants.value ?? []) a.id: a.name,
                },
                onChanged: _saving
                    ? null
                    : (id) =>
                          setState(() => _assistantId = id == '' ? null : id),
              ),
              const SizedBox(height: 16),
            ],
            const QiaoyueFieldLabel('记忆内容', requiredField: true),
            TextField(
              controller: _content,
              enabled: !_saving,
              minLines: 3,
              maxLines: 8,
              maxLength: 2000,
              decoration: const InputDecoration(hintText: '写入长期偏好或项目事实'),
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
              Text(
                '来源：${entry.sourceMessageId ?? '用户编辑'}',
                style: TextStyle(fontSize: 12, color: qy.ink2),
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
