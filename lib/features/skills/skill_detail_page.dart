import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_icon_badge.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import 'skill_controller.dart';

/// Skill 详情页：展示 `/skills/<slug>` 信息、全局开关、在线新增/删除资源文件及删除 Skill。
class SkillDetailPage extends ConsumerStatefulWidget {
  const SkillDetailPage({super.key, required this.id});
  final String id;
  @override
  ConsumerState<SkillDetailPage> createState() => _SkillDetailPageState();
}

class _SkillDetailPageState extends ConsumerState<SkillDetailPage> {
  bool _busy = false;

  Future<void> _operate(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '操作失败。'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addFile() async {
    final pathController = TextEditingController();
    final createdPath = await showAppDialog<String>(
      context: context,
      builder: (context) => AppDialog(
        title: '新建资源文件',
        description: '支持相对路径，如 references/guide.md 或 scripts/run.py。',
        icon: LucideIcons.filePlus,
        content: TextField(
          key: const ValueKey('skill-new-file-path'),
          controller: pathController,
          autofocus: true,
          autocorrect: false,
          enableSuggestions: false,
          style: QiaoyueTypography.mono(
            fontSize: 13.5,
            height: 20,
            color: context.qy.ink,
            tabular: false,
          ),
          decoration: const InputDecoration(hintText: 'references/guide.md'),
          onSubmitted: (v) => Navigator.pop(context, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            style: AppControlStyle.inkPrimary(context, compact: true),
            onPressed: () => Navigator.pop(context, pathController.text.trim()),
            child: const Text('创建并编辑'),
          ),
        ],
      ),
    );
    pathController.dispose();
    if (createdPath == null || createdPath.isEmpty || !mounted) return;
    await _operate(() async {
      await ref
          .read(skillControllerProvider(widget.id).notifier)
          .writeResource(createdPath, '');
      if (!mounted) return;
      context.push(
        Uri(
          path: '/settings/extensions/skills/${widget.id}/resource',
          queryParameters: {'path': createdPath, 'edit': '1'},
        ).toString(),
      );
    });
  }

  Future<void> _deleteResource(String path) async {
    final yes = await showAppDialog<bool>(
      context: context,
      builder: (context) => AppDialog(
        title: '删除文件？',
        description: '将从 Skill 目录中永久移除该辅助文件。',
        icon: LucideIcons.trash2,
        tone: AppTone.error,
        content: Text(
          path,
          style: QiaoyueTypography.mono(
            fontSize: 13,
            height: 18,
            color: context.qy.ink,
            tabular: false,
          ),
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
    );
    if (yes != true || !mounted) return;
    await _operate(
      () => ref
          .read(skillControllerProvider(widget.id).notifier)
          .deleteResource(path),
    );
  }

  Future<void> _delete() async {
    final yes = await showAppDialog<bool>(
      context: context,
      builder: (context) => AppDialog(
        title: '删除 Skill？',
        description: '从助手范围中移除并删除本地 Skill 目录；已有聊天和产物保留。',
        icon: LucideIcons.trash2,
        tone: AppTone.error,
        content: const SizedBox.shrink(),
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
    if (yes != true || !mounted) return;
    await _operate(() async {
      await ref.read(skillControllerProvider(widget.id).notifier).delete();
      if (mounted) context.pop();
    });
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AppScaffold(
      title: 'Skill 详情',
      body: ref
          .watch(skillControllerProvider(widget.id))
          .when(
            loading: () => const Center(child: AppLoadingIndicator()),
            error: (error, _) => AppEmptyState(
              icon: LucideIcons.circleAlert,
              title: '无法读取 Skill',
              message: error is Failure ? error.userMessage : '读取失败',
              action: FilledButton.icon(
                style: AppControlStyle.inkPrimary(context, compact: true),
                onPressed: () =>
                    ref.invalidate(skillControllerProvider(widget.id)),
                icon: const Icon(LucideIcons.rotateCw, size: 16),
                label: const Text('重试'),
              ),
            ),
            data: (entry) {
              if (entry == null) {
                return const AppEmptyState(
                  icon: LucideIcons.bookOpen,
                  title: 'Skill 已不存在',
                  message: '返回 Skills 列表查看其他技能。',
                );
              }
              final skill = entry.snapshot;
              final paths = skill.resources.keys.toList()..sort();
              return ListView(
                key: PageStorageKey('skill-${widget.id}'),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: qy.surface,
                      borderRadius: AppRadius.cardAll,
                      border: Border.all(color: qy.line),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                skill.name,
                                style: QiaoyueTypography.serif(
                                  fontSize: 19,
                                  height: 28,
                                  fontWeight: FontWeight.w600,
                                  color: qy.ink,
                                ),
                              ),
                            ),
                            if (skill.builtin)
                              const QiaoyueStatusPill(
                                label: '内置',
                                tone: QiaoyuePillTone.neutral,
                                showDot: false,
                              ),
                          ],
                        ),
                        if (skill.description.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            skill.description,
                            style: TextStyle(
                              fontSize: 14,
                              height: 22 / 14,
                              color: qy.ink2,
                            ),
                          ),
                        ],
                        const SizedBox(height: 10),
                        Text(
                          '${skill.guestPath} · ${skill.source}',
                          style: QiaoyueTypography.mono(
                            fontSize: 12,
                            height: 18,
                            color: qy.ink2,
                            tabular: false,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${skill.resources.length} 个文件 · '
                          '${(skill.size / 1024).toStringAsFixed(1)} KiB',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: qy.ink2,
                            fontFeatures: QiaoyueTypography.tabularFeatures,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  QiaoyueGroupedCard(
                    children: [
                      QiaoyueSettingsRow(
                        key: const ValueKey('skill-global-enabled'),
                        icon: LucideIcons.bookOpen,
                        title: '启用 Skill',
                        subtitle: '助手仍需单独选择；停用后不再向模型提供',
                        showChevron: false,
                        onTap: _busy
                            ? null
                            : () => _operate(
                                () => ref
                                    .read(
                                      skillControllerProvider(widget.id)
                                          .notifier,
                                    )
                                    .setEnabled(!entry.enabled),
                              ),
                        trailing: AppElasticSwitch(
                          value: entry.enabled,
                          onChanged: _busy
                              ? null
                              : (value) => _operate(
                                  () => ref
                                      .read(
                                        skillControllerProvider(widget.id)
                                            .notifier,
                                      )
                                      .setEnabled(value),
                                ),
                        ),
                      ),
                      QiaoyueSettingsRow(
                        icon: LucideIcons.circleArrowUp,
                        title: '更新内容',
                        subtitle: '从 Markdown、GitHub、目录或 ZIP 替换当前 Skill',
                        onTap: _busy
                            ? null
                            : () => context.push(
                                '/settings/extensions/skills/${widget.id}/update',
                              ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  QiaoyueSectionHeader(
                    title: '指导与资源 · ${paths.length}',
                    trailing: InkWell(
                      key: const ValueKey('skill-add-file'),
                      onTap: _busy ? null : _addFile,
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 2,
                        ),
                        child: Text(
                          '新建文件',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: _busy ? qy.ink2 : qy.accent,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  QiaoyueGroupedCard(
                    children: [
                      for (final path in paths)
                        QiaoyueSettingsRow(
                          icon: path == 'SKILL.md'
                              ? LucideIcons.bookOpen
                              : LucideIcons.fileText,
                          title: path,
                          subtitle: '${skill.resources[path]!.size} 字节',
                          trailing: path == 'SKILL.md'
                              ? null
                              : IconButton(
                                  tooltip: '删除文件',
                                  onPressed: _busy
                                      ? null
                                      : () => _deleteResource(path),
                                  icon: Icon(
                                    LucideIcons.trash2,
                                    size: 16,
                                    color: qy.ink2,
                                  ),
                                ),
                          onTap: () => context.push(
                            Uri(
                              path:
                                  '/settings/extensions/skills/${widget.id}/resource',
                              queryParameters: {'path': path},
                            ).toString(),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  const QiaoyueSectionHeader(title: '危险操作', danger: true),
                  const SizedBox(height: 8),
                  QiaoyueGroupedCard(
                    children: [
                      QiaoyueSettingsRow(
                        icon: LucideIcons.trash2,
                        title: '删除 Skill',
                        subtitle: '从助手范围中移除并删除本地目录',
                        danger: true,
                        showChevron: false,
                        onTap: _busy ? null : _delete,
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
