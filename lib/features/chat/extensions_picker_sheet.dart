import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/assistant.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/models/skill_installation.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/mcp_server_repository.dart';
import '../../../data/repositories/skill_repository.dart';
import 'active_conversation.dart';
import 'chat_providers.dart';
import '../../core/widgets/icons/icons.dart';

enum _ExtensionsTab { skills, mcp }

/// 打开聊天内快捷扩展（Skills / MCP）开关底板。
Future<void> showExtensionsPickerSheet(BuildContext context) =>
    showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const ExtensionsPickerSheet(),
    );

/// 聊天内快捷切换当前助手绑定的 Skills 与 MCP 服务。
///
/// 输入：从 Riverpod 读取当前生效助手及已安装的 Skills / MCP 列表。
/// 输出：无返回值；用户点击「管理」可跳转对应设置页。
/// 副作用：切换开关时直接更新当前助手的 `skillIds` 或 `mcpServerIds`。
class ExtensionsPickerSheet extends ConsumerStatefulWidget {
  const ExtensionsPickerSheet({super.key});

  @override
  ConsumerState<ExtensionsPickerSheet> createState() =>
      _ExtensionsPickerSheetState();
}

class _ExtensionsPickerSheetState extends ConsumerState<ExtensionsPickerSheet> {
  _ExtensionsTab _tab = _ExtensionsTab.skills;
  bool _saving = false;

  Future<void> _toggleSkill(Assistant assistant, String skillId, bool enable) =>
      _updateAssistant(
        assistant.copyWith(
          skillIds: {
            for (final id in assistant.skillIds)
              if (enable || id != skillId) id,
            if (enable) skillId,
          },
        ),
      );

  Future<void> _toggleMcp(Assistant assistant, String serverId, bool enable) =>
      _updateAssistant(
        assistant.copyWith(
          mcpServerIds: {
            for (final id in assistant.mcpServerIds)
              if (enable || id != serverId) id,
            if (enable) serverId,
          },
        ),
      );

