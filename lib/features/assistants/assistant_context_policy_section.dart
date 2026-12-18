import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dropdown.dart';
import '../../core/widgets/app_expansion.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/memory_entry.dart';
import '../../data/models/personalization.dart';
import '../../data/models/tool_policy.dart';
import '../../data/repositories/personalization_repository.dart';
import 'assistant_style_override_sheet.dart';

enum _TriState { inherit, enabled, disabled }

const _inheritKey = '__inherit__';

String _approvalLabel(ToolPolicy policy) => switch (policy) {
  ToolPolicy.allow => '自动允许',
  ToolPolicy.ask => '写入前确认',
  ToolPolicy.deny => '禁止模型写入',
};

/// 助手级「记忆与个性化」分区：
/// - 顶部实时展示 [resolveEffectiveContextPolicy] 计算后的最终生效范围、后台更新模式与限制来源；
/// - 「恢复继承」真正清空全部策略覆盖为 `const AssistantContextPolicy()`；
/// - 收纳分项「交流风格覆盖」（兼容旧版自由文本预览转换）与按需收窄覆盖项。
class AssistantContextPolicySection extends ConsumerStatefulWidget {
  const AssistantContextPolicySection({
    required this.memoryScope,
    required this.policy,
    required this.styleOverride,
    required this.enabled,
    required this.onAccessScopeChanged,
    required this.onPolicyChanged,
    required this.onStyleOverrideChanged,
    super.key,
  });

  final MemoryScope memoryScope;
  final AssistantContextPolicy policy;
  final AssistantStyleOverride styleOverride;
  final bool enabled;

  /// null 表示清除助手读取范围覆盖，恢复继承全局。
  final ValueChanged<MemoryAccessScope?> onAccessScopeChanged;
  final ValueChanged<AssistantContextPolicy> onPolicyChanged;
  final ValueChanged<AssistantStyleOverride> onStyleOverrideChanged;

  @override
  ConsumerState<AssistantContextPolicySection> createState() =>
      _AssistantContextPolicySectionState();
}

