import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../core/widgets/settings_list_motion.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/datasources/local/settings_storage.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/repositories/mcp_server_repository.dart';
import '../chat/chat_providers.dart';
import 'mcp_json_import_sheet.dart';
import '../../core/widgets/icons/icons.dart';

/// 巧月 MCP 服务列表页：服务总览、标准 JSON 导入及工具暴露模式配置。
class McpServersPage extends StatelessWidget {
  const McpServersPage({super.key});

  Future<void> _openJsonImport(BuildContext context) async {
    final count = await showMcpJsonImportSheet(context);
    if (!context.mounted || count == null || count <= 0) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(buildAppSnackBar(content: Text('已导入 $count 个 MCP 服务')));
  }

  @override
  Widget build(BuildContext context) {
    return AppScaffold(
      title: 'MCP 服务',
      actions: [
        IconButton(
          key: const ValueKey('mcp-import-json-action'),
          tooltip: '从 JSON 导入',
          icon: const QiaoyueIcon(QiaoyueIcons.json),
          onPressed: () => unawaited(_openJsonImport(context)),
        ),
        IconButton(
          tooltip: '新增 MCP 服务',
          icon: const QiaoyueIcon(QiaoyueIcons.add),
          onPressed: () => context.push('/settings/extensions/mcp/new'),
        ),
      ],
      body: _McpServerList(onImportJson: () => _openJsonImport(context)),
    );
  }
}

class _McpServerList extends ConsumerWidget {
  const _McpServerList({required this.onImportJson});

  final Future<void> Function() onImportJson;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final assistants = ref.watch(assistantsProvider).value ?? const [];

    return ref
        .watch(mcpServersProvider)
        .when(
          skipLoadingOnReload: true,
          loading: () => const SettingsLoading('正在读取 MCP 服务'),
          error: (error, _) => AppEmptyState(
            icon: QiaoyueIcons.error,
            title: '无法读取 MCP 服务',
            message: error is Failure ? error.userMessage : '读取失败。',
            action: FilledButton.icon(
              style: AppControlStyle.inkPrimary(context, compact: true),
              onPressed: () => ref.invalidate(mcpServersProvider),
              icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
              label: const Text('重试'),
            ),
          ),
          data: (entries) => entries.isEmpty
              ? AppEmptyState(
                  title: '还没有 MCP 服务',
                  message:
                      '添加一个 HTTP / stdio 服务、粘贴 mcpServers JSON，或直接让助手帮你配置。',
                  action: Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton.icon(
                        style: AppControlStyle.inkPrimary(context),
                        icon: const QiaoyueIcon(QiaoyueIcons.add, size: 18),
                        label: const Text('添加服务'),
                        onPressed: () =>
                            context.push('/settings/extensions/mcp/new'),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('mcp-empty-import-json'),
                        style: AppControlStyle.secondaryOutlined(context),
                        icon: const QiaoyueIcon(QiaoyueIcons.json, size: 17),
                        label: const Text('导入 JSON'),
                        onPressed: () => unawaited(onImportJson()),
                      ),
                    ],
                  ),
                )
              : settingsListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                  children: [
                    QiaoyueGroupedCard(
                      children: [
                        for (final entry in entries)
                          _buildServerRow(context, entry, assistants),
                      ],
                    ),
                    const SizedBox(height: 20),
                    const QiaoyueSectionHeader(title: '工具暴露模式'),
                    const SizedBox(height: 8),
                    const _McpExposureModeSection(),
                    const SizedBox(height: 20),
                    const QiaoyueSectionHeader(title: '快速导入'),
                    const SizedBox(height: 8),
                    QiaoyueGroupedCard(
                      children: [
                        QiaoyueSettingsRow(
                          key: const ValueKey('mcp-row-import-json'),
                          icon: QiaoyueIcons.json,
                          title: '粘贴 mcpServers JSON',
                          onTap: () => unawaited(onImportJson()),
                        ),
                      ],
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
    final transportLabel = switch (entry.profile.transport) {
      McpTransport.stdio => '本地 stdio',
      McpTransport.sse => 'HTTP+SSE',
      McpTransport.streamableHttp => 'Streamable HTTP',
    };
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
      final resourceTotal =
          entry.resources.length + entry.resourceTemplates.length;
      final parts = <String>[
        transportLabel,
        '${entry.tools.length} 个工具',
        if (resourceTotal > 0) '$resourceTotal 项资源',
        if (entry.prompts.isNotEmpty) '${entry.prompts.length} 个提示词',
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
      icon: QiaoyueIcons.mcp,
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

class _McpExposureModeSection extends ConsumerStatefulWidget {
  const _McpExposureModeSection();

  @override
  ConsumerState<_McpExposureModeSection> createState() =>
      _McpExposureModeSectionState();
}

class _McpExposureModeSectionState
    extends ConsumerState<_McpExposureModeSection> {
  McpToolExposureMode _mode = McpToolExposureMode.auto;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _mode = ref.read(settingsStorageProvider).readMcpToolExposureMode();
  }

  Future<void> _select(McpToolExposureMode next) async {
    if (_saving || next == _mode) return;
    setState(() {
      _mode = next;
      _saving = true;
    });
    try {
      await ref.read(settingsStorageProvider).writeMcpToolExposureMode(next);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '保存模式失败'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _description(McpToolExposureMode mode) => switch (mode) {
    McpToolExposureMode.auto => '≤ $mcpAutoProxyThreshold 个工具直连，超出后自动按需代理',
    McpToolExposureMode.direct => '全部绑定工具直接注册给模型',
    McpToolExposureMode.proxy => '通过 mcp_search 与 mcp_call 按需检索调用',
  };

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QiaoyueSegmentedControl<McpToolExposureMode>(
          key: const ValueKey('mcp-exposure-mode'),
          value: _mode,
          options: const [
            (value: McpToolExposureMode.auto, label: '自动'),
            (value: McpToolExposureMode.direct, label: '直连'),
            (value: McpToolExposureMode.proxy, label: '按需代理'),
          ],
          onChanged: _saving ? null : (mode) => unawaited(_select(mode)),
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            _description(_mode),
            style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
          ),
        ),
      ],
    );
  }
}