  Future<void> _updateAssistant(Assistant next) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final repo = await ref.read(assistantRepositoryProvider.future);
      await repo.save(next);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '更新扩展绑定失败'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _toggleGenerativeUi(Assistant assistant, bool enabled) async {
    if (_saving || assistant.generativeUiEnabled == enabled) return;
    setState(() => _saving = true);
    try {
      final repo = await ref.read(assistantRepositoryProvider.future);
      await repo.save(assistant.copyWith(generativeUiEnabled: enabled));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '更新设置失败'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _toggleWritingBlock(Assistant assistant, bool enabled) async {
    if (_saving || assistant.writingBlockEnabled == enabled) return;
    setState(() => _saving = true);
    try {
      final repo = await ref.read(assistantRepositoryProvider.future);
      await repo.save(assistant.copyWith(writingBlockEnabled: enabled));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '更新设置失败'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _openManagement(BuildContext context) {
    final route = _tab == _ExtensionsTab.skills
        ? '/settings/extensions/skills'
        : '/settings/extensions/mcp';
    Navigator.of(context).pop();
    unawaited(context.push(route));
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final active = ref.watch(activeConversationProvider);
    final assistant = ref.watch(currentAssistantProvider(active));
    final skillsAsync = ref.watch(skillInstallationsProvider);
    final mcpAsync = ref.watch(mcpServersProvider);

    final boundSkills = assistant?.skillIds.length ?? 0;
    final boundMcp = assistant?.mcpServerIds.length ?? 0;

    return AppSheet(
      title: '扩展能力',
      subtitle: assistant == null
          ? '管理当前助手可用的 Skills 与 MCP 服务'
          : '当前助手：${assistant.name} · 调整后下次对话立即生效',
      titleTrailing: TextButton(
        key: const ValueKey('extensions-open-manage'),
        onPressed: () => _openManagement(context),
        child: Text(
          '管理',
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            color: qy.accent,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (assistant != null) ...[
            QiaoyueGroupedCard(
              children: [
                QiaoyueSettingsRow(
                  icon: QiaoyueIcons.widget,
                  title: '生成式 UI',
                  subtitle: assistant.generativeUiEnabled ? '已开启' : '已关闭',
                  showChevron: false,
                  trailing: AppElasticSwitch(
                    key: const ValueKey('extensions-generative-ui-switch'),
                    value: assistant.generativeUiEnabled,
                    onChanged: _saving
                        ? null
                        : (enabled) => _toggleGenerativeUi(assistant, enabled),
                  ),
                  onTap: _saving
                      ? null
                      : () => _toggleGenerativeUi(
                          assistant,
                          !assistant.generativeUiEnabled,
                        ),
                ),
                QiaoyueSettingsRow(
                  icon: QiaoyueIcons.writingBlock,
                  title: '可编辑文案块',
                  subtitle: assistant.writingBlockEnabled ? '已开启' : '已关闭',
                  showChevron: false,
                  trailing: AppElasticSwitch(
                    key: const ValueKey('extensions-writing-block-switch'),
                    value: assistant.writingBlockEnabled,
                    onChanged: _saving
                        ? null
                        : (enabled) => _toggleWritingBlock(assistant, enabled),
                  ),
                  onTap: _saving
                      ? null
                      : () => _toggleWritingBlock(
                          assistant,
                          !assistant.writingBlockEnabled,
                        ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.m),
          ],
          QiaoyueSegmentedControl<_ExtensionsTab>(
            value: _tab,
            options: [
              (
                value: _ExtensionsTab.skills,
                label: boundSkills > 0 ? 'Skills ($boundSkills)' : 'Skills',
              ),
              (
                value: _ExtensionsTab.mcp,
                label: boundMcp > 0 ? 'MCP ($boundMcp)' : 'MCP',
              ),
            ],
            onChanged: (next) => setState(() => _tab = next),
          ),
          const SizedBox(height: AppSpacing.m),
          Expanded(
            child: _tab == _ExtensionsTab.skills
                ? _buildSkillsBody(context, assistant, skillsAsync)
                : _buildMcpBody(context, assistant, mcpAsync),
          ),
        ],
      ),
    );
  }

  Widget _buildSkillsBody(
    BuildContext context,
    Assistant? assistant,
    AsyncValue<List<SkillInstallation>> skillsAsync,
  ) {
    return skillsAsync.when(
      loading: () => const Center(child: AppLoadingIndicator()),
      error: (error, _) => AppEmptyState(
        icon: QiaoyueIcons.error,
        title: '无法读取 Skills',
        message: error is Failure ? error.userMessage : '读取失败',
        action: FilledButton.icon(
          style: AppControlStyle.inkPrimary(context, compact: true),
          onPressed: () => ref.invalidate(skillInstallationsProvider),
          icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
          label: const Text('重试'),
        ),
      ),
      data: (entries) {
        if (entries.isEmpty) {
          return AppEmptyState(
            icon: QiaoyueIcons.skill,
            title: '还没有 Skills',
            message: '可从模板粘贴创建、GitHub、文件夹或 ZIP 导入，也可以直接让助手为你创建。',
            action: FilledButton.icon(
              style: AppControlStyle.inkPrimary(context, compact: true),
              onPressed: () {
                Navigator.of(context).pop();
                unawaited(context.push('/settings/extensions/skills/import'));
              },
              icon: const QiaoyueIcon(QiaoyueIcons.add, size: 16),
              label: const Text('去导入 Skill'),
            ),
          );
        }
        return ListView(
          padding: const EdgeInsets.only(bottom: AppSpacing.xl),
          children: [
            QiaoyueGroupedCard(
              children: [
                for (final entry in entries)
                  () {
                    final selected =
                        assistant?.skillIds.contains(entry.id) ?? false;
                    final canToggle = assistant != null && !_saving;
                    return QiaoyueSettingsRow(
                      key: ValueKey('ext-skill-${entry.id}'),
                      icon: QiaoyueIcons.skill,
                      title: entry.snapshot.name,
                      subtitle: entry.enabled
                          ? (entry.snapshot.description.isEmpty
                                ? entry.snapshot.guestPath
                                : entry.snapshot.description)
                          : '已在全局停用',
                      showChevron: false,
                      onTap: canToggle
                          ? () => _toggleSkill(assistant, entry.id, !selected)
                          : null,
                      trailing: AppElasticSwitch(
                        value: selected,
                        onChanged: canToggle
                            ? (v) => _toggleSkill(assistant, entry.id, v)
                            : null,
                      ),
                    );
                  }(),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _buildMcpBody(
    BuildContext context,
    Assistant? assistant,
    AsyncValue<List<McpServerEntry>> mcpAsync,
  ) {
    return mcpAsync.when(
      loading: () => const Center(child: AppLoadingIndicator()),
      error: (error, _) => AppEmptyState(
        icon: QiaoyueIcons.error,
        title: '无法读取 MCP 服务',
        message: error is Failure ? error.userMessage : '读取失败',
        action: FilledButton.icon(
          style: AppControlStyle.inkPrimary(context, compact: true),
          onPressed: () => ref.invalidate(mcpServersProvider),
          icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
          label: const Text('重试'),
        ),
      ),
      data: (entries) {
        final active = entries.where((e) => !e.profile.deleting).toList();
        if (active.isEmpty) {
          return AppEmptyState(
            icon: QiaoyueIcons.mcp,
            title: '还没有 MCP 服务',
            message: '可手动添加、粘贴 mcpServers JSON 导入，或直接让助手帮你配置。',
            action: FilledButton.icon(
              style: AppControlStyle.inkPrimary(context, compact: true),
              onPressed: () {
                Navigator.of(context).pop();
                unawaited(context.push('/settings/extensions/mcp'));
              },
              icon: const QiaoyueIcon(QiaoyueIcons.add, size: 16),
              label: const Text('去配置 MCP'),
            ),
          );
        }
        return ListView(
          padding: const EdgeInsets.only(bottom: AppSpacing.xl),
          children: [
            QiaoyueGroupedCard(
              children: [
                for (final entry in active)
                  () {
                    final selected =
                        assistant?.mcpServerIds.contains(entry.profile.id) ??
                        false;
                    final canToggle = assistant != null && !_saving;
                    final transportLabel =
                        entry.profile.transport == McpTransport.stdio
                        ? '本地 stdio'
                        : 'HTTP';
                    final subtitle = !entry.profile.enabled
                        ? '已在全局停用'
                        : entry.protocolVersion == null
                        ? '$transportLabel · 未检查连接'
                        : '$transportLabel · ${entry.tools.length} 个工具';
                    return QiaoyueSettingsRow(
                      key: ValueKey('ext-mcp-${entry.profile.id}'),
                      icon: QiaoyueIcons.mcp,
                      title: entry.profile.name,
                      subtitle: subtitle,
                      showChevron: false,
                      onTap: canToggle
                          ? () => _toggleMcp(
                              assistant,
                              entry.profile.id,
                              !selected,
                            )
                          : null,
                      trailing: AppElasticSwitch(
                        value: selected,
                        onChanged: canToggle
                            ? (v) => _toggleMcp(assistant, entry.profile.id, v)
                            : null,
                      ),
                    );
                  }(),
              ],
            ),
          ],
        );
      },
    );
  }
}
