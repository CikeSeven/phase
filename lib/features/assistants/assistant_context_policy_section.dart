import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dropdown.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/memory_entry.dart';
import '../../data/models/personalization.dart';
import '../../data/models/tool_policy.dart';
import '../../data/repositories/personalization_repository.dart';
import '../settings/personalization_sections.dart';

enum _TriState { inherit, enabled, disabled }

/// 助手级记忆与上下文策略分区：支持四档读写范围（含项目记忆）与可展开的细粒度覆盖，并提示全局上限约束。
class AssistantContextPolicySection extends ConsumerStatefulWidget {
  const AssistantContextPolicySection({
    required this.memoryScope,
    required this.policy,
    required this.enabled,
    required this.onAccessScopeChanged,
    required this.onPolicyChanged,
    super.key,
  });

  final MemoryScope memoryScope;
  final AssistantContextPolicy policy;
  final bool enabled;
  final ValueChanged<MemoryAccessScope> onAccessScopeChanged;
  final ValueChanged<AssistantContextPolicy> onPolicyChanged;

  @override
  ConsumerState<AssistantContextPolicySection> createState() =>
      _AssistantContextPolicySectionState();
}

class _AssistantContextPolicySectionState
    extends ConsumerState<AssistantContextPolicySection> {
  bool _showAdvanced = false;

  _TriState _toTri(bool? value) => value == null
      ? _TriState.inherit
      : (value ? _TriState.enabled : _TriState.disabled);

  String _triLabel(bool? value, bool globalValue) {
    if (value == null) return '继承全局（${globalValue ? '开启' : '关闭'}）';
    return value ? '此助手开启' : '此助手关闭';
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final global =
        ref.watch(personalizationSettingsProvider).value ??
        const GlobalPersonalizationSettings();
    final policy = widget.policy;
    final selectedAccessScope =
        policy.memoryReadScope ??
        MemoryAccessScope.fromLegacy(widget.memoryScope);
    final effective = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: policy,
      legacyAssistantMemoryScope: widget.memoryScope,
      hasProject: true,
    );
    final restrictedByGlobal =
        !global.personalizationEnabled || !global.memoryEnabled;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QiaoyueSectionHeader(
          title: '记忆与上下文策略',
          trailing: policy.hasAnyOverride
              ? InkWell(
                  key: const ValueKey('reset-assistant-context-policy'),
                  borderRadius: AppRadius.tagAll,
                  onTap: widget.enabled
                      ? () {
                          final base =
                              selectedAccessScope == MemoryAccessScope.none
                              ? const AssistantContextPolicy(
                                  memoryReadScope: MemoryAccessScope.none,
                                  memoryWriteScope: MemoryAccessScope.none,
                                  proactiveInjectionEnabled: false,
                                  autoConsolidationEnabled: false,
                                )
                              : AssistantContextPolicy(
                                  memoryReadScope: selectedAccessScope,
                                  memoryWriteScope: selectedAccessScope,
                                  memoryWriteApproval: ToolPolicy.ask,
                                  proactiveInjectionEnabled: true,
                                );
                          widget.onPolicyChanged(base);
                        }
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      '恢复默认覆盖',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: qy.accent,
                      ),
                    ),
                  ),
                )
              : null,
        ),
        const SizedBox(height: 8),
        if (restrictedByGlobal) ...[
          QiaoyueStatusBanner(
            icon: QiaoyueIcons.warning,
            title: !global.personalizationEnabled
                ? '全局个性化已暂停，当前助手策略受全局上限约束'
                : '全局长期记忆已关闭，当前助手无法读写记忆',
            tone: QiaoyuePillTone.warning,
          ),
          const SizedBox(height: 10),
        ],
        const QiaoyueFieldLabel('记忆读取与写入范围'),
        AppDropdown<MemoryAccessScope>(
          key: const ValueKey('assistant-memory-access-scope'),
          label: '记忆读取与写入范围',
          value: selectedAccessScope,
          options: {
            for (final scope in MemoryAccessScope.values) scope: scope.label,
          },
          onChanged: widget.enabled ? widget.onAccessScopeChanged : null,
        ),
        const SizedBox(height: 8),
        Text(
          '当前实际生效：读取 ${effective.memoryReadScope.label} · 写入 ${effective.memoryWriteScope.label}',
          style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
        ),
        const SizedBox(height: 10),
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              key: const ValueKey('toggle-assistant-policy-advanced'),
              icon: QiaoyueIcons.modelParams,
              title: '细粒度上下文覆盖',
              subtitle: _showAdvanced
                  ? '子级仅可收紧，无法突破全局隐私上限'
                  : '主动注入、写入审批、自动整理与跨会话参考',
              showChevron: false,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  QiaoyueStatusPill(
                    label: policy.hasAnyOverride ? '有覆盖' : '继承全局',
                    tone: policy.hasAnyOverride
                        ? QiaoyuePillTone.progress
                        : QiaoyuePillTone.neutral,
                    showDot: false,
                  ),
                  const SizedBox(width: 6),
                  QiaoyueIcon(
                    _showAdvanced
                        ? QiaoyueIcons.chevronUp
                        : QiaoyueIcons.chevronDown,
                    size: 16,
                    color: qy.ink2,
                  ),
                ],
              ),
              onTap: () => setState(() => _showAdvanced = !_showAdvanced),
            ),
          ],
        ),
        if (_showAdvanced) ...[
          const SizedBox(height: 12),
          const QiaoyueFieldLabel('写入审批策略覆盖'),
          AppDropdown<String>(
            key: const ValueKey('assistant-write-approval-override'),
            label: '写入审批策略覆盖',
            value: policy.memoryWriteApproval?.name ?? '__inherit__',
            options: {
              '__inherit__':
                  '继承全局（${memoryWriteApprovalLabel(global.memoryWriteApproval)}）',
              for (final p in ToolPolicy.values)
                p.name: memoryWriteApprovalLabel(p),
            },
            onChanged: widget.enabled
                ? (raw) => widget.onPolicyChanged(
                    raw == '__inherit__'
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
            summary: _triLabel(
              policy.proactiveInjectionEnabled,
              global.proactiveInjectionEnabled,
            ),
            enabled: widget.enabled,
            onChanged: (next) => widget.onPolicyChanged(
              next == _TriState.inherit
                  ? policy.copyWith(clearProactiveInjectionEnabled: true)
                  : policy.copyWith(
                      proactiveInjectionEnabled: next == _TriState.enabled,
                    ),
            ),
          ),
          const SizedBox(height: 12),
          _TriStateDropdown(
            fieldKey: const ValueKey('assistant-auto-consolidation-override'),
            label: '自动记忆整理',
            value: _toTri(policy.autoConsolidationEnabled),
            globalEnabled: global.dreaming.enabled,
            summary: _triLabel(
              policy.autoConsolidationEnabled,
              global.dreaming.enabled,
            ),
            enabled: widget.enabled,
            onChanged: (next) => widget.onPolicyChanged(
              next == _TriState.inherit
                  ? policy.copyWith(clearAutoConsolidationEnabled: true)
                  : policy.copyWith(
                      autoConsolidationEnabled: next == _TriState.enabled,
                    ),
            ),
          ),
          const SizedBox(height: 12),
          _TriStateDropdown(
            fieldKey: const ValueKey('assistant-recent-convs-override'),
            label: '近期会话参考',
            value: _toTri(policy.recentConversationsEnabled),
            globalEnabled: global.recall.recentConversationsEnabled,
            summary: _triLabel(
              policy.recentConversationsEnabled,
              global.recall.recentConversationsEnabled,
            ),
            enabled: widget.enabled,
            onChanged: (next) => widget.onPolicyChanged(
              next == _TriState.inherit
                  ? policy.copyWith(clearRecentConversationsEnabled: true)
                  : policy.copyWith(
                      recentConversationsEnabled: next == _TriState.enabled,
                    ),
            ),
          ),
          const SizedBox(height: 12),
          _TriStateDropdown(
            fieldKey: const ValueKey('assistant-cross-search-override'),
            label: '跨会话历史工具',
            value: _toTri(policy.crossConversationSearchEnabled),
            globalEnabled: global.recall.crossConversationSearchEnabled,
            summary: _triLabel(
              policy.crossConversationSearchEnabled,
              global.recall.crossConversationSearchEnabled,
            ),
            enabled: widget.enabled,
            onChanged: (next) => widget.onPolicyChanged(
              next == _TriState.inherit
                  ? policy.copyWith(clearCrossConversationSearchEnabled: true)
                  : policy.copyWith(
                      crossConversationSearchEnabled: next == _TriState.enabled,
                    ),
            ),
          ),
          const SizedBox(height: 12),
          _TriStateDropdown(
            fieldKey: const ValueKey('assistant-project-context-override'),
            label: '项目上下文感知',
            value: _toTri(policy.projectContextEnabled),
            globalEnabled: global.projectContextEnabled,
            summary: _triLabel(
              policy.projectContextEnabled,
              global.projectContextEnabled,
            ),
            enabled: widget.enabled,
            onChanged: (next) => widget.onPolicyChanged(
              next == _TriState.inherit
                  ? policy.copyWith(clearProjectContextEnabled: true)
                  : policy.copyWith(
                      projectContextEnabled: next == _TriState.enabled,
                    ),
            ),
          ),
        ],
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
    required this.summary,
    required this.enabled,
    required this.onChanged,
  });

  final Key fieldKey;
  final String label;
  final _TriState value;
  final bool globalEnabled;
  final String summary;
  final bool enabled;
  final ValueChanged<_TriState> onChanged;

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
            _TriState.enabled: '此助手开启',
            _TriState.disabled: '此助手关闭',
          },
          onChanged: enabled ? onChanged : null,
        ),
      ],
    );
  }
}
