import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/error/failure.dart';
import '../../core/router/settings_material_page.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_empty_state.dart';
import '../../core/widgets/app_icon_badge.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../core/widgets/settings_list_motion.dart';
import '../../data/models/assistant.dart';
import '../../data/models/behavior_template_config.dart';
import '../../data/models/memory_consolidation.dart';
import '../../data/models/memory_entry.dart';
import '../../data/models/model_selection.dart';
import '../../data/models/personalization.dart';
import '../../data/repositories/mcp_server_repository.dart';
import '../../data/repositories/memory_consolidation_repository.dart';
import '../../data/repositories/memory_repository.dart';
import '../../data/repositories/personalization_repository.dart';
import '../../data/repositories/provider_profile_repository.dart';
import '../../data/repositories/skill_repository.dart';
import '../chat/chat_controller.dart';
import '../chat/context/prompt_assembly.dart';
import 'assistant_advanced_pages.dart';
import 'assistant_display_helpers.dart';
import 'assistant_extension_sheets.dart';
import 'assistant_memories_page.dart';
import 'assistant_memory_policy_page.dart';
import 'assistant_model_sheet.dart';
import 'assistant_profile_edit_page.dart';
import 'assistant_style_override_sheet.dart';

/// 巧月助手详情中心页（路由 `/assistants/:id`）：
/// 以标准巧月分组卡片呈现助手身份概览、人设与模型、专属记忆与记忆策略、能力与扩展及高级配置；
/// 开关、默认模型、交流风格与扩展选择即时持久化，长表单与策略矩阵分流至轻量子页。
///
/// 职责边界：
/// - 输入：目标助手 ID [assistantId] 及各只读实时状态流；
/// - 输出：分组详情页与各子页 / 底板导航入口；
/// - 副作用：经 [ChatController] 执行即时配置更新、切换当前助手或删除助手。
class AssistantDetailPage extends ConsumerStatefulWidget {
  const AssistantDetailPage({required this.assistantId, super.key});

  final String assistantId;

  @override
  ConsumerState<AssistantDetailPage> createState() =>
      _AssistantDetailPageState();
}

class _AssistantDetailPageState extends ConsumerState<AssistantDetailPage> {
  bool _saving = false;

