import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_list_skeleton.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/repositories/mcp_server_repository.dart';
import '../chat/chat_providers.dart';

/// 巧月 MCP 服务列表页（严格对应 Set-MCP.dc.html 与 Set-Empty-MCP.dc.html）。
class McpServersPage extends StatelessWidget {
  const McpServersPage({super.key});
  @override
  Widget build(BuildContext context) {
    return AppScaffold(
      title: 'MCP 服务',
      actions: [
        IconButton(
          tooltip: '新增 MCP 服务',
          icon: const Icon(LucideIcons.plus),
          onPressed: () => context.push('/settings/extensions/mcp/new'),
        ),
      ],
      body: const _McpServerList(),
    );
  }
}

class _McpServerList extends ConsumerWidget {
  const _McpServerList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final assistants = ref.watch(assistantsProvider).value ?? const [];

    return ref
        .watch(mcpServersProvider)
        .when(
          skipLoadingOnReload: true,
          loading: () => const AppListSkeleton(label: '正在读取 MCP 服务'),
          error: (error, _) => AppEmptyState(
            icon: LucideIcons.circleAlert,
            title: '无法读取 MCP 服务',
            message: error is Failure ? error.userMessage : '读取失败。',
            action: FilledButton.icon(
              style: AppControlStyle.inkPrimary(context, compact: true),
              onPressed: () => ref.invalidate(mcpServersProvider),
              icon: const Icon(LucideIcons.rotateCw, size: 16),
              label: const Text('重试'),
            ),
          ),
          data: (entries) => entries.isEmpty
              ? AppEmptyState(
                  title: '还没有 MCP 服务',
                  message: '添加一个 Streamable HTTP 或本地 stdio 服务，发现工具后在助手里启用。',
                  action: FilledButton.icon(
                    style: AppControlStyle.inkPrimary(context),
                    icon: const Icon(LucideIcons.plus, size: 18),
                    label: const Text('添加服务'),
                    onPressed: () =>
                        context.push('/settings/extensions/mcp/new'),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        '连接远程或本地的工具服务，发现工具后在助手里选择使用范围。',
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
                          _buildServerRow(context, entry, assistants),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        '本地 stdio 服务在 Ubuntu 工作区里运行，需要先装好 Node.js 或 Python。',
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

  Widget _buildServerRow(
    BuildContext context,
    McpServerEntry entry,
    List<dynamic> assistants,
  ) {
    final transportLabel = entry.profile.transport == McpTransport.stdio
        ? '本地 stdio'
        : 'Streamable HTTP';
    final assistantCount = assistants
        .where(
          (a) => (a.mcpServerIds as Set<String>).contains(entry.profile.id),
        )
        .length;

    final String subtitle;
    if (entry.profile.deleting) {
      subtitle = '凭据清理未完成，可进入重试删除';
    } else if (entry.protocolVersion == null) {
      subtitle = '$transportLabel · 还没检查连接';
    } else {
      final parts = <String>[
        transportLabel,
        '${entry.tools.length} 个工具',
        if (assistantCount > 0) '$assistantCount 个助手可用',
      ];
      subtitle = parts.join(' · ');
    }

    final (pillLabel, pillTone) = entry.profile.deleting
        ? ('待清理', QiaoyuePillTone.warning)
        : entry.profile.enabled
        ? ('已启用', QiaoyuePillTone.ready)
        : ('已停用', QiaoyuePillTone.neutral);

    return QiaoyueSettingsRow(
      icon: LucideIcons.plug,
      title: entry.profile.name,
      subtitle: subtitle,
      trailing: QiaoyueStatusPill(
        label: pillLabel,
        tone: pillTone,
        showDot: pillTone != QiaoyuePillTone.neutral,
      ),
      onTap: () => context.push('/settings/extensions/mcp/${entry.profile.id}'),
    );
  }
}
