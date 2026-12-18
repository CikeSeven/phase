import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dropdown.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/personalization.dart';
import '../../data/repositories/personalization_repository.dart';
import '../mcp/assistant_mcp_section.dart';
import '../skills/assistant_skills_section.dart';

enum _UiPerceptionChoice { inherit, enabled, disabled }

/// 助手编辑页「工具与能力」分组内容：
/// 统一收纳生成式 UI、可编辑文案块、界面状态感知（按 D3 独立于暂停个性化）、Skills 与 MCP。
class AssistantCapabilitiesSection extends ConsumerWidget {
  const AssistantCapabilitiesSection({
    required this.generativeUiEnabled,
    required this.writingBlockEnabled,
    required this.uiPerceptionOverride,
    required this.skillIds,
    required this.mcpServerIds,
    required this.enabled,
    required this.onGenerativeUiChanged,
    required this.onWritingBlockChanged,
    required this.onUiPerceptionChanged,
    required this.onSkillsChanged,
    required this.onMcpChanged,
    super.key,
  });

  final bool generativeUiEnabled;
  final bool writingBlockEnabled;
  final bool? uiPerceptionOverride;
  final Set<String> skillIds;
  final Set<String> mcpServerIds;
  final bool enabled;
  final ValueChanged<bool> onGenerativeUiChanged;
  final ValueChanged<bool> onWritingBlockChanged;
  final ValueChanged<bool?> onUiPerceptionChanged;
  final ValueChanged<Set<String>> onSkillsChanged;
  final ValueChanged<Set<String>> onMcpChanged;

  _UiPerceptionChoice get _choice => uiPerceptionOverride == null
      ? _UiPerceptionChoice.inherit
      : (uiPerceptionOverride!
            ? _UiPerceptionChoice.enabled
            : _UiPerceptionChoice.disabled);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final global =
        ref.watch(personalizationSettingsProvider).value ??
        const GlobalPersonalizationSettings();
    final restrictedByGlobal =
        uiPerceptionOverride == true && !global.uiPerceptionEnabled;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QiaoyueGroupedCard(
          children: [
            QiaoyueSettingsRow(
              icon: QiaoyueIcons.widget,
              title: '生成式 UI',
              subtitle: generativeUiEnabled ? '已开启' : '已关闭',
              showChevron: false,
              trailing: AppElasticSwitch(
                key: const ValueKey('assistant-generative-ui-switch'),
                value: generativeUiEnabled,
                onChanged: enabled ? onGenerativeUiChanged : null,
              ),
              onTap: enabled
                  ? () => onGenerativeUiChanged(!generativeUiEnabled)
                  : null,
            ),
            QiaoyueSettingsRow(
              icon: QiaoyueIcons.writingBlock,
              title: '可编辑文案块',
              subtitle: writingBlockEnabled ? '已开启' : '已关闭',
              showChevron: false,
              trailing: AppElasticSwitch(
                key: const ValueKey('assistant-writing-block-switch'),
                value: writingBlockEnabled,
                onChanged: enabled ? onWritingBlockChanged : null,
              ),
              onTap: enabled
                  ? () => onWritingBlockChanged(!writingBlockEnabled)
                  : null,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      ExcludeSemantics(
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: qy.user,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          alignment: Alignment.center,
                          child: QiaoyueIcon(
                            QiaoyueIcons.inspectUI,
                            size: 18,
                            color: qy.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '界面状态感知',
                              style: TextStyle(
                                fontSize: 15,
                                height: 22 / 15,
                                fontWeight: FontWeight.w500,
                                color: qy.ink,
                              ),
                            ),
                            if (restrictedByGlobal)
                              Text(
                                '受全局扩展设置关闭限制',
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 18 / 12,
                                  color: qy.err,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  AppDropdown<_UiPerceptionChoice>(
                    key: const ValueKey('assistant-ui-perception-override'),
                    label: '界面状态感知',
                    value: _choice,
                    options: {
                      _UiPerceptionChoice.inherit:
                          '继承全局（${global.uiPerceptionEnabled ? '开启' : '关闭'}）',
                      _UiPerceptionChoice.enabled: '此助手开启',
                      _UiPerceptionChoice.disabled: '此助手关闭',
                    },
                    onChanged: enabled
                        ? (next) => onUiPerceptionChanged(switch (next) {
                            _UiPerceptionChoice.inherit => null,
                            _UiPerceptionChoice.enabled => true,
                            _UiPerceptionChoice.disabled => false,
                          })
                        : null,
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        AssistantSkillsSection(
          ids: skillIds,
          onChanged: enabled ? onSkillsChanged : null,
        ),
        const SizedBox(height: 16),
        AssistantMcpSection(
          serverIds: mcpServerIds,
          onChanged: enabled ? onMcpChanged : null,
        ),
      ],
    );
  }
}
