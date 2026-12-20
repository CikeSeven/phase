import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/failure.dart';
import '../../core/router/settings_material_page.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_empty_state.dart';
import '../../core/widgets/app_expansion.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/assistant.dart';
import '../../data/models/memory_entry.dart';
import '../../data/models/personalization.dart';
import '../../data/models/tool_policy.dart';
import '../../data/repositories/assistant_repository.dart';
import '../../data/repositories/personalization_repository.dart';
import '../chat/chat_controller.dart';

/// 推入助手级「记忆策略」独立子页。
Future<void> openAssistantMemoryPolicyPage(
  BuildContext context, {
  required String assistantId,
}) => Navigator.of(context).push<void>(
  SettingsMaterialPage(
    child: AssistantMemoryPolicyPage(assistantId: assistantId),
  ).createRoute(context),
);

String _approvalLabel(ToolPolicy policy) => switch (policy) {
  ToolPolicy.allow => '自动允许',
  ToolPolicy.ask => '写入前确认',
  ToolPolicy.deny => '禁止模型写入',
};

const _inheritKey = '__inherit__';

/// 助手级「记忆策略」独立子页：
/// - 顶部展示 [resolveEffectiveContextPolicy] 实时计算的生效策略、限制来源与「恢复继承」；
/// - 常用区收敛为「记忆读取范围」与「后台记忆更新」两项标准设置行；
/// - 7 项进阶覆盖默认折叠在「精细策略覆盖」中，全部走巧月单选底板，避免长表单堆叠下拉框。
///
/// 职责边界：
/// - 输入：助手 ID [assistantId] 与全局个性化配置流；
/// - 输出：草稿策略编辑与保存反馈；
/// - 副作用：经 [ChatController.updateAssistant] 持久化 `memoryScope` 与 `contextPolicy`。
class AssistantMemoryPolicyPage extends ConsumerStatefulWidget {
  const AssistantMemoryPolicyPage({required this.assistantId, super.key});

  final String assistantId;

  @override
  ConsumerState<AssistantMemoryPolicyPage> createState() =>
      _AssistantMemoryPolicyPageState();
}

