import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/tool_permission.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/repositories/mcp_server_repository.dart';
import '../execution/shizuku_display_tool.dart';
import 'http_tool.dart';
import 'tool_permission_rules_controller.dart';
import 'tool_presentation.dart';

enum _RuleChoice {
  modeDefault('跟随模式', '按当前权限模式处理'),
  allow('直接允许', '执行前不再弹窗确认'),
  ask('每次确认', '每次执行都等待确认'),
  deny('禁止执行', '直接拒绝该工具调用');

  const _RuleChoice(this.label, this.description);
  final String label;
  final String description;
}

const _fileTools = [
  'read_file',
  'list_files',
  'grep',
  'find',
  'write_file',
  'edit_file',
];

const _commandTools = [
  'shell',
  'android_shell',
  'root_device',
  'task_list',
  'task_output',
  'task_stop',
  'install_packages',
];

const _networkTools = ['web_search', 'web_fetch'];

const _deviceTools = [
  'list_apps',
  'open_app',
  'inspect_ui',
  'capture_screen',
  'click_node',
  'scroll',
  'input_text',
  'perform_gestures',
];

const _otherTools = [
  'system_info',
  'read_skill',
  'prepare_skill',
  'read_history',
  'read_memory',
  'write_memory',
  'generate_image',
  'generate_video',
  'wait_for_user',
  'submit_plan',
];

