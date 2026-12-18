import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_control_style.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/repositories/mcp_server_repository.dart';
import '../../data/repositories/skill_repository.dart';

/// 助手「界面状态感知」三档单选底板（独立于暂停个性化）；
/// 返回 null 表示取消，否则返回包含目标覆盖值（null 表示继承全局）的记录。
Future<({bool? override})?> showAssistantUiPerceptionSheet(
  BuildContext context, {
  required bool? currentOverride,
  required bool globalEnabled,
}) => showAppOptionSheet<({bool? override})>(
  context: context,
  backgroundColor: Colors.transparent,
  builder: (sheetContext) {
    final options = <({String key, String label, bool? value})>[
      (
        key: 'inherit',
        label: '继承全局（${globalEnabled ? '开启' : '关闭'}）',
        value: null,
      ),
      (key: 'enabled', label: '此助手开启', value: true),
      (key: 'disabled', label: '此助手关闭', value: false),
    ];
    return AppSheet(
      title: '界面状态感知',
      fitContent: true,
      scrollableChild: false,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: QiaoyueGroupedCard(
          children: [
            for (final option in options)
              QiaoyueSettingsRow(
                key: ValueKey('assistant-ui-perception-${option.key}'),
                title: option.label,
                showChevron: false,
                trailing: currentOverride == option.value
                    ? QiaoyueIcon(
                        QiaoyueIcons.confirm,
                        size: 16,
                        color: sheetContext.qy.accent,
                      )
                    : null,
                onTap: () =>
                    Navigator.of(sheetContext).pop((override: option.value)),
              ),
          ],
        ),
      ),
    );
  },
);

/// 助手 Skills 多选底板（草稿修改，点「保存」返回新集合，取消返回 null）。
Future<Set<String>?> showAssistantSkillsSheet(
  BuildContext context, {
  required Set<String> initialIds,
}) => showAppOptionSheet<Set<String>>(
  context: context,
  backgroundColor: Colors.transparent,
  builder: (_) => _AssistantSkillsSheet(initialIds: initialIds),
);

class _AssistantSkillsSheet extends ConsumerStatefulWidget {
  const _AssistantSkillsSheet({required this.initialIds});

  final Set<String> initialIds;

  @override
  ConsumerState<_AssistantSkillsSheet> createState() =>
      _AssistantSkillsSheetState();
}

class _AssistantSkillsSheetState extends ConsumerState<_AssistantSkillsSheet> {
  late final Set<String> _draft = {...widget.initialIds};