  Future<void> _runMutation(
    Future<void> Function() action, {
    required String errorFallback,
    String? successMessage,
  }) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await action();
      if (!mounted) return;
      if (successMessage != null) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(buildAppSnackBar(content: Text(successMessage)));
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : errorFallback),
          ),
        );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _selectAsCurrent(Assistant assistant) => _runMutation(
    () =>
        ref.read(chatControllerProvider.notifier).selectAssistant(assistant.id),
    errorFallback: '切换当前助手失败。',
    successMessage: '已切换为「${assistant.name}」',
  );

  Future<void> _pickDefaultModel(Assistant assistant) async {
    if (_saving) return;
    var cleared = false;
    final picked = await showAssistantModelSheet(
      context,
      current: assistant.defaultModelSelection,
      onClear: assistant.defaultModelSelection == null
          ? null
          : () => cleared = true,
    );
    if (!mounted) return;
    if (cleared) {
      await _runMutation(
        () => ref
            .read(chatControllerProvider.notifier)
            .updateAssistant(
              id: assistant.id,
              name: assistant.name,
              systemPrompt: assistant.systemPrompt,
              clearDefaultModel: true,
            ),
        errorFallback: '清除默认模型失败。',
      );
      return;
    }
    if (picked == null) return;
    await _runMutation(
      () => ref
          .read(chatControllerProvider.notifier)
          .updateAssistant(
            id: assistant.id,
            name: assistant.name,
            systemPrompt: assistant.systemPrompt,
            defaultModelSelection: picked,
          ),
      errorFallback: '保存默认模型失败。',
    );
  }

  Future<void> _editStyleOverride(
    Assistant assistant,
    UserPreferences globalPrefs,
  ) async {
    if (_saving) return;
    final initial = AssistantStyleOverride.parse(assistant.styleOverride);
    final updated = await showAssistantStyleOverrideSheet(
      context,
      initial: initial,
      globalPreferences: globalPrefs,
    );
    if (updated == null || updated == initial || !mounted) return;
    final encoded = updated.encode();
    await _runMutation(
      () => ref
          .read(chatControllerProvider.notifier)
          .updateAssistant(
            id: assistant.id,
            name: assistant.name,
            systemPrompt: assistant.systemPrompt,
            styleOverride: encoded,
            clearStyleOverride: encoded == null,
          ),
      errorFallback: '保存交流风格失败。',
    );
  }

  Future<void> _toggleGenerativeUi(Assistant assistant, bool value) =>
      _runMutation(
        () => ref
            .read(chatControllerProvider.notifier)
            .updateAssistant(
              id: assistant.id,
              name: assistant.name,
              systemPrompt: assistant.systemPrompt,
              generativeUiEnabled: value,
            ),
        errorFallback: '更新生成式 UI 失败。',
      );

  Future<void> _toggleWritingBlock(Assistant assistant, bool value) =>
      _runMutation(
        () => ref
            .read(chatControllerProvider.notifier)
            .updateAssistant(
              id: assistant.id,
              name: assistant.name,
              systemPrompt: assistant.systemPrompt,
              writingBlockEnabled: value,
            ),
        errorFallback: '更新可编辑文案块失败。',
      );

  Future<void> _toggleConversationPrivacy(Assistant assistant, bool value) =>
      _runMutation(
        () => ref
            .read(chatControllerProvider.notifier)
            .updateAssistant(
              id: assistant.id,
              name: assistant.name,
              systemPrompt: assistant.systemPrompt,
              conversationPrivacyEnabled: value,
            ),
        errorFallback: '更新对话隐私设置失败。',
      );

  Future<void> _pickUiPerception(
    Assistant assistant,
    GlobalPersonalizationSettings global,
  ) async {
    if (_saving) return;
    final currentPolicy = assistant.resolvedContextPolicy;
    final picked = await showAssistantUiPerceptionSheet(
      context,
      currentOverride: currentPolicy.uiPerceptionEnabled,
      globalEnabled: global.uiPerceptionEnabled,
    );
    if (picked == null ||
        picked.override == currentPolicy.uiPerceptionEnabled ||
        !mounted) {
      return;
    }
    final nextPolicy = picked.override == null
        ? currentPolicy.copyWith(clearUiPerceptionEnabled: true)
        : currentPolicy.copyWith(uiPerceptionEnabled: picked.override);
    await _runMutation(
      () => ref
          .read(chatControllerProvider.notifier)
          .updateAssistant(
            id: assistant.id,
            name: assistant.name,
            systemPrompt: assistant.systemPrompt,
            contextPolicy: nextPolicy,
          ),
      errorFallback: '保存界面状态感知失败。',
    );
  }

  Future<void> _pickSkills(Assistant assistant) async {
    if (_saving) return;
    final picked = await showAssistantSkillsSheet(
      context,
      initialIds: assistant.skillIds,
    );
    if (picked == null || !mounted) return;
    await _runMutation(
      () => ref
          .read(chatControllerProvider.notifier)
          .updateAssistant(
            id: assistant.id,
            name: assistant.name,
            systemPrompt: assistant.systemPrompt,
            skillIds: picked,
          ),
      errorFallback: '保存 Skills 配置失败。',
    );
  }

  Future<void> _pickMcpServers(Assistant assistant) async {
    if (_saving) return;
    final picked = await showAssistantMcpSheet(
      context,
      initialServerIds: assistant.mcpServerIds,
    );
    if (picked == null || !mounted) return;
    await _runMutation(
      () => ref
          .read(chatControllerProvider.notifier)
          .updateAssistant(
            id: assistant.id,
            name: assistant.name,
            systemPrompt: assistant.systemPrompt,
            mcpServerIds: picked,
          ),
      errorFallback: '保存 MCP 服务配置失败。',
    );
  }

  void _openAssistantMemories(Assistant assistant) {
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      router.push('/assistants/${assistant.id}/memories');
    } else {
      Navigator.of(context).push<void>(
        SettingsMaterialPage(
          child: AssistantMemoriesPage(assistantId: assistant.id),
        ).createRoute(context),
      );
    }
  }

  Future<void> _confirmDelete(Assistant assistant) async {
    if (_saving || assistant.id == defaultAssistantId) return;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AppDialog(
        title: '删除助手？',
        description: '用这个助手的会话将改为使用「相月」。',
        icon: QiaoyueIcons.delete,
        tone: AppTone.error,
        content: Text(assistant.name),
        actions: [
          TextButton(
            key: const ValueKey('cancel-delete-assistant'),
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('confirm-delete-assistant'),
            style: AppControlStyle.dangerPrimary(context, compact: true),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _saving = true);
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .deleteAssistant(assistant.id);
      if (!mounted) return;
      context.pop();
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '删除助手失败。'),
          ),
        );
    }
  }

  String? _resolveModelLabel(ModelSelection? selection) {
    if (selection == null) return null;
    final profiles = ref.watch(providerProfilesProvider).value ?? const [];
    final profile = profiles
        .where((p) => p.id == selection.profileId)
        .firstOrNull;
    final model = profile?.models
        .where((m) => m.id == selection.modelId)
        .firstOrNull;
    return model?.label ?? selection.modelId;
  }

  String _modelSubtitle(ModelSelection? selection, String? label) {
    if (selection == null || label == null) return '跟随当前选择';
    return label;
  }

  String _styleSubtitle(
    AssistantStyleOverride style,
    UserPreferences globalPrefs,
  ) {
    if (style.isEmpty) {
      final globalSummary = globalPrefs.styleSummary();
      return globalSummary.isEmpty ? '继承全局' : '继承全局（$globalSummary）';
    }
    if (style.isLegacyFreeTextOnly) {
      return '旧版文本：${style.legacyFreeText!.trim()}';
    }
    return style.assistantSummary();
  }

  String _styleBadge(AssistantStyleOverride style) {
    if (style.isEmpty) return '继承全局';
    if (style.isLegacyFreeTextOnly) return '旧版';
    return '已覆盖';
  }

  String _skillsSubtitle(Assistant assistant) {
    final installed = ref.watch(skillInstallationsProvider).value ?? const [];
    if (installed.isEmpty) return '尚未导入技能';
    final selected = [
      for (final item in installed)
        if (assistant.skillIds.contains(item.id)) item.snapshot.name,
    ];
    if (selected.isEmpty) return '未启用（共 ${installed.length} 个可用）';
    if (selected.length <= 2) return selected.join('、');
    return '已启用 ${selected.length} / ${installed.length} 个';
  }

  String _mcpSubtitle(Assistant assistant) {
    final servers = ref.watch(mcpServersProvider).value ?? const [];
    if (servers.isEmpty) return '尚未添加服务';
    final selected = [
      for (final item in servers)
        if (assistant.mcpServerIds.contains(item.profile.id)) item.profile.name,
    ];
    if (selected.isEmpty) return '未启用（共 ${servers.length} 个可用）';
    if (selected.length <= 2) return selected.join('、');
    return '已启用 ${selected.length} / ${servers.length} 个';
  }

  String _behaviorTemplatesSubtitle(Assistant assistant) {
    final config =
        assistant.behaviorTemplateConfig ??
        AssistantBehaviorTemplateConfig.inherited;
    if (!config.hasAnyCustomization) return '默认行为模板';
    final customized = [
      for (final kind in BehaviorTemplateSlotKind.values)
        if (config.slotFor(kind).mode != BehaviorTemplateMode.inherit)
          kind.label,
    ];
    return '已调整：${customized.join('、')}';
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final assistantsAsync = ref.watch(assistantsProvider);
    final assistant = assistantsAsync.value
        ?.where((a) => a.id == widget.assistantId)
        .firstOrNull;
    final currentId = ref
        .watch(currentAssistantProvider(ref.watch(activeConversationProvider)))
        ?.id;
    final isCurrent = assistant != null && assistant.id == currentId;

    return AppScaffold(
      title: assistant?.name ?? '助手',
      actions: [
        if (assistant != null && !isCurrent)
          TextButton(
            key: const ValueKey('assistant-set-current'),
            onPressed: _saving ? null : () => _selectAsCurrent(assistant),
            style: TextButton.styleFrom(
              foregroundColor: qy.accent,
              minimumSize: const Size(48, 40),
              padding: const EdgeInsets.symmetric(horizontal: 10),
            ),
            child: const Text(
              '设为当前',
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
            ),
          ),
      ],
      body: assistantsAsync.when(
        skipLoadingOnReload: true,
        loading: () => const SettingsLoading('正在读取助手'),
        error: (error, _) => AppEmptyState(
          icon: QiaoyueIcons.error,
          title: '无法读取助手',
          message: error is Failure ? error.userMessage : '读取助手失败。',
          action: FilledButton.icon(
            style: AppControlStyle.inkPrimary(context, compact: true),
            onPressed: () => ref.invalidate(assistantsProvider),
            icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
            label: const Text('重试'),
          ),
        ),
        data: (_) {
          if (assistant == null) {
            return const AppEmptyState(
              icon: QiaoyueIcons.assistant,
              title: '助手已不存在',
              message: '返回助手列表查看其余助手。',
            );
          }
          return _buildBody(context, assistant, isCurrent: isCurrent);
        },
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    Assistant assistant, {
    required bool isCurrent,
  }) {
    final qy = context.qy;
    final global =
        ref.watch(personalizationSettingsProvider).value ??
        const GlobalPersonalizationSettings();
    final memories = ref.watch(memoriesProvider).value ?? const [];
    final assistantMemories = [
      for (final m in memories)
        if (m.scopeType == MemoryScopeType.assistant &&
            (m.ownerId ?? m.assistantId) == assistant.id)
          m,
    ];
    final now = DateTime.now();
    final activeMemoryCount = assistantMemories
        .where((m) => m.enabled && !m.isExpiredAt(now))
        .length;
    final awaitingJobs =
        ref.watch(awaitingApprovalConsolidationJobsProvider).value ?? const [];
    var pendingForAssistant = 0;
    for (final job in awaitingJobs) {
      if (job.status != ConsolidationJobStatus.awaitingApproval) continue;
      for (final op in job.pendingOps) {
        if (op.scopeType == MemoryScopeType.assistant &&
            op.ownerId == assistant.id) {
          pendingForAssistant++;
        }
      }
    }

    final mergedPersona = mergeAssistantIdentityAndPersona(
      assistant.identity,
      assistant.persona,
    );
    final displayBio = assistant.bio.trim().isNotEmpty
        ? assistant.bio.trim()
        : deriveAssistantBioFromPersona(mergedPersona);
    final modelLabel = _resolveModelLabel(assistant.defaultModelSelection);
    final styleOverride = AssistantStyleOverride.parse(assistant.styleOverride);

    final resolvedPolicy = assistant.resolvedContextPolicy;
    final effective = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: resolvedPolicy,
      legacyAssistantMemoryScope: assistant.memoryScope,
      assistantConversationPrivacyEnabled: assistant.conversationPrivacyEnabled,
      hasProject: true,
    );
    final uiPerceptionOverride = resolvedPolicy.uiPerceptionEnabled;
    final uiRestrictedByGlobal =
        uiPerceptionOverride == true && !global.uiPerceptionEnabled;
    final trimmedPrompt = assistant.systemPrompt.trim();
    final promptPreview = trimmedPrompt.isEmpty
        ? '未设置'
        : trimmedPrompt.split(RegExp(r'\r?\n')).first.trim();

    final memoriesSubtitle = assistantMemories.isEmpty
        ? '暂无专属记忆'
        : (activeMemoryCount == assistantMemories.length
              ? '$activeMemoryCount 条记忆'
              : '$activeMemoryCount 条启用 · 共 ${assistantMemories.length} 条');
    final policySubtitle =
        '${resolvedPolicy.hasAnyOverride ? '已覆盖' : '继承全局'} · 读取 ${effective.memoryReadScope.label} · ${effective.backgroundUpdateMode.label}';

    return settingsListView(
      key: const ValueKey('assistant-detail-scroll'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
      children: [
        QiaoyueGroupedCard(
          children: [
            InkWell(
              key: const ValueKey('assistant-identity-card'),
              onTap: _saving
                  ? null
                  : () => openAssistantProfileEditPage(
                      context,
                      assistantId: assistant.id,
                    ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        ExcludeSemantics(
                          child: AssistantAvatarBadge(
                            name: assistant.name,
                            avatar: assistant.avatar,
                            highlighted: isCurrent,
                            size: 46,
                            borderRadius: AppRadius.controlAll,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                assistant.name,
                                style: QiaoyueTypography.serif(
                                  fontSize: 18,
                                  height: 24,
                                  fontWeight: FontWeight.w600,
                                  color: qy.ink,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (displayBio.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  displayBio,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    height: 18 / 13,
                                    color: qy.ink2,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        ExcludeSemantics(
                          child: QiaoyueIcon(
                            QiaoyueIcons.edit,
                            size: 16,
                            color: qy.ink2,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (isCurrent)
                          const QiaoyueStatusPill(
                            key: ValueKey('assistant-detail-current-badge'),
                            label: '当前',
                            tone: QiaoyuePillTone.progress,
                          ),
                        if (assistant.conversationPrivacyEnabled)
                          const QiaoyueStatusPill(
                            key: ValueKey('assistant-detail-privacy-badge'),
                            label: '对话隐私',
                            tone: QiaoyuePillTone.neutral,
                            showDot: false,
                          ),
                        QiaoyueStatusPill(
                          label: '$activeMemoryCount 条专属记忆',
                          tone: QiaoyuePillTone.neutral,
                          showDot: false,
                        ),
                        if (modelLabel != null)
                          QiaoyueStatusPill(
                            label: modelLabel,
                            tone: QiaoyuePillTone.neutral,
                            showDot: false,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        const QiaoyueSectionHeader(title: '人设与模型'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: const ValueKey('assistant-profile-row'),
              icon: QiaoyueIcons.assistant,
              title: '身份与人格',
              subtitle: mergedPersona.isEmpty ? '未设置' : mergedPersona,
              onTap: _saving
                  ? null
                  : () => openAssistantProfileEditPage(
                      context,
                      assistantId: assistant.id,
                    ),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('pick-default-model'),
              icon: QiaoyueIcons.cloud,
              title: '默认模型',
              subtitle: _modelSubtitle(
                assistant.defaultModelSelection,
                modelLabel,
              ),
              onTap: _saving ? null : () => _pickDefaultModel(assistant),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('assistant-style-override-row'),
              icon: QiaoyueIcons.modelParams,
              title: '交流风格',
              subtitle: _styleSubtitle(styleOverride, global.preferences),
              trailingText: _styleBadge(styleOverride),
              onTap: _saving
                  ? null
                  : () => _editStyleOverride(assistant, global.preferences),
            ),
          ],
        ),
        const SizedBox(height: 20),
        const QiaoyueSectionHeader(title: '记忆与隐私'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: const ValueKey('assistant-open-memories'),
              icon: QiaoyueIcons.memory,
              title: '专属记忆',
              subtitle: memoriesSubtitle,
              trailing: pendingForAssistant > 0
                  ? QiaoyueStatusPill(
                      label: '待确认 $pendingForAssistant',
                      tone: QiaoyuePillTone.progress,
                    )
                  : null,
              onTap: () => _openAssistantMemories(assistant),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('assistant-open-memory-policy'),
              icon: QiaoyueIcons.toolRules,
              title: '记忆策略',
              subtitle: policySubtitle,
              trailing: effective.restrictionReasons.isNotEmpty
                  ? const QiaoyueStatusPill(
                      label: '受限',
                      tone: QiaoyuePillTone.warning,
                      showDot: false,
                    )
                  : null,
              onTap: _saving
                  ? null
                  : () => openAssistantMemoryPolicyPage(
                      context,
                      assistantId: assistant.id,
                    ),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('assistant-conversation-privacy-row'),
              icon: QiaoyueIcons.lock,
              title: '对话隐私',
              subtitle: '仅读取此助手会话，不与其他助手互通',
              showChevron: false,
              trailing: AppElasticSwitch(
                key: const ValueKey('assistant-conversation-privacy-switch'),
                value: assistant.conversationPrivacyEnabled,
                onChanged: _saving
                    ? null
                    : (v) => _toggleConversationPrivacy(assistant, v),
              ),
              onTap: _saving
                  ? null
                  : () => _toggleConversationPrivacy(
                      assistant,
                      !assistant.conversationPrivacyEnabled,
                    ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        const QiaoyueSectionHeader(title: '能力与扩展'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: const ValueKey('assistant-generative-ui-row'),
              icon: QiaoyueIcons.widget,
              title: '生成式 UI',
              showChevron: false,
              trailing: AppElasticSwitch(
                key: const ValueKey('assistant-generative-ui-switch'),
                value: assistant.generativeUiEnabled,
                onChanged: _saving
                    ? null
                    : (v) => _toggleGenerativeUi(assistant, v),
              ),
              onTap: _saving
                  ? null
                  : () => _toggleGenerativeUi(
                      assistant,
                      !assistant.generativeUiEnabled,
                    ),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('assistant-writing-block-row'),
              icon: QiaoyueIcons.writingBlock,
              title: '可编辑文案块',
              showChevron: false,
              trailing: AppElasticSwitch(
                key: const ValueKey('assistant-writing-block-switch'),
                value: assistant.writingBlockEnabled,
                onChanged: _saving
                    ? null
                    : (v) => _toggleWritingBlock(assistant, v),
              ),
              onTap: _saving
                  ? null
                  : () => _toggleWritingBlock(
                      assistant,
                      !assistant.writingBlockEnabled,
                    ),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('assistant-ui-perception-row'),
              icon: QiaoyueIcons.inspectUI,
              title: '界面状态感知',
              subtitle: uiRestrictedByGlobal
                  ? '受全局扩展设置关闭限制'
                  : (uiPerceptionOverride == null
                        ? '继承全局（${global.uiPerceptionEnabled ? '开启' : '关闭'}）'
                        : null),
              trailing: uiRestrictedByGlobal
                  ? const QiaoyueStatusPill(
                      label: '受限',
                      tone: QiaoyuePillTone.warning,
                      showDot: false,
                    )
                  : null,
              trailingText: uiRestrictedByGlobal
                  ? null
                  : (uiPerceptionOverride == null
                        ? '继承全局'
                        : (uiPerceptionOverride ? '开启' : '关闭')),
              onTap: _saving
                  ? null
                  : () => _pickUiPerception(assistant, global),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('assistant-skills-row'),
              icon: QiaoyueIcons.skill,
              title: 'Skills',
              subtitle: _skillsSubtitle(assistant),
              onTap: _saving ? null : () => _pickSkills(assistant),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('assistant-mcp-row'),
              icon: QiaoyueIcons.mcp,
              title: 'MCP 服务',
              subtitle: _mcpSubtitle(assistant),
              onTap: _saving ? null : () => _pickMcpServers(assistant),
            ),
          ],
        ),
        const SizedBox(height: 20),
        const QiaoyueSectionHeader(title: '高级'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: const ValueKey('assistant-system-prompt-row'),
              icon: QiaoyueIcons.prompt,
              title: '自定义系统提示词',
              subtitle: promptPreview,
              trailingText: trimmedPrompt.isEmpty
                  ? null
                  : '${trimmedPrompt.length} 字',
              onTap: _saving
                  ? null
                  : () => openAssistantSystemPromptPage(
                      context,
                      assistantId: assistant.id,
                    ),
            ),
            QiaoyueSettingsRow(
              key: const ValueKey('assistant-behavior-templates-row'),
              icon: QiaoyueIcons.fileCode,
              title: '对话行为模板',
              subtitle: _behaviorTemplatesSubtitle(assistant),
              onTap: _saving
                  ? null
                  : () => openAssistantBehaviorTemplatesPage(
                      context,
                      assistantId: assistant.id,
                    ),
            ),
          ],
        ),
        if (assistant.id != defaultAssistantId) ...[
          const SizedBox(height: 24),
          const QiaoyueSectionHeader(title: '危险操作', danger: true),
          const SizedBox(height: 8),
          QiaoyueGroupedCard(
            children: [
              QiaoyueSettingsRow(
                key: const ValueKey('delete-assistant'),
                icon: QiaoyueIcons.delete,
                title: '删除助手',
                subtitle: '用这个助手的会话改为使用「相月」',
                danger: true,
                showChevron: false,
                onTap: _saving ? null : () => _confirmDelete(assistant),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
