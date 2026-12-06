import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_list_skeleton.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/repositories/skill_repository.dart';
import 'skill_controller.dart';

/// 巧月 Skills 列表页（严格对应 Set-Skills.dc.html）。
class SkillsPage extends StatelessWidget {
  const SkillsPage({super.key});
  @override
  Widget build(BuildContext context) => AppScaffold(
    title: 'Skills',
    actions: [
      IconButton(
        tooltip: '导入 Skill',
        icon: const Icon(LucideIcons.plus),
        onPressed: () => context.push('/settings/extensions/skills/import'),
      ),
    ],
    body: const _SkillsList(),
  );
}

class _SkillsList extends ConsumerWidget {
  const _SkillsList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    return ref
        .watch(skillInstallationsProvider)
        .when(
          skipLoadingOnReload: true,
          loading: () => const AppListSkeleton(label: '正在读取 Skills'),
          error: (error, _) => AppEmptyState(
            icon: LucideIcons.circleAlert,
            title: '无法读取 Skills',
            message: error is Failure ? error.userMessage : '读取失败。',
            action: FilledButton.icon(
              style: AppControlStyle.inkPrimary(context, compact: true),
              onPressed: () => ref.invalidate(skillInstallationsProvider),
              icon: const Icon(LucideIcons.rotateCw, size: 16),
              label: const Text('重试'),
            ),
          ),
          data: (entries) => entries.isEmpty
              ? AppEmptyState(
                  title: '还没有 Skills',
                  message: '从目录或 ZIP 导入任务指导，再为助手选择使用范围。',
                  action: FilledButton.icon(
                    style: AppControlStyle.inkPrimary(context),
                    onPressed: () =>
                        context.push('/settings/extensions/skills/import'),
                    icon: const Icon(LucideIcons.plus, size: 18),
                    label: const Text('导入 Skill'),
                  ),
                )
              : ListView(
                  key: const PageStorageKey('skills-list'),
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        'Skill 是一组任务指导和资源文件，助手需要时才读取。',
                        style: TextStyle(
                          fontSize: 13,
                          height: 20 / 13,
                          color: qy.ink2,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    QiaoyueGroupedCard(
                      children: [
                        for (final entry in entries)
                          QiaoyueSettingsRow(
                            icon: LucideIcons.bookOpen,
                            title: entry.snapshot.name,
                            subtitle: entry.deleting
                                ? '等待清理，可进入重试删除'
                                : '版本 ${entry.snapshot.revision.length > 8 ? entry.snapshot.revision.substring(0, 8) : entry.snapshot.revision} · '
                                      '${entry.snapshot.resources.length} 个文件 · '
                                      '${(entry.snapshot.size / 1024).toStringAsFixed(1)} KiB',
                            showChevron: false,
                            trailing: AppElasticSwitch(
                              value: entry.enabled,
                              onChanged: entry.deleting
                                  ? null
                                  : (value) => unawaited(
                                      ref
                                          .read(
                                            skillControllerProvider(entry.id)
                                                .notifier,
                                          )
                                          .setEnabled(value)
                                          .catchError((Object error) {
                                            if (!context.mounted) return;
                                            ScaffoldMessenger.of(context)
                                                .showSnackBar(
                                                  buildAppSnackBar(
                                                    content: Text(
                                                      error is Failure
                                                          ? error.userMessage
                                                          : '切换状态失败',
                                                    ),
                                                  ),
                                                );
                                          }),
                                    ),
                            ),
                            onTap: () => context.push(
                              '/settings/extensions/skills/${entry.id}',
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    const QiaoyueSectionHeader(title: '导入'),
                    const SizedBox(height: 8),
                    QiaoyueGroupedCard(
                      children: [
                        QiaoyueSettingsRow(
                          icon: LucideIcons.folder,
                          title: '从文件夹导入',
                          subtitle: '选择包含 SKILL.md 的文件夹',
                          onTap: () => context.push(
                            '/settings/extensions/skills/import',
                          ),
                        ),
                        QiaoyueSettingsRow(
                          icon: LucideIcons.fileArchive,
                          title: '从 ZIP 导入',
                          subtitle: '选择打包好的 .zip 文件',
                          onTap: () => context.push(
                            '/settings/extensions/skills/import',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        '更新 Skill 只影响新任务，正在运行的任务继续用原版本。',
                        style: TextStyle(
                          fontSize: 12,
                          height: 18 / 12,
                          color: qy.ink2,
                        ),
                      ),
                    ),
                  ],
                ),
        );
  }
}