  void _toggle(String id, bool enabled) {
    setState(() {
      if (enabled) {
        _draft.add(id);
      } else {
        _draft.remove(id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final skillsAsync = ref.watch(skillInstallationsProvider);
    final hasSkills = skillsAsync.value?.isNotEmpty == true;

    return AppSheet(
      title: 'Skills',
      fitContent: true,
      scrollableChild: false,
      titleTrailing: TextButton(
        key: const ValueKey('manage-skills-from-sheet'),
        onPressed: () {
          Navigator.of(context).pop();
          GoRouter.maybeOf(context)?.push('/settings/extensions/skills');
        },
        style: TextButton.styleFrom(
          foregroundColor: qy.accent,
          minimumSize: const Size(44, 36),
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        child: const Text('管理'),
      ),
      footer: hasSkills
          ? SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const ValueKey('assistant-skills-save'),
                style: AppControlStyle.inkPrimary(context),
                onPressed: () => Navigator.of(context).pop({..._draft}),
                child: const Text('保存'),
              ),
            )
          : null,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: skillsAsync.when(
          loading: () => const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(child: AppLoadingIndicator.small()),
          ),
          error: (_, _) => Center(
            child: TextButton(
              onPressed: () => ref.invalidate(skillInstallationsProvider),
              child: const Text('Skill 列表读取失败，点击重试'),
            ),
          ),
          data: (entries) {
            if (entries.isEmpty) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  '导入 Skill 后，可在这里为助手启用任务指导。',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13.5, color: qy.ink2),
                ),
              );
            }
            return QiaoyueGroupedCard(
              children: [
                for (final entry in entries)
                  QiaoyueSettingsRow(
                    key: ValueKey('skill-enable-${entry.id}'),
                    icon: QiaoyueIcons.skill,
                    title: entry.snapshot.name,
                    subtitle: entry.enabled
                        ? entry.snapshot.description
                        : '已在扩展管理中停用',
                    showChevron: false,
                    onTap: () => _toggle(entry.id, !_draft.contains(entry.id)),
                    trailing: AppElasticSwitch(
                      value: _draft.contains(entry.id),
                      onChanged: (v) => _toggle(entry.id, v),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 助手 MCP 服务多选底板（草稿修改，点「保存」返回新集合，取消返回 null）。
Future<Set<String>?> showAssistantMcpSheet(
  BuildContext context, {
  required Set<String> initialServerIds,
}) => showAppOptionSheet<Set<String>>(
  context: context,
  backgroundColor: Colors.transparent,
  builder: (_) => _AssistantMcpSheet(initialServerIds: initialServerIds),
);

class _AssistantMcpSheet extends ConsumerStatefulWidget {
  const _AssistantMcpSheet({required this.initialServerIds});

  final Set<String> initialServerIds;

  @override
  ConsumerState<_AssistantMcpSheet> createState() => _AssistantMcpSheetState();
}

class _AssistantMcpSheetState extends ConsumerState<_AssistantMcpSheet> {
  late final Set<String> _draft = {...widget.initialServerIds};

  void _toggle(String id, bool enabled) {
    setState(() {
      if (enabled) {
        _draft.add(id);
      } else {
        _draft.remove(id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final serversAsync = ref.watch(mcpServersProvider);
    final hasServers = serversAsync.value?.isNotEmpty == true;

    return AppSheet(
      title: 'MCP 服务',
      fitContent: true,
      scrollableChild: false,
      titleTrailing: TextButton(
        key: const ValueKey('manage-mcp-from-sheet'),
        onPressed: () {
          Navigator.of(context).pop();
          GoRouter.maybeOf(context)?.push('/settings/extensions/mcp');
        },
        style: TextButton.styleFrom(
          foregroundColor: qy.accent,
          minimumSize: const Size(44, 36),
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        child: const Text('管理'),
      ),
      footer: hasServers
          ? SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const ValueKey('assistant-mcp-save'),
                style: AppControlStyle.inkPrimary(context),
                onPressed: () => Navigator.of(context).pop({..._draft}),
                child: const Text('保存'),
              ),
            )
          : null,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: serversAsync.when(
          loading: () => const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(child: AppLoadingIndicator.small()),
          ),
          error: (_, _) => Center(
            child: TextButton(
              onPressed: () => ref.invalidate(mcpServersProvider),
              child: const Text('MCP 服务读取失败，点击重试'),
            ),
          ),
          data: (servers) {
            if (servers.isEmpty) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  '尚未添加 MCP 服务，点右上角「管理」去添加。',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13.5, color: qy.ink2),
                ),
              );
            }
            return QiaoyueGroupedCard(
              children: [
                for (final entry in servers)
                  QiaoyueSettingsRow(
                    key: ValueKey('mcp-enable-${entry.profile.id}'),
                    icon: QiaoyueIcons.mcp,
                    title: entry.profile.name,
                    subtitle: entry.profile.deleting
                        ? '正在删除'
                        : !entry.profile.enabled
                        ? '已停用'
                        : entry.tools.isEmpty
                        ? '尚无工具'
                        : '${entry.tools.length} 个工具',
                    showChevron: false,
                    onTap: entry.profile.deleting
                        ? null
                        : () => _toggle(
                            entry.profile.id,
                            !_draft.contains(entry.profile.id),
                          ),
                    trailing: AppElasticSwitch(
                      value: _draft.contains(entry.profile.id),
                      onChanged: entry.profile.deleting
                          ? null
                          : (v) => _toggle(entry.profile.id, v),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
