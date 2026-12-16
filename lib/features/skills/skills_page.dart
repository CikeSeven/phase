import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../core/widgets/settings_list_motion.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/repositories/skill_repository.dart';
import 'skill_controller.dart';
import '../../core/widgets/icons/icons.dart';

/// 巧月 Skills 列表页：展示已安装 Skills、支持磁盘同步及多来源导入入口。
class SkillsPage extends ConsumerStatefulWidget {
  const SkillsPage({super.key});

  @override
  ConsumerState<SkillsPage> createState() => _SkillsPageState();
}

class _SkillsPageState extends ConsumerState<SkillsPage> {
  bool _syncing = false;

  Future<void> _syncFromDisk() async {
    if (_syncing) return;
    setState(() => _syncing = true);
    try {
      final repo = await ref.read(skillRepositoryProvider.future);
      await repo.syncFromDisk();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(content: const Text('已同步本地 /skills 目录')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '同步失败'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  @override
  Widget build(BuildContext context) => AppScaffold(
    title: 'Skills',
    actions: [
      IconButton(
        tooltip: '从磁盘同步',
        onPressed: _syncing ? null : _syncFromDisk,
        icon: _syncing
            ? const AppLoadingIndicator.small()
            : const QiaoyueIcon(QiaoyueIcons.refresh),
      ),
      IconButton(
        tooltip: '新建或导入 Skill',
        icon: const QiaoyueIcon(QiaoyueIcons.add),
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
          loading: () => const SettingsLoading('正在读取 Skills'),
          error: (error, _) => AppEmptyState(
            icon: QiaoyueIcons.error,
            title: '无法读取 Skills',
            message: error is Failure ? error.userMessage : '读取失败。',
            action: FilledButton.icon(
              style: AppControlStyle.inkPrimary(context, compact: true),
              onPressed: () => ref.invalidate(skillInstallationsProvider),
              icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
              label: const Text('重试'),
            ),
          ),
          data: (entries) => entries.isEmpty
              ? AppEmptyState(
                  title: '还没有 Skills',
                  message: '支持粘贴新建、GitHub、文件夹或 ZIP 导入，也可以直接让 AI 为你创建。',
                  action: FilledButton.icon(
                    style: AppControlStyle.inkPrimary(context),
                    onPressed: () =>
                        context.push('/settings/extensions/skills/import'),
                    icon: const QiaoyueIcon(QiaoyueIcons.add, size: 18),
                    label: const Text('新建 / 导入 Skill'),
                  ),
                )
              : settingsListView(
                  key: const PageStorageKey('skills-list'),
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                  children: [
                    QiaoyueGroupedCard(
                      children: [
                        for (final entry in entries)
                          QiaoyueSettingsRow(
                            icon: QiaoyueIcons.skill,
                            title: entry.snapshot.name,
                            subtitle: [
                              if (entry.snapshot.builtin) '内置',
                              entry.snapshot.slug,
                              '${entry.snapshot.resources.length} 个文件',
                              '${(entry.snapshot.size / 1024).toStringAsFixed(1)} KiB',
                            ].join(' · '),
                            showChevron: false,
                            trailing: AppElasticSwitch(
                              value: entry.enabled,
                              onChanged: (value) => unawaited(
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
                    const QiaoyueSectionHeader(title: '新建与导入'),
                    const SizedBox(height: 8),
                    QiaoyueGroupedCard(
                      children: [
                        QiaoyueSettingsRow(
                          icon: QiaoyueIcons.fileWrite,
                          title: '新建 / 粘贴 Markdown',
                          onTap: () => context.push(
                            '/settings/extensions/skills/import?mode=paste',
                          ),
                        ),
                        QiaoyueSettingsRow(
                          icon: QiaoyueIcons.globe,
                          title: '从 GitHub 导入',
                          onTap: () => context.push(
                            '/settings/extensions/skills/import?mode=github',
                          ),
                        ),
                        QiaoyueSettingsRow(
                          icon: QiaoyueIcons.folder,
                          title: '从文件夹导入',
                          onTap: () => context.push(
                            '/settings/extensions/skills/import?mode=local',
                          ),
                        ),
                        QiaoyueSettingsRow(
                          icon: QiaoyueIcons.fileArchive,
                          title: '从 ZIP 导入',
                          onTap: () => context.push(
                            '/settings/extensions/skills/import?mode=local',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        '目录：/skills/<名称>/',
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
