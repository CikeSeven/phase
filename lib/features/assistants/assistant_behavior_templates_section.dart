import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/assistant.dart';
import '../../data/models/behavior_template_config.dart';
import '../../data/models/personalization.dart';
import '../../data/repositories/personalization_repository.dart';
import '../chat/context/builtin_behavior_templates.dart';
import 'behavior_template_editor_sheet.dart';
import 'behavior_template_preview_sheet.dart';

/// 助手编辑页「行为模板」三槽位管理区块。
///
/// 允许只读预览内置行为模板、复制为自定义版本、选择补充或替换以及单槽恢复默认，
/// 并提供与实际发送同源的 Chat / Agent 装配预览。
class AssistantBehaviorTemplatesSection extends ConsumerWidget {
  const AssistantBehaviorTemplatesSection({
    super.key,
    required this.config,
    required this.draftAssistant,
    required this.enabled,
    required this.onChanged,
  });

  final AssistantBehaviorTemplateConfig config;
  final Assistant draftAssistant;
  final bool enabled;
  final ValueChanged<AssistantBehaviorTemplateConfig> onChanged;

  Future<void> _editSlot(
    BuildContext context,
    BehaviorTemplateSlotKind kind,
  ) async {
    final updated = await showBehaviorTemplateEditorSheet(
      context,
      kind: kind,
      initialSlot: config.slotFor(kind),
    );
    if (updated != null) {
      onChanged(config.withSlot(kind, updated));
    }
  }

  Future<void> _openPreview(BuildContext context, WidgetRef ref) async {
    final repo = await ref.read(personalizationRepositoryProvider.future);
    final globalSettings = await repo.load();
    if (!context.mounted) return;
    final policy = resolveEffectiveContextPolicy(
      global: globalSettings,
      assistantPolicy: draftAssistant.contextPolicy,
      legacyAssistantMemoryScope: draftAssistant.memoryScope,
    );
    await showBehaviorTemplateAssemblyPreviewSheet(
      context,
      draftAssistant: draftAssistant,
      globalSettings: globalSettings,
      policy: policy,
    );
  }

  String _slotBadge(BehaviorTemplateSlot slot) => switch (slot.mode) {
    BehaviorTemplateMode.inherit => '默认',
    BehaviorTemplateMode.append => '补充',
    BehaviorTemplateMode.replace => '替换',
  };

  String _slotSubtitle(
    BehaviorTemplateSlotKind kind,
    BehaviorTemplateSlot slot,
  ) {
    if (slot.mode == BehaviorTemplateMode.inherit) {
      return '${kind.subtitle}（内置 ${BuiltinBehaviorTemplates.currentVersion}）';
    }
    return kind.subtitle;
  }

  QiaoyueIconData _slotIcon(BehaviorTemplateSlotKind kind) => switch (kind) {
    BehaviorTemplateSlotKind.shared => QiaoyueIcons.prompt,
    BehaviorTemplateSlotKind.chat => QiaoyueIcons.chatMode,
    BehaviorTemplateSlotKind.agent => QiaoyueIcons.agentMode,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(child: QiaoyueSectionHeader(title: '对话行为模板')),
            TextButton.icon(
              key: const ValueKey('assistant-template-preview-button'),
              onPressed: enabled
                  ? () => unawaited(_openPreview(context, ref))
                  : null,
              icon: QiaoyueIcon(
                QiaoyueIcons.preview,
                size: 15,
                color: qy.accent,
              ),
              label: Text(
                '装配预览',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: qy.accent,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        QiaoyueGroupedCard(
          children: [
            for (final kind in BehaviorTemplateSlotKind.values)
              QiaoyueSettingsRow(
                key: ValueKey('assistant-behavior-slot-${kind.name}'),
                icon: _slotIcon(kind),
                title: kind.label,
                subtitle: _slotSubtitle(kind, config.slotFor(kind)),
                trailingText: _slotBadge(config.slotFor(kind)),
                onTap: enabled
                    ? () => unawaited(_editSlot(context, kind))
                    : null,
              ),
          ],
        ),
      ],
    );
  }
}
