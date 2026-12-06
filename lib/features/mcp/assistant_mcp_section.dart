import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/repositories/mcp_server_repository.dart';

/// 助手编辑页中的 MCP 服务范围选择卡片。
class AssistantMcpSection extends ConsumerWidget {
  const AssistantMcpSection({
    super.key,
    required this.serverIds,
    required this.onChanged,
  });
  final Set<String> serverIds;
  final ValueChanged<Set<String>>? onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QiaoyueSectionHeader(
          title: 'MCP 服务',
          trailing: InkWell(
            onTap: onChanged == null
                ? null
                : () => context.push('/settings/extensions/mcp'),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              child: Text(
                '管理',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: onChanged == null ? qy.ink2 : qy.accent,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        ref
            .watch(mcpServersProvider)
            .when(
              loading: () => const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Center(child: AppLoadingIndicator.small()),
              ),
              error: (_, _) => Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => ref.invalidate(mcpServersProvider),
                  child: const Text('MCP 服务读取失败，点击重试'),
                ),
              ),
              data: (servers) => servers.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        '尚未添加 MCP 服务',
                        style: TextStyle(fontSize: 13, color: qy.ink2),
                      ),
                    )
                  : QiaoyueGroupedCard(
                      children: [
                        for (final entry in servers)
                          () {
                            final selected = serverIds.contains(
                              entry.profile.id,
                            );
                            final canToggle =
                                onChanged != null && !entry.profile.deleting;
                            void toggle(bool enabled) => onChanged!({
                              for (final id in serverIds)
                                if (enabled || id != entry.profile.id) id,
                              if (enabled) entry.profile.id,
                            });
                            return QiaoyueSettingsRow(
                              key: ValueKey('mcp-enable-${entry.profile.id}'),
                              icon: LucideIcons.plug,
                              title: entry.profile.name,
                              subtitle: entry.profile.deleting
                                  ? '正在删除'
                                  : !entry.profile.enabled
                                  ? '已停用'
                                  : entry.tools.isEmpty
                                  ? '尚无工具'
                                  : '${entry.tools.length} 个工具',
                              showChevron: false,
                              onTap: canToggle ? () => toggle(!selected) : null,
                              trailing: AppElasticSwitch(
                                value: selected,
                                onChanged: canToggle ? toggle : null,
                              ),
                            );
                          }(),
                      ],
                    ),
            ),
      ],
    );
  }
}
