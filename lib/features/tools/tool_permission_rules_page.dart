import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_menu_anchor.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_motion.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/tool_permission.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/repositories/mcp_server_repository.dart';
import '../browser/browser_tool.dart';
import '../execution/shizuku_display_tool.dart';
import 'http_tool.dart';
import 'tool_permission_rules_controller.dart';
import 'tool_presentation.dart';
import '../../core/widgets/icons/icons.dart';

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
  'delegate_task',
  'read_skill',
  'read_ui_spec',
  'manage_skill',
  'manage_mcp',
  'tool_search',
  'mcp_search',
  'mcp_call',
  'read_history',
  'search_history',
  'read_conversation',
  'read_memory',
  'write_memory',
  'update_memory',
  'delete_memory',
  'generate_image',
  'generate_video',
  'wait_for_user',
  'ask_question',
];

class _RuleTarget {
  const _RuleTarget({
    required this.icon,
    required this.label,
    required this.rule,
    this.subtitle,
    this.monoTitle = false,
  });

  final QiaoyueIconData icon;
  final String label;
  final String? subtitle;
  final bool monoTitle;
  final ToolPermissionRule rule;
}

sealed class _RuleListEntry {
  const _RuleListEntry();
}

final class _RuleGroupHeaderEntry extends _RuleListEntry {
  const _RuleGroupHeaderEntry(this.title);
  final String title;
}

final class _RuleGroupRowEntry extends _RuleListEntry {
  const _RuleGroupRowEntry({
    required this.target,
    required this.isFirst,
    required this.isLast,
  });

  final _RuleTarget target;
  final bool isFirst;
  final bool isLast;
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
            icon: QiaoyueIcons.permissionAlert,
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
    'android_shell' => 'Android 宿主机命令（Root / Shizuku / 应用）',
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
            icon: QiaoyueIcons.error,
            title: '无法读取工具规则',
            message: error is Failure ? error.userMessage : '读取失败。',
            action: FilledButton.icon(
              style: AppControlStyle.inkPrimary(context, compact: true),
              onPressed: () =>
                  ref.invalidate(toolPermissionRulesControllerProvider),
              icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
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
                      icon: QiaoyueIcons.httpRequest,
                      label: 'HTTP · $method',
                      rule: _builtInTarget('http_request', action: method),
                    ),
                  for (final action in BrowserTool.actions)
                    _RuleTarget(
                      icon: ToolPresentation.icon(BrowserTool.toolName),
                      label:
                          '${ToolPresentation.toolLabel(BrowserTool.toolName)} · ${ToolPresentation.actionLabel(BrowserTool.toolName, action)}',
                      rule: _builtInTarget(
                        BrowserTool.toolName,
                        action: action,
                      ),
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
                        icon: QiaoyueIcons.virtualDisplay,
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
                          icon: QiaoyueIcons.mcp,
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
                    icon: QiaoyueIcons.tool,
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

            final rulesByKey = {for (final r in value) r.key: r};
            final flatItems = <_RuleListEntry>[];
            for (final group in visibleGroups) {
              flatItems.add(_RuleGroupHeaderEntry(group.title));
              for (var i = 0; i < group.items.length; i++) {
                flatItems.add(
                  _RuleGroupRowEntry(
                    target: group.items[i],
                    isFirst: i == 0,
                    isLast: i == group.items.length - 1,
                  ),
                );
              }
            }

            return CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  sliver: SliverToBoxAdapter(
                    child: QiaoyueSearchBar(
                      controller: _searchController,
                      hintText: '搜索工具',
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ),
                if (visibleGroups.isEmpty)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                    sliver: SliverToBoxAdapter(
                      child: Center(
                        child: Text(
                          '没有匹配的工具',
                          style: TextStyle(fontSize: 14, color: qy.ink2),
                        ),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverList.builder(
                      itemCount: flatItems.length,
                      itemBuilder: (context, index) =>
                          switch (flatItems[index]) {
                            _RuleGroupHeaderEntry(:final title) => Padding(
                              padding: const EdgeInsets.only(
                                top: 20,
                                bottom: 8,
                              ),
                              child: QiaoyueSectionHeader(title: title),
                            ),
                            _RuleGroupRowEntry(
                              :final target,
                              :final isFirst,
                              :final isLast,
                            ) =>
                              Container(
                                decoration: BoxDecoration(
                                  color: qy.surface,
                                  borderRadius: BorderRadius.vertical(
                                    top: isFirst
                                        ? const Radius.circular(14)
                                        : Radius.zero,
                                    bottom: isLast
                                        ? const Radius.circular(14)
                                        : Radius.zero,
                                  ),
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
                                    _buildRuleRow(
                                      context,
                                      target,
                                      rulesByKey[target.rule.key],
                                    ),
                                  ],
                                ),
                              ),
                          },
                    ),
                  ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (servers.isLoading) ...[
                          const SizedBox(height: 16),
                          const Center(child: AppLoadingIndicator.small()),
                        ],
                        if (servers.hasError) ...[
                          const SizedBox(height: 12),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              onPressed: () =>
                                  ref.invalidate(mcpServersProvider),
                              icon: const QiaoyueIcon(
                                QiaoyueIcons.refresh,
                                size: 15,
                              ),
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
    ToolPermissionRule? saved,
  ) {
    final qy = context.qy;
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
                child: QiaoyueIcon(item.icon, size: 18, color: qy.ink),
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
            _RuleChoiceMenu(
              enabled: !_saving,
              choice: choice,
              onSelected: (next) => _save(item.rule, next),
            ),
          ],
        ),
      ),
    );
  }
}