class _RuleTarget {
  const _RuleTarget({
    required this.icon,
    required this.label,
    required this.rule,
    this.subtitle,
    this.monoTitle = false,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final bool monoTitle;
  final ToolPermissionRule rule;
}

/// 巧月工具规则页：按能力分组的分组卡片、搜索过滤、32dp 行尾规则菜单与恢复默认。
class ToolPermissionRulesPage extends ConsumerStatefulWidget {
  const ToolPermissionRulesPage({super.key});

  @override
  ConsumerState<ToolPermissionRulesPage> createState() =>
      _ToolPermissionRulesPageState();
}

class _ToolPermissionRulesPageState
    extends ConsumerState<ToolPermissionRulesPage> {
  final _searchController = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _save(ToolPermissionRule target, _RuleChoice choice) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final warning = target.sourceKind == ToolSourceKind.mcp
          ? '之后运行中，此版本 MCP 工具的所有参数调用都无需确认。'
          : switch (target.toolName) {
              'shell' => '之后运行中的完整命令无需确认；此规则不限制文件、网络或子进程访问。',
              'install_packages' => '之后运行中的依赖安装无需确认，包括软件包安装脚本。',
              'http_request' =>
                '之后运行中的 ${target.action} 请求无需确认，范围包含所有目标地址与请求内容。',
              _ => null,
            };
      if (choice == _RuleChoice.allow && warning != null) {
        final confirmed = await showAppDialog<bool>(
          context: context,
          builder: (context) => AppDialog(
            title: '直接允许此工具？',
            icon: LucideIcons.shieldAlert,
            description: warning,
            content: const SizedBox.shrink(),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                style: AppControlStyle.inkPrimary(context, compact: true),
                onPressed: () => Navigator.pop(context, true),
                child: const Text('直接允许'),
              ),
            ],
          ),
        );
        if (confirmed != true || !mounted) return;
      }
      await ref.read(toolPermissionRulesControllerProvider.notifier).setRule(
        target,
        switch (choice) {
          _RuleChoice.modeDefault => null,
          _RuleChoice.allow => ToolPolicy.allow,
          _RuleChoice.ask => ToolPolicy.ask,
          _RuleChoice.deny => ToolPolicy.deny,
        },
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '工具规则保存失败'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _resetAll(List<ToolPermissionRule> rules) async {
    if (_saving || rules.isEmpty) return;
    final confirmed = await showQiaoyueConfirmDialog(
      context: context,
      title: '恢复默认规则？',
      message: '将清空 ${rules.length} 条自定义规则，全部工具恢复为「跟随模式」。',
      confirmLabel: '恢复默认',
      danger: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _saving = true);
    try {
      final controller = ref.read(
        toolPermissionRulesControllerProvider.notifier,
      );
      for (final rule in List<ToolPermissionRule>.of(rules)) {
        await controller.setRule(rule, null);
      }
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(buildAppSnackBar(content: const Text('已恢复默认工具规则')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '恢复默认失败'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  ToolPermissionRule _builtInTarget(String name, {String? action}) =>
      ToolPermissionRule(
        sourceKind: ToolSourceKind.builtIn,
        sourceId: 'builtIn',
        toolName: name,
        action: action,
        policy: ToolPolicy.ask,
      );

  String? _builtInSubtitle(String name) => switch (name) {
    'shell' => 'Ubuntu 工作区',
    'android_shell' => 'Shizuku 通道',
    'root_device' => 'Root 权限通道',
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final rules = ref.watch(toolPermissionRulesControllerProvider);
    final servers = ref.watch(mcpServersProvider);
    final savedList = rules.value ?? const <ToolPermissionRule>[];

    return PopScope(
      canPop: !_saving,
      child: AppScaffold(
        title: '工具规则',
        actions: [
          if (savedList.isNotEmpty)
            TextButton(
              onPressed: _saving ? null : () => _resetAll(savedList),
              style: TextButton.styleFrom(
                foregroundColor: qy.ink,
                minimumSize: const Size(48, 40),
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              child: const Text(
                '恢复默认',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ),
        ],
        body: rules.when(
          loading: () => const Center(child: AppLoadingIndicator()),
          error: (error, _) => AppEmptyState(
            icon: LucideIcons.circleAlert,
            title: '无法读取工具规则',
            message: error is Failure ? error.userMessage : '读取失败。',
            action: FilledButton.icon(
              style: AppControlStyle.inkPrimary(context, compact: true),
              onPressed: () =>
                  ref.invalidate(toolPermissionRulesControllerProvider),
              icon: const Icon(LucideIcons.rotateCw, size: 16),
              label: const Text('重试'),
            ),
          ),
          data: (value) {
            final groups = <({String title, List<_RuleTarget> items})>[
              (
                title: '文件',
                items: [
                  for (final name in _fileTools)
                    _RuleTarget(
                      icon: ToolPresentation.icon(name),
                      label: ToolPresentation.toolLabel(name),
                      rule: _builtInTarget(name),
                    ),
                ],
              ),
              (
                title: '命令与环境',
                items: [
                  for (final name in _commandTools)
                    _RuleTarget(
                      icon: ToolPresentation.icon(name),
                      label: ToolPresentation.toolLabel(name),
                      subtitle: _builtInSubtitle(name),
                      rule: _builtInTarget(name),
                    ),
                ],
              ),
              (
                title: '网络',
                items: [
                  for (final name in _networkTools)
                    _RuleTarget(
                      icon: ToolPresentation.icon(name),
                      label: ToolPresentation.toolLabel(name),
                      rule: _builtInTarget(name),
                    ),
                  for (final method in HttpRequestTool.methods)
                    _RuleTarget(
                      icon: LucideIcons.arrowLeftRight,
                      label: 'HTTP · $method',
                      rule: _builtInTarget('http_request', action: method),
                    ),
                ],
              ),
              (
                title: '应用操作',
                items: [
                  for (final name in _deviceTools)
                    _RuleTarget(
                      icon: ToolPresentation.icon(name),
                      label: ToolPresentation.toolLabel(name),
                      rule: _builtInTarget(name),
                    ),
                  for (final tool in virtualDisplayTools)
                    for (final action in ShizukuDisplayTool.actions)
                      _RuleTarget(
                        icon: LucideIcons.smartphone,
                        label:
                            '${ToolPresentation.toolLabel(tool)} · ${ToolPresentation.actionLabel(tool, action)}',
                        rule: _builtInTarget(tool, action: action),
                      ),
                ],
              ),
              (
                title: '记忆、技能与媒体',
                items: [
                  for (final name in _otherTools)
                    _RuleTarget(
                      icon: ToolPresentation.icon(name),
                      label: ToolPresentation.toolLabel(name),
                      rule: _builtInTarget(name),
                    ),
                ],
              ),
              for (final entry in servers.value ?? const [])
                if (entry.tools.isNotEmpty)
                  (
                    title: 'MCP · ${entry.profile.name}',
                    items: [
                      for (final tool in entry.tools)
                        _RuleTarget(
                          icon: LucideIcons.plug,
                          label: tool.source.originalName,
                          subtitle: tool.description.trim().isEmpty
                              ? null
                              : tool.description.trim(),
                          monoTitle: true,
                          rule: ToolPermissionRule(
                            sourceKind: ToolSourceKind.mcp,
                            sourceId: entry.profile.id,
                            toolName: tool.source.originalName,
                            definitionRevision: tool.source.definitionRevision,
                            policy: ToolPolicy.ask,
                          ),
                        ),
                    ],
                  ),
            ];

            final allKeys = {
              for (final g in groups)
                for (final item in g.items) item.rule.key,
            };
            final orphanTargets = [
              for (final rule in value)
                if (!allKeys.contains(rule.key))
                  _RuleTarget(
                    icon: LucideIcons.wrench,
                    label:
                        '${rule.toolName}${rule.action == null ? '' : ' · ${rule.action}'}',
                    subtitle: '暂不可用',
                    rule: rule,
                  ),
            ];
            if (orphanTargets.isNotEmpty) {
              groups.add((title: '其他已保存规则', items: orphanTargets));
            }

            final query = _searchController.text.trim().toLowerCase();
            final visibleGroups = [
              for (final g in groups)
                if (query.isEmpty)
                  g
                else
                  (
                    title: g.title,
                    items: g.items
                        .where(
                          (item) =>
                              item.label.toLowerCase().contains(query) ||
                              (item.subtitle?.toLowerCase().contains(query) ??
                                  false) ||
                              item.rule.toolName.toLowerCase().contains(
                                query,
                              ) ||
                              g.title.toLowerCase().contains(query),
                        )
                        .toList(),
                  ),
            ].where((g) => g.items.isNotEmpty).toList();

            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    '「跟随模式」按当前权限模式处理：计划模式不执行，基础模式需要确认，全权限模式直接执行。',
                    style: TextStyle(
                      fontSize: 13,
                      height: 20 / 13,
                      color: qy.ink2,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                QiaoyueSearchBar(
                  controller: _searchController,
                  hintText: '搜索工具',
                  onChanged: (_) => setState(() {}),
                ),
                if (visibleGroups.isEmpty) ...[
                  const SizedBox(height: 20),
                  Center(
                    child: Text(
                      '没有匹配的工具',
                      style: TextStyle(fontSize: 14, color: qy.ink2),
                    ),
                  ),
                ] else
                  for (final group in visibleGroups) ...[
                    const SizedBox(height: 20),
                    QiaoyueSectionHeader(title: group.title),
                    const SizedBox(height: 8),
                    QiaoyueGroupedCard(
                      children: [
                        for (final item in group.items)
                          _buildRuleRow(context, item, value),
                      ],
                    ),
                  ],
                if (servers.isLoading) ...[
                  const SizedBox(height: 16),
                  const Center(child: AppLoadingIndicator.small()),
                ],
                if (servers.hasError) ...[
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => ref.invalidate(mcpServersProvider),
                      icon: const Icon(LucideIcons.refreshCw, size: 15),
                      label: const Text('重新读取 MCP 工具'),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    '修改立即生效；正在运行的任务从下一步开始使用新规则。',
                    style: TextStyle(
                      fontSize: 12,
                      height: 18 / 12,
                      color: qy.ink2,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildRuleRow(
    BuildContext context,
    _RuleTarget item,
    List<ToolPermissionRule> rules,
  ) {
    final qy = context.qy;
    final saved = rules.where((r) => r.key == item.rule.key).firstOrNull;
    final stale =
        saved?.policy == ToolPolicy.allow &&
        saved?.definitionRevision != null &&
        saved?.definitionRevision != item.rule.definitionRevision;
    final choice = saved == null || stale
        ? _RuleChoice.modeDefault
        : switch (saved.policy) {
            ToolPolicy.allow => _RuleChoice.allow,
            ToolPolicy.ask => _RuleChoice.ask,
            ToolPolicy.deny => _RuleChoice.deny,
          };

    final subtitle = stale ? '工具定义已更新，旧允许规则不再生效' : item.subtitle;

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            ExcludeSemantics(
              child: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: qy.user,
                  borderRadius: AppRadius.innerAll,
                ),
                alignment: Alignment.center,
                child: Icon(item.icon, size: 18, color: qy.ink),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    item.label,
                    style: item.monoTitle
                        ? QiaoyueTypography.mono(
                            fontSize: 14,
                            height: 22,
                            fontWeight: FontWeight.w500,
                            color: qy.ink,
                          )
                        : TextStyle(
                            fontSize: 15,
                            height: 22 / 15,
                            fontWeight: FontWeight.w500,
                            color: qy.ink,
                          ),
                  ),
                  if (subtitle != null && subtitle.isNotEmpty) ...[
                    const SizedBox(height: 1),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        height: 18 / 13,
                        color: stale ? qy.err : qy.ink2,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            PopupMenuButton<_RuleChoice>(
              enabled: !_saving,
              initialValue: choice,
              color: qy.surface,
              surfaceTintColor: Colors.transparent,
              elevation: 4,
              shape: RoundedRectangleBorder(
                borderRadius: AppRadius.controlAll,
                side: BorderSide(color: qy.line),
              ),
              onSelected: (next) => _save(item.rule, next),
              itemBuilder: (context) => [
                for (final opt in _RuleChoice.values)
                  PopupMenuItem<_RuleChoice>(
                    value: opt,
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                opt.label,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: opt == choice
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: opt == _RuleChoice.deny
                                      ? qy.err
                                      : qy.ink,
                                ),
                              ),
                              Text(
                                opt.description,
                                style: TextStyle(fontSize: 12, color: qy.ink2),
                              ),
                            ],
                          ),
                        ),
                        if (opt == choice) ...[
                          const SizedBox(width: 8),
                          Icon(LucideIcons.check, size: 16, color: qy.accent),
                        ],
                      ],
                    ),
                  ),
              ],
              child: Container(
                height: 32,
                padding: const EdgeInsets.fromLTRB(10, 0, 6, 0),
                decoration: BoxDecoration(
                  color: qy.code,
                  borderRadius: AppRadius.tagAll,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      choice.label,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: choice == _RuleChoice.deny ? qy.err : qy.ink,
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(LucideIcons.chevronsUpDown, size: 14, color: qy.ink2),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
