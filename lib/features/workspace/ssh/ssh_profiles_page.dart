import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_icon_badge.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/ssh_profile.dart';
import '../../../data/repositories/ssh_profile_repository.dart';
import 'ssh_connection_manager.dart';
import '../../../core/widgets/icons/icons.dart';

/// SSH 远程主机配置列表页（`/settings/workspaces/ssh`）。
class SshProfilesPage extends ConsumerWidget {
  const SshProfilesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profiles = ref.watch(sshProfilesStreamProvider);
    final qy = context.qy;

    return AppScaffold(
      title: 'SSH 远程主机',
      actions: [
        IconButton(
          tooltip: '添加 SSH 主机',
          onPressed: () => context.push('/settings/workspaces/ssh/new'),
          icon: const QiaoyueIcon(QiaoyueIcons.add, size: 20),
        ),
      ],
      body: profiles.when(
        loading: () => const Center(child: AppLoadingIndicator()),
        error: (error, _) => AppEmptyState(
          icon: QiaoyueIcons.serverOff,
          title: '无法读取 SSH 配置',
          message: error is Failure ? error.userMessage : '读取失败，请稍后重试',
          action: OutlinedButton(
            style: AppControlStyle.secondaryOutlined(context),
            onPressed: () => ref.invalidate(sshProfilesStreamProvider),
            child: const Text('重试'),
          ),
        ),
        data: (items) {
          if (items.isEmpty) {
            return AppEmptyState(
              icon: QiaoyueIcons.server,
              title: '尚未配置 SSH 远程主机',
              message:
                  '添加远程 Linux 服务器后，可在项目中绑定为远程工作区，并在工作台直接使用 SFTP 文件浏览与交互终端。',
              action: FilledButton.icon(
                style: AppControlStyle.inkPrimary(context),
                onPressed: () => context.push('/settings/workspaces/ssh/new'),
                icon: const QiaoyueIcon(QiaoyueIcons.add, size: 17),
                label: const Text('添加 SSH 主机'),
              ),
            );
          }

          return ListView(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.page,
              AppSpacing.s,
              AppSpacing.page,
              AppSpacing.xxl,
            ),
            children: [
              QiaoyueGroupedCard(
                children: [
                  for (final profile in items)
                    QiaoyueSettingsRow(
                      icon: QiaoyueIcons.server,
                      title: profile.name,
                      subtitle:
                          '${profile.endpointLabel} · ${profile.normalizedRemoteRoot}',
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          QiaoyueStatusPill(
                            label: profile.hasTrustedHostKey ? '已验指纹' : '待验证',
                            tone: profile.hasTrustedHostKey
                                ? QiaoyuePillTone.ready
                                : QiaoyuePillTone.neutral,
                            showDot: profile.hasTrustedHostKey,
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            tooltip: '删除主机',
                            iconSize: 17,
                            color: qy.ink2,
                            onPressed: () =>
                                _confirmDelete(context, ref, profile),
                            icon: const QiaoyueIcon(QiaoyueIcons.delete),
                          ),
                        ],
                      ),
                      onTap: () => context.push(
                        '/settings/workspaces/ssh/${profile.id}',
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    SshProfile profile,
  ) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AppDialog(
        title: '删除 ${profile.name}？',
        icon: QiaoyueIcons.warning,
        tone: AppTone.error,
        content: const Text(
          '删除后将清除保存的 SSH 凭据与指纹；已绑定此主机的项目会自动恢复为本地工作区，远端服务器文件不受影响。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: AppControlStyle.dangerPrimary(dialogContext, compact: true),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await ref.read(sshConnectionManagerProvider).disconnect(profile.id);
      final repo = await ref.read(sshProfileRepositoryProvider.future);
      await repo.delete(profile.id);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(buildAppSnackBar(content: Text('已删除 ${profile.name}')));
    } on Failure catch (failure) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(buildAppSnackBar(content: Text(failure.userMessage)));
    }
  }
}