class _AssistantMemoryPolicyPageState
    extends ConsumerState<AssistantMemoryPolicyPage> {
  Assistant? _assistant;
  MemoryScope _initialMemoryScope = MemoryScope.disabled;
  AssistantContextPolicy _initialPolicy = const AssistantContextPolicy();
  bool _initialAutoConsolidationIsLegacyDefault = false;

  MemoryScope _memoryScope = MemoryScope.disabled;
  AssistantContextPolicy _policy = const AssistantContextPolicy();
  bool _autoConsolidationIsLegacyDefault = false;
  bool _showMore = false;

  bool _loading = true;
  bool _saving = false;
  String? _loadError;

  int get _dirtyCount {
    var count = 0;
    if (_memoryScope != _initialMemoryScope) count++;
    if (_policy != _initialPolicy) count++;
    return count;
  }

  bool get _hasChanges => _dirtyCount > 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final repo = await ref.read(assistantRepositoryProvider.future);
      final assistant = await repo.getById(widget.assistantId);
      if (assistant == null) {
        if (mounted) {
          setState(() {
            _loadError = '助手已不存在。';
            _loading = false;
          });
        }
        return;
      }
      if (!mounted) return;
      final resolved = assistant.resolvedContextPolicy;
      final legacyDefault =
          assistant.contextPolicy == null &&
          assistant.memoryScope == MemoryScope.disabled;
      setState(() {
        _assistant = assistant;
        _initialMemoryScope = assistant.memoryScope;
        _initialPolicy = resolved;
        _initialAutoConsolidationIsLegacyDefault = legacyDefault;
        _memoryScope = _initialMemoryScope;
        _policy = _initialPolicy;
        _autoConsolidationIsLegacyDefault =
            _initialAutoConsolidationIsLegacyDefault;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadError = error is Failure ? error.userMessage : '读取记忆策略失败。';
        _loading = false;
      });
    }
  }

  void _discard() {
    setState(() {
      _memoryScope = _initialMemoryScope;
      _policy = _initialPolicy;
      _autoConsolidationIsLegacyDefault =
          _initialAutoConsolidationIsLegacyDefault;
    });
  }

  void _onMemoryAccessScopeChanged(MemoryAccessScope? access) {
    if (access == null) {
      final clearLegacy = _autoConsolidationIsLegacyDefault;
      setState(() {
        if (clearLegacy) {
          _autoConsolidationIsLegacyDefault = false;
          _policy = _policy.copyWith(
            clearMemoryReadScope: true,
            clearMemoryWriteScope: true,
            clearMemoryWriteDisabled: true,
            clearProactiveInjectionEnabled: true,
            clearAutoConsolidationEnabled: true,
            clearBackgroundUpdateMode: true,
          );
        } else {
          _policy = _policy.copyWith(clearMemoryReadScope: true);
        }
      });
      return;
    }

    final previous = _policy.memoryReadScope;
    final clearLegacy =
        _autoConsolidationIsLegacyDefault &&
        previous == MemoryAccessScope.none &&
        access != MemoryAccessScope.none;
    final syncWrite =
        clearLegacy ||
        access == MemoryAccessScope.none ||
        _policy.memoryWriteScope == previous;
    final nextProactive = access == MemoryAccessScope.none
        ? false
        : (previous == MemoryAccessScope.none
              ? true
              : _policy.proactiveInjectionEnabled);

    setState(() {
      _memoryScope = access.toLegacy();
      if (clearLegacy) {
        _autoConsolidationIsLegacyDefault = false;
      }
      _policy = _policy.copyWith(
        memoryReadScope: access,
        memoryWriteScope: syncWrite ? access : _policy.memoryWriteScope,
        proactiveInjectionEnabled: nextProactive,
        clearMemoryWriteDisabled: clearLegacy,
        clearAutoConsolidationEnabled: clearLegacy,
        clearBackgroundUpdateMode: clearLegacy,
      );
    });
  }

  void _updatePolicy(AssistantContextPolicy next) {
    setState(() {
      _policy = next;
      _autoConsolidationIsLegacyDefault = false;
      if (next.memoryReadScope != null) {
        _memoryScope = next.memoryReadScope!.toLegacy();
      }
    });
  }

  Future<void> _confirmLeave() async {
    final leave = await showQiaoyueConfirmDialog(
      context: context,
      title: '放弃未保存的更改？',
      message: '已修改 $_dirtyCount 项记忆策略，离开后不会保存。',
      confirmLabel: '放弃更改',
      cancelLabel: '继续编辑',
      danger: true,
      outlinedDanger: true,
    );
    if (leave && mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _save() async {
    final assistant = _assistant;
    if (_saving || _loading || _loadError != null || assistant == null) return;
    setState(() => _saving = true);
    final resolvedScope = _policy.memoryReadScope?.toLegacy() ?? _memoryScope;
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .updateAssistant(
            id: assistant.id,
            name: assistant.name,
            systemPrompt: assistant.systemPrompt,
            memoryScope: resolvedScope,
            contextPolicy: _policy,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('已保存记忆策略')));
      Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '保存记忆策略失败。'),
          ),
        );
    }
  }

  Future<String?> _pickOption({
    required String title,
    required String currentKey,
    required List<({String key, String label, String? description})> options,
  }) => showAppOptionSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => AppSheet(
      title: title,
      fitContent: true,
      scrollableChild: false,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: QiaoyueGroupedCard(
          children: [
            for (final option in options)
              QiaoyueSettingsRow(
                key: ValueKey('policy-option-${option.key}'),
                title: option.label,
                subtitle: option.description,
                showChevron: false,
                trailing: option.key == currentKey
                    ? QiaoyueIcon(
                        QiaoyueIcons.confirm,
                        size: 16,
                        color: sheetContext.qy.accent,
                      )
                    : null,
                onTap: () => Navigator.of(sheetContext).pop(option.key),
              ),
          ],
        ),
      ),
    ),
  );

  Future<void> _pickReadScope(GlobalPersonalizationSettings global) async {
    final picked = await _pickOption(
      title: '记忆读取范围',
      currentKey: _policy.memoryReadScope?.name ?? _inheritKey,
      options: [
        (
          key: _inheritKey,
          label: '继承全局（${global.memoryReadScope.label}）',
          description: null,
        ),
        for (final scope in MemoryAccessScope.values)
          (key: scope.name, label: scope.label, description: null),
      ],
    );
    if (picked == null || !mounted) return;
    _onMemoryAccessScopeChanged(
      picked == _inheritKey ? null : MemoryAccessScope.fromName(picked),
    );
  }

  Future<void> _pickBackgroundMode(GlobalPersonalizationSettings global) async {
    final currentKey = _resolvedBgModeKey(_policy);
    final picked = await _pickOption(
      title: '后台记忆更新',
      currentKey: currentKey,
      options: [
        (
          key: _inheritKey,
          label: '继承全局（${global.dreaming.updateMode.label}）',
          description: null,
        ),
        for (final mode in MemoryUpdateMode.values)
          (key: mode.name, label: mode.label, description: mode.description),
      ],
    );
    if (picked == null || !mounted) return;
    _updatePolicy(
      picked == _inheritKey
          ? _policy.copyWith(
              clearBackgroundUpdateMode: true,
              clearAutoConsolidationEnabled: true,
            )
          : _policy.copyWith(
              backgroundUpdateMode: MemoryUpdateMode.fromName(picked),
              clearAutoConsolidationEnabled: true,
            ),
    );
  }

  Future<void> _pickTriState({
    required String title,
    required bool? current,
    required bool globalEnabled,
    String enabledLabel = '此助手开启',
    String disabledLabel = '此助手关闭',
    required ValueChanged<bool?> onSelected,
  }) async {
    final currentKey = current == null
        ? _inheritKey
        : (current ? 'enabled' : 'disabled');
    final picked = await _pickOption(
      title: title,
      currentKey: currentKey,
      options: [
        (
          key: _inheritKey,
          label: '继承全局（${globalEnabled ? '开启' : '关闭'}）',
          description: null,
        ),
        (key: 'enabled', label: enabledLabel, description: null),
        (key: 'disabled', label: disabledLabel, description: null),
      ],
    );
    if (picked == null || !mounted) return;
    onSelected(switch (picked) {
      _inheritKey => null,
      'enabled' => true,
      _ => false,
    });
  }

  Future<void> _pickWriteScope(GlobalPersonalizationSettings global) async {
    final picked = await _pickOption(
      title: '记忆写入范围',
      currentKey: _policy.memoryWriteScope?.name ?? _inheritKey,
      options: [
        (
          key: _inheritKey,
          label: '继承全局（${global.memoryWriteScope.label}）',
          description: null,
        ),
        for (final scope in MemoryAccessScope.values)
          (key: scope.name, label: scope.label, description: null),
      ],
    );
    if (picked == null || !mounted) return;
    _updatePolicy(
      picked == _inheritKey
          ? _policy.copyWith(clearMemoryWriteScope: true)
          : _policy.copyWith(
              memoryWriteScope: MemoryAccessScope.fromName(picked),
            ),
    );
  }

  Future<void> _pickWriteBan(GlobalPersonalizationSettings global) async {
    final currentKey = _policy.memoryWriteDisabled == null
        ? _inheritKey
        : (_policy.memoryWriteDisabled! ? 'disabled' : 'allowed');
    final picked = await _pickOption(
      title: '记忆写入禁令',
      currentKey: currentKey,
      options: [
        (
          key: _inheritKey,
          label: '继承全局（${global.memoryWriteDisabled ? '禁止写入' : '允许按范围写入'}）',
          description: null,
        ),
        (key: 'allowed', label: '允许按范围写入', description: null),
        (key: 'disabled', label: '禁止所有写入（主会话与后台）', description: null),
      ],
    );
    if (picked == null || !mounted) return;
    _updatePolicy(switch (picked) {
      _inheritKey => _policy.copyWith(clearMemoryWriteDisabled: true),
      'disabled' => _policy.copyWith(memoryWriteDisabled: true),
      _ => _policy.copyWith(memoryWriteDisabled: false),
    });
  }

  Future<void> _pickWriteApproval(GlobalPersonalizationSettings global) async {
    final picked = await _pickOption(
      title: '主会话写入审批',
      currentKey: _policy.memoryWriteApproval?.name ?? _inheritKey,
      options: [
        (
          key: _inheritKey,
          label: '继承全局（${_approvalLabel(global.memoryWriteApproval)}）',
          description: null,
        ),
        for (final p in ToolPolicy.values)
          (key: p.name, label: _approvalLabel(p), description: null),
      ],
    );
    if (picked == null || !mounted) return;
    _updatePolicy(
      picked == _inheritKey
          ? _policy.copyWith(clearMemoryWriteApproval: true)
          : _policy.copyWith(memoryWriteApproval: toolPolicyFromName(picked)),
    );
  }

  String _resolvedBgModeKey(AssistantContextPolicy policy) {
    if (policy.backgroundUpdateMode != null) {
      return policy.backgroundUpdateMode!.name;
    }
    if (policy.autoConsolidationEnabled == false) {
      return MemoryUpdateMode.explicitOnly.name;
    }
    return _inheritKey;
  }

  String _bgModeLabel(
    AssistantContextPolicy policy,
    GlobalPersonalizationSettings global,
  ) {
    final key = _resolvedBgModeKey(policy);
    if (key == _inheritKey) {
      return '继承全局（${global.dreaming.updateMode.label}）';
    }
    return MemoryUpdateMode.fromName(key).label;
  }

  String _triStateSummary(
    bool? value,
    bool globalEnabled, {
    String enabledLabel = '此助手开启',
    String disabledLabel = '此助手关闭',
  }) {
    if (value == null) return '继承全局（${globalEnabled ? '开启' : '关闭'}）';
    if (value && !globalEnabled) return '$enabledLabel · 受全局关闭限制';
    return value ? enabledLabel : disabledLabel;
  }

  int _countMoreOverrides(AssistantContextPolicy policy) {
    var count = 0;
    if (policy.personalizationEnabled != null) count++;
    if (policy.memoryWriteScope != null) count++;
    if (policy.memoryWriteDisabled != null) count++;
    if (policy.memoryWriteApproval != null) count++;
    if (policy.proactiveInjectionEnabled != null) count++;
    if (policy.recentConversationsEnabled != null) count++;
    if (policy.crossConversationSearchEnabled != null) count++;
    return count;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final global =
        ref.watch(personalizationSettingsProvider).value ??
        const GlobalPersonalizationSettings();
    final effective = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: _policy,
      legacyAssistantMemoryScope: _memoryScope,
      assistantConversationPrivacyEnabled:
          _assistant?.conversationPrivacyEnabled ?? false,
      hasProject: true,
    );
    final moreCount = _countMoreOverrides(_policy);

    return PopScope(
      canPop: _saving || !_hasChanges,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_saving && _hasChanges) {
          unawaited(_confirmLeave());
        }
      },
      child: AppScaffold(
        title: '记忆策略',
        subtitle: _assistant?.name,
        actions: [
          if (!_loading && _loadError == null)
            IconButton(
              key: const ValueKey('save-memory-policy'),
              tooltip: _saving ? '正在保存策略' : '保存记忆策略',
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const AppLoadingIndicator.small(semanticsLabel: '正在保存策略')
                  : const QiaoyueIcon(QiaoyueIcons.confirm),
            ),
        ],
        bottomBar: !_loading && _loadError == null && _hasChanges
            ? QiaoyueSaveBar(
                dirtyCount: _dirtyCount,
                saving: _saving,
                onDiscard: _discard,
                onSave: _saving ? null : _save,
              )
            : null,
        body: _loading
            ? const Center(child: AppLoadingIndicator(semanticsLabel: '正在读取策略'))
            : _loadError != null
            ? AppEmptyState(
                icon: QiaoyueIcons.error,
                title: '无法读取记忆策略',
                message: _loadError!,
                action: FilledButton.icon(
                  style: AppControlStyle.inkPrimary(context, compact: true),
                  onPressed: _load,
                  icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
                  label: const Text('重试'),
                ),
              )
            : SingleChildScrollView(
                key: const ValueKey('assistant-memory-policy-scroll'),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _EffectivePolicySummaryCard(
                      effective: effective,
                      hasOverride: _policy.hasAnyOverride,
                      enabled: !_saving,
                      onResetInherit: () =>
                          _updatePolicy(const AssistantContextPolicy()),
                    ),
                    const SizedBox(height: 16),
                    const QiaoyueSectionHeader(title: '常用策略'),
                    const SizedBox(height: 8),
                    QiaoyueGroupedCard(
                      children: [
                        QiaoyueSettingsRow(
                          key: const ValueKey('assistant-memory-access-scope'),
                          icon: QiaoyueIcons.memory,
                          title: '记忆读取范围',
                          subtitle: _policy.memoryReadScope == null
                              ? '继承全局（${global.memoryReadScope.label}）'
                              : _policy.memoryReadScope!.label,
                          onTap: _saving ? null : () => _pickReadScope(global),
                        ),
                        QiaoyueSettingsRow(
                          key: const ValueKey(
                            'assistant-background-update-mode',
                          ),
                          icon: QiaoyueIcons.update,
                          title: '后台记忆更新',
                          subtitle: _bgModeLabel(_policy, global),
                          onTap: _saving
                              ? null
                              : () => _pickBackgroundMode(global),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    QiaoyueGroupedCard(
                      children: [
                        QiaoyueSettingsRow(
                          key: const ValueKey(
                            'toggle-assistant-policy-advanced',
                          ),
                          icon: QiaoyueIcons.toolRules,
                          title: '精细策略覆盖',
                          showChevron: false,
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              QiaoyueStatusPill(
                                label: moreCount > 0
                                    ? '$moreCount 项覆盖'
                                    : '继承全局',
                                tone: moreCount > 0
                                    ? QiaoyuePillTone.progress
                                    : QiaoyuePillTone.neutral,
                                showDot: false,
                              ),
                              const SizedBox(width: 6),
                              AppExpansionArrow(
                                expanded: _showMore,
                                color: qy.ink2,
                              ),
                            ],
                          ),
                          onTap: () => setState(() => _showMore = !_showMore),
                        ),
                      ],
                    ),
                    AppExpansionBody(
                      expanded: _showMore,
                      builder: (context) => Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: QiaoyueGroupedCard(
                          children: [
                            QiaoyueSettingsRow(
                              key: const ValueKey(
                                'assistant-personalization-override',
                              ),
                              title: '此助手个性化',
                              subtitle: _triStateSummary(
                                _policy.personalizationEnabled,
                                global.personalizationEnabled,
                                enabledLabel: '此助手开启',
                                disabledLabel: '暂停此助手个性化',
                              ),
                              onTap: _saving
                                  ? null
                                  : () => _pickTriState(
                                      title: '此助手个性化',
                                      current: _policy.personalizationEnabled,
                                      globalEnabled:
                                          global.personalizationEnabled,
                                      enabledLabel: '此助手开启',
                                      disabledLabel: '暂停此助手个性化',
                                      onSelected: (v) => _updatePolicy(
                                        v == null
                                            ? _policy.copyWith(
                                                clearPersonalizationEnabled:
                                                    true,
                                              )
                                            : _policy.copyWith(
                                                personalizationEnabled: v,
                                              ),
                                      ),
                                    ),
                            ),
                            QiaoyueSettingsRow(
                              key: const ValueKey(
                                'assistant-memory-write-scope',
                              ),
                              title: '记忆写入范围',
                              subtitle: _policy.memoryWriteScope == null
                                  ? '继承全局（${global.memoryWriteScope.label}）'
                                  : _policy.memoryWriteScope!.label,
                              onTap: _saving
                                  ? null
                                  : () => _pickWriteScope(global),
                            ),
                            QiaoyueSettingsRow(
                              key: const ValueKey(
                                'assistant-memory-write-disabled',
                              ),
                              title: '记忆写入禁令',
                              subtitle: _policy.memoryWriteDisabled == null
                                  ? '继承全局（${global.memoryWriteDisabled ? '禁止写入' : '允许按范围写入'}）'
                                  : (_policy.memoryWriteDisabled!
                                        ? '禁止所有写入（主会话与后台）'
                                        : (global.memoryWriteDisabled
                                              ? '允许按范围写入 · 受全局禁止限制'
                                              : '允许按范围写入')),
                              onTap: _saving
                                  ? null
                                  : () => _pickWriteBan(global),
                            ),
                            QiaoyueSettingsRow(
                              key: const ValueKey(
                                'assistant-write-approval-override',
                              ),
                              title: '主会话写入审批',
                              subtitle: _policy.memoryWriteApproval == null
                                  ? '继承全局（${_approvalLabel(global.memoryWriteApproval)}）'
                                  : _approvalLabel(
                                      _policy.memoryWriteApproval!,
                                    ),
                              onTap: _saving
                                  ? null
                                  : () => _pickWriteApproval(global),
                            ),
                            QiaoyueSettingsRow(
                              key: const ValueKey(
                                'assistant-proactive-override',
                              ),
                              title: '主动记忆注入',
                              subtitle: _triStateSummary(
                                _policy.proactiveInjectionEnabled,
                                global.proactiveInjectionEnabled,
                              ),
                              onTap: _saving
                                  ? null
                                  : () => _pickTriState(
                                      title: '主动记忆注入',
                                      current:
                                          _policy.proactiveInjectionEnabled,
                                      globalEnabled:
                                          global.proactiveInjectionEnabled,
                                      onSelected: (v) => _updatePolicy(
                                        v == null
                                            ? _policy.copyWith(
                                                clearProactiveInjectionEnabled:
                                                    true,
                                              )
                                            : _policy.copyWith(
                                                proactiveInjectionEnabled: v,
                                              ),
                                      ),
                                    ),
                            ),
                            QiaoyueSettingsRow(
                              key: const ValueKey(
                                'assistant-recent-convs-override',
                              ),
                              title: '近期会话参考',
                              subtitle: _triStateSummary(
                                _policy.recentConversationsEnabled,
                                global.recall.recentConversationsEnabled,
                              ),
                              onTap: _saving
                                  ? null
                                  : () => _pickTriState(
                                      title: '近期会话参考',
                                      current:
                                          _policy.recentConversationsEnabled,
                                      globalEnabled: global
                                          .recall
                                          .recentConversationsEnabled,
                                      onSelected: (v) => _updatePolicy(
                                        v == null
                                            ? _policy.copyWith(
                                                clearRecentConversationsEnabled:
                                                    true,
                                              )
                                            : _policy.copyWith(
                                                recentConversationsEnabled: v,
                                              ),
                                      ),
                                    ),
                            ),
                            QiaoyueSettingsRow(
                              key: const ValueKey(
                                'assistant-cross-search-override',
                              ),
                              title: '跨会话历史搜索',
                              subtitle: _triStateSummary(
                                _policy.crossConversationSearchEnabled,
                                global.recall.crossConversationSearchEnabled,
                              ),
                              onTap: _saving
                                  ? null
                                  : () => _pickTriState(
                                      title: '跨会话历史搜索',
                                      current: _policy
                                          .crossConversationSearchEnabled,
                                      globalEnabled: global
                                          .recall
                                          .crossConversationSearchEnabled,
                                      onSelected: (v) => _updatePolicy(
                                        v == null
                                            ? _policy.copyWith(
                                                clearCrossConversationSearchEnabled:
                                                    true,
                                              )
                                            : _policy.copyWith(
                                                crossConversationSearchEnabled:
                                                    v,
                                              ),
                                      ),
                                    ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

class _EffectivePolicySummaryCard extends StatelessWidget {
  const _EffectivePolicySummaryCard({
    required this.effective,
    required this.hasOverride,
    required this.enabled,
    required this.onResetInherit,
  });

  final EffectiveContextPolicy effective;
  final bool hasOverride;
  final bool enabled;
  final VoidCallback onResetInherit;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final hasRestrictions = effective.restrictionReasons.isNotEmpty;
    return Container(
      key: const ValueKey('assistant-effective-policy-summary'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.panelAll,
        border: Border.all(color: qy.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '当前生效策略',
                  style: TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
              ),
              if (hasOverride)
                InkWell(
                  key: const ValueKey('reset-assistant-context-policy'),
                  borderRadius: AppRadius.tagAll,
                  onTap: enabled ? onResetInherit : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      '恢复继承',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: enabled ? qy.accent : qy.ink2,
                      ),
                    ),
                  ),
                )
              else
                const QiaoyueStatusPill(
                  label: '继承全局',
                  tone: QiaoyuePillTone.neutral,
                  showDot: false,
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '读取：${effective.memoryReadScope.label} · 写入：${effective.memoryWriteScope.label}',
            style: TextStyle(fontSize: 12.5, height: 18 / 12.5, color: qy.ink3),
          ),
          const SizedBox(height: 2),
          Text(
            '后台更新：${effective.backgroundUpdateMode.label} · 主会话：${_approvalLabel(effective.memoryWriteApproval)}',
            style: TextStyle(fontSize: 12.5, height: 18 / 12.5, color: qy.ink3),
          ),
          if (effective.conversationPrivacyEnabled) ...[
            const SizedBox(height: 2),
            Text(
              '对话隐私：已开启（仅此助手会话互通）',
              style: TextStyle(
                fontSize: 12.5,
                height: 18 / 12.5,
                color: qy.ink3,
              ),
            ),
          ],
          if (hasRestrictions) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: qy.errBg,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.errBorder),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: QiaoyueIcon(
                      QiaoyueIcons.warning,
                      size: 14,
                      color: qy.err,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      effective.restrictionReasons.join('；'),
                      style: TextStyle(
                        fontSize: 12,
                        height: 18 / 12,
                        color: qy.err,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