/// 巧月工具规则浮层菜单（严格对应 Set-Rule-Menu.dc.html：240dp 宽、圆角 14、
/// 52dp 行高、`sel` 选中底色、回弹勾选与 420ms 回弹/240ms 临界阻尼过渡）。
class _RuleChoiceMenu extends StatefulWidget {
  const _RuleChoiceMenu({
    required this.enabled,
    required this.choice,
    required this.onSelected,
  });

  final bool enabled;
  final _RuleChoice choice;
  final ValueChanged<_RuleChoice> onSelected;

  @override
  State<_RuleChoiceMenu> createState() => _RuleChoiceMenuState();
}

class _RuleChoiceMenuState extends State<_RuleChoiceMenu> {
  final _controller = MenuController();
  final _focus = FocusNode();
  AnimationStatus _status = AnimationStatus.dismissed;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    const menuWidth = 240.0;

    return AppMenuAnchor(
      controller: _controller,
      childFocusNode: _focus,
      onAnimationStatusChanged: (status) => _status = status,
      alignmentOffset: const Offset(-menuWidth, AppSpacing.xs),
      surfaceBuilder: (context, opacity, child) => FadeTransition(
        opacity: opacity,
        child: Material(
          color: qy.surface,
          shadowColor: qy.shadow,
          elevation: 8,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.cardAll,
            side: BorderSide(color: qy.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
      ),
      style: MenuStyle(
        alignment: AlignmentDirectional.bottomEnd,
        padding: const WidgetStatePropertyAll(EdgeInsets.all(4)),
        minimumSize: const WidgetStatePropertyAll(Size(menuWidth, 0)),
        maximumSize: WidgetStatePropertyAll(
          Size(
            menuWidth,
            (MediaQuery.sizeOf(context).height * 0.65).clamp(240.0, 520.0),
          ),
        ),
      ),
      menuChildren: [
        for (var i = 0; i < _RuleChoice.values.length; i++)
          Builder(
            builder: (context) {
              final opt = _RuleChoice.values[i];
              final selected = opt == widget.choice;
              return QiaoyueReveal(
                kind: QiaoyueRevealKind.up,
                delay: Duration(milliseconds: 20 + i * 28),
                child: AppMenuItemButton(
                  onPressed: widget.enabled
                      ? () => widget.onSelected(opt)
                      : null,
                  style: ButtonStyle(
                    minimumSize: const WidgetStatePropertyAll(Size(48, 52)),
                    padding: const WidgetStatePropertyAll(
                      EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    ),
                    backgroundColor: WidgetStatePropertyAll(
                      selected ? qy.sel : Colors.transparent,
                    ),
                    foregroundColor: WidgetStatePropertyAll(qy.ink),
                    shape: const WidgetStatePropertyAll(
                      RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
                    ),
                    animationDuration: reduced
                        ? Duration.zero
                        : AppMotion.effects,
                  ),
                  trailingIcon: QiaoyueBounceCheck(
                    selected: selected,
                    size: 18,
                    color: opt == _RuleChoice.deny ? qy.err : qy.ink,
                  ),
                  child: SizedBox(
                    width: menuWidth - 64,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          opt.label,
                          style: TextStyle(
                            fontSize: 14,
                            height: 20 / 14,
                            fontWeight: FontWeight.w600,
                            color: opt == _RuleChoice.deny ? qy.err : qy.ink,
                          ),
                        ),
                        Text(
                          opt.description,
                          style: TextStyle(
                            fontSize: 12,
                            height: 18 / 12,
                            color: qy.ink2,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
      ],
      builder: (context, controller, _) => Semantics(
        button: true,
        expanded: controller.isOpen,
        child: Material(
          color: qy.code,
          borderRadius: AppRadius.tagAll,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            focusNode: _focus,
            onTap: widget.enabled
                ? () => _status.isForwardOrCompleted
                      ? _controller.close()
                      : _controller.open()
                : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 32),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 4, 6, 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.choice.label,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: widget.choice == _RuleChoice.deny
                            ? qy.err
                            : qy.ink,
                      ),
                    ),
                    const SizedBox(width: 2),
                    QiaoyueIcon(
                      QiaoyueIcons.dropdown,
                      size: 14,
                      color: qy.ink2,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