class _AssistantContextPolicySectionState
    extends ConsumerState<AssistantContextPolicySection> {
  bool _showMore = false;

  _TriState _toTri(bool? value) => value == null
      ? _TriState.inherit
      : (value ? _TriState.enabled : _TriState.disabled);

  String _styleSubtitle(UserPreferences globalPrefs) {
    final style = widget.styleOverride;
    if (style.isEmpty) {
      final globalSummary = globalPrefs.styleSummary();
      return globalSummary.isEmpty ? '继承全局' : '继承全局（$globalSummary）';
    }
    if (style.isLegacyFreeTextOnly) {
      return '旧版文本：${style.legacyFreeText!.trim()}';
    }
    return style.assistantSummary();
  }

  String _styleBadge() {
    final style = widget.styleOverride;
    if (style.isEmpty) return '继承全局';
    if (style.isLegacyFreeTextOnly) return '旧版文本';
    return '已覆盖';
  }

  Future<void> _openStyleSheet(UserPreferences globalPrefs) async {
    final updated = await showAssistantStyleOverrideSheet(
      context,
      initial: widget.styleOverride,
      globalPreferences: globalPrefs,
    );
    if (updated != null && mounted) {
      widget.onStyleOverrideChanged(updated);
    }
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

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final global =
        ref.watch(personalizationSettingsProvider).value ??
        const GlobalPersonalizationSettings();
    final policy = widget.policy;
    final effective = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: policy,
      legacyAssistantMemoryScope: widget.memoryScope,
      hasProject: true,
    );
    final selectedReadKey = policy.memoryReadScope?.name ?? _inheritKey;
    final selectedWriteKey = policy.memoryWriteScope?.name ?? _inheritKey;
    final selectedBgModeKey = _resolvedBgModeKey(policy);
    final moreOverrideCount = _countMoreOverrides(policy);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _EffectivePolicySummaryCard(
          effective: effective,
          hasOverride: policy.hasAnyOverride,
          enabled: widget.enabled,
          onResetInherit: () =>
              widget.onPolicyChanged(const AssistantContextPolicy()),
        ),
        const SizedBox(height: 12),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: const ValueKey('assistant-style-override-row'),
              icon: QiaoyueIcons.modelParams,
              title: '交流风格覆盖',
              subtitle: _styleSubtitle(global.preferences),
              trailingText: _styleBadge(),
              onTap: widget.enabled
                  ? () => unawaited(_openStyleSheet(global.preferences))
                  : null,
            ),
          ],
        ),
        const SizedBox(height: 12),
        const QiaoyueFieldLabel('记忆读取范围'),
        AppDropdown<String>(
          key: const ValueKey('assistant-memory-access-scope'),
          label: '记忆读取范围',
          value: selectedReadKey,
          options: {
            _inheritKey: '继承全局（${global.memoryReadScope.label}）',
            for (final scope in MemoryAccessScope.values)
              scope.name: scope.label,
          },
          onChanged: widget.enabled
              ? (raw) => widget.onAccessScopeChanged(
                  raw == _inheritKey ? null : MemoryAccessScope.fromName(raw),
                )
              : null,
        ),
        const SizedBox(height: 12),
        const QiaoyueFieldLabel('后台记忆更新'),
        AppDropdown<String>(
          key: const ValueKey('assistant-background-update-mode'),
          label: '后台记忆更新',
          value: selectedBgModeKey,
          options: {
            _inheritKey: '继承全局（${global.dreaming.updateMode.label}）',
            for (final mode in MemoryUpdateMode.values) mode.name: mode.label,
          },
          onChanged: widget.enabled
              ? (raw) => widget.onPolicyChanged(
                  raw == _inheritKey
                      ? policy.copyWith(
                          clearBackgroundUpdateMode: true,
                          clearAutoConsolidationEnabled: true,
                        )
                      : policy.copyWith(
                          backgroundUpdateMode: MemoryUpdateMode.fromName(raw),
                          clearAutoConsolidationEnabled: true,
                        ),
                )
              : null,
        ),
        const SizedBox(height: 12),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: const ValueKey('toggle-assistant-policy-advanced'),
              icon: QiaoyueIcons.toolRules,
              title: '更多策略覆盖',
              showChevron: false,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  QiaoyueStatusPill(
                    label: moreOverrideCount > 0
                        ? '$moreOverrideCount 项覆盖'
                        : '继承全局',
                    tone: moreOverrideCount > 0
                        ? QiaoyuePillTone.progress
                        : QiaoyuePillTone.neutral,
                    showDot: false,
                  ),
                  const SizedBox(width: 6),
                  AppExpansionArrow(expanded: _showMore, color: qy.ink2),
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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _TriStateDropdown(
                  fieldKey: const ValueKey(
                    'assistant-personalization-override',
                  ),
                  label: '此助手个性化',
                  value: _toTri(policy.personalizationEnabled),
                  globalEnabled: global.personalizationEnabled,
                  enabledLabel: '此助手开启',
                  disabledLabel: '暂停此助手个性化',
                  enabled: widget.enabled,
                  onChanged: (next) => widget.onPolicyChanged(
                    next == _TriState.inherit
                        ? policy.copyWith(clearPersonalizationEnabled: true)
                        : policy.copyWith(
                            personalizationEnabled: next == _TriState.enabled,
                          ),
                  ),
                ),
                const SizedBox(height: 12),
                const QiaoyueFieldLabel('记忆写入范围'),
                AppDropdown<String>(
                  key: const ValueKey('assistant-memory-write-scope'),
                  label: '记忆写入范围',
                  value: selectedWriteKey,
                  options: {
                    _inheritKey: '继承全局（${global.memoryWriteScope.label}）',
                    for (final scope in MemoryAccessScope.values)
                      scope.name: scope.label,
                  },
                  onChanged: widget.enabled
                      ? (raw) => widget.onPolicyChanged(
                          raw == _inheritKey
                              ? policy.copyWith(clearMemoryWriteScope: true)
                              : policy.copyWith(
                                  memoryWriteScope: MemoryAccessScope.fromName(
                                    raw,
                                  ),
                                ),
                        )
                      : null,
                ),
                const SizedBox(height: 12),
                _WriteBanDropdown(
                  fieldKey: const ValueKey('assistant-memory-write-disabled'),
                  value: policy.memoryWriteDisabled,
                  globalWriteDisabled: global.memoryWriteDisabled,
                  enabled: widget.enabled,
                  onChanged: (next) => widget.onPolicyChanged(
                    next == null
                        ? policy.copyWith(clearMemoryWriteDisabled: true)
                        : policy.copyWith(memoryWriteDisabled: next),
                  ),
                ),
                const SizedBox(height: 12),
                const QiaoyueFieldLabel('主会话写入审批'),
                AppDropdown<String>(
                  key: const ValueKey('assistant-write-approval-override'),
                  label: '主会话写入审批',
                  value: policy.memoryWriteApproval?.name ?? _inheritKey,
                  options: {
                    _inheritKey:
                        '继承全局（${_approvalLabel(global.memoryWriteApproval)}）',
                    for (final p in ToolPolicy.values)
                      p.name: _approvalLabel(p),
                  },
                  onChanged: widget.enabled
                      ? (raw) => widget.onPolicyChanged(
                          raw == _inheritKey
                              ? policy.copyWith(clearMemoryWriteApproval: true)
                              : policy.copyWith(
                                  memoryWriteApproval: toolPolicyFromName(raw),
                                ),
                        )
                      : null,
                ),
                const SizedBox(height: 12),
                _TriStateDropdown(
                  fieldKey: const ValueKey('assistant-proactive-override'),
                  label: '主动记忆注入',
                  value: _toTri(policy.proactiveInjectionEnabled),
                  globalEnabled: global.proactiveInjectionEnabled,
                  enabled: widget.enabled,
                  onChanged: (next) => widget.onPolicyChanged(
                    next == _TriState.inherit
                        ? policy.copyWith(clearProactiveInjectionEnabled: true)
                        : policy.copyWith(
                            proactiveInjectionEnabled:
                                next == _TriState.enabled,
                          ),
                  ),
                ),
                const SizedBox(height: 12),
                _TriStateDropdown(
                  fieldKey: const ValueKey('assistant-recent-convs-override'),
                  label: '近期会话参考',
                  value: _toTri(policy.recentConversationsEnabled),
                  globalEnabled: global.recall.recentConversationsEnabled,
                  enabled: widget.enabled,
                  onChanged: (next) => widget.onPolicyChanged(
                    next == _TriState.inherit
                        ? policy.copyWith(clearRecentConversationsEnabled: true)
                        : policy.copyWith(
                            recentConversationsEnabled:
                                next == _TriState.enabled,
                          ),
                  ),
                ),
                const SizedBox(height: 12),
                _TriStateDropdown(
                  fieldKey: const ValueKey('assistant-cross-search-override'),
                  label: '跨会话历史搜索',
                  value: _toTri(policy.crossConversationSearchEnabled),
                  globalEnabled: global.recall.crossConversationSearchEnabled,
                  enabled: widget.enabled,
                  onChanged: (next) => widget.onPolicyChanged(
                    next == _TriState.inherit
                        ? policy.copyWith(
                            clearCrossConversationSearchEnabled: true,
                          )
                        : policy.copyWith(
                            crossConversationSearchEnabled:
                                next == _TriState.enabled,
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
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
      padding: const EdgeInsets.all(12),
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

class _WriteBanDropdown extends StatelessWidget {
  const _WriteBanDropdown({
    required this.fieldKey,
    required this.value,
    required this.globalWriteDisabled,
    required this.enabled,
    required this.onChanged,
  });

  final Key fieldKey;
  final bool? value;
  final bool globalWriteDisabled;
  final bool enabled;
  final ValueChanged<bool?> onChanged;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final currentKey = value == null
        ? _inheritKey
        : (value! ? 'disabled' : 'allowed');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(child: QiaoyueFieldLabel('记忆写入禁令')),
            if (value == false && globalWriteDisabled)
              Text('受全局禁止限制', style: TextStyle(fontSize: 11.5, color: qy.err)),
          ],
        ),
        AppDropdown<String>(
          key: fieldKey,
          label: '记忆写入禁令',
          value: currentKey,
          options: {
            _inheritKey: '继承全局（${globalWriteDisabled ? '禁止写入' : '允许按范围写入'}）',
            'allowed': '允许按范围写入',
            'disabled': '禁止所有写入（主会话与后台）',
          },
          onChanged: enabled
              ? (raw) => onChanged(switch (raw) {
                  _inheritKey => null,
                  'disabled' => true,
                  _ => false,
                })
              : null,
        ),
      ],
    );
  }
}

class _TriStateDropdown extends StatelessWidget {
  const _TriStateDropdown({
    required this.fieldKey,
    required this.label,
    required this.value,
    required this.globalEnabled,
    required this.enabled,
    required this.onChanged,
    this.enabledLabel = '此助手开启',
    this.disabledLabel = '此助手关闭',
  });

  final Key fieldKey;
  final String label;
  final _TriState value;
  final bool globalEnabled;
  final bool enabled;
  final ValueChanged<_TriState> onChanged;
  final String enabledLabel;
  final String disabledLabel;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: QiaoyueFieldLabel(label)),
            if (value == _TriState.enabled && !globalEnabled)
              Text('受全局关闭限制', style: TextStyle(fontSize: 11.5, color: qy.err)),
          ],
        ),
        AppDropdown<_TriState>(
          key: fieldKey,
          label: label,
          value: value,
          options: {
            _TriState.inherit: '继承全局（${globalEnabled ? '开启' : '关闭'}）',
            _TriState.enabled: enabledLabel,
            _TriState.disabled: disabledLabel,
          },
          onChanged: enabled ? onChanged : null,
        ),
      ],
    );
  }
}
