import 'package:flutter/material.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/assistant.dart';
import '../../data/models/conversation_mode.dart';
import '../../data/models/personalization.dart';
import '../chat/context/prompt_assembly.dart';

/// 助手提示词装配预览底板：与实际发送共用 [PromptAssembler]，支持切换预览 Chat / Agent。
///
/// 职责边界：
/// - 仅展示稳定提示词来源、状态与估算量级；
/// - 不读取真实记忆条目、历史消息或安全凭据，不产生任何持久化副作用。
Future<void> showBehaviorTemplateAssemblyPreviewSheet(
  BuildContext context, {
  required Assistant draftAssistant,
  required GlobalPersonalizationSettings globalSettings,
  required EffectiveContextPolicy policy,
}) {
  return showAppOptionSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (_) => _BehaviorTemplateAssemblyPreviewSheet(
      draftAssistant: draftAssistant,
      globalSettings: globalSettings,
      policy: policy,
    ),
  );
}

class _BehaviorTemplateAssemblyPreviewSheet extends StatefulWidget {
  const _BehaviorTemplateAssemblyPreviewSheet({
    required this.draftAssistant,
    required this.globalSettings,
    required this.policy,
  });

  final Assistant draftAssistant;
  final GlobalPersonalizationSettings globalSettings;
  final EffectiveContextPolicy policy;

  @override
  State<_BehaviorTemplateAssemblyPreviewSheet> createState() =>
      _BehaviorTemplateAssemblyPreviewSheetState();
}

class _BehaviorTemplateAssemblyPreviewSheetState
    extends State<_BehaviorTemplateAssemblyPreviewSheet> {
  ConversationMode _previewMode = ConversationMode.chat;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final assembled = PromptAssembler.assemble(
      conversationMode: _previewMode,
      assistant: widget.draftAssistant,
      globalSettings: widget.globalSettings,
      policy: widget.policy,
    );
    return AppSheet(
      title: '提示词装配预览',
      subtitle: '仅展示稳定提示词来源与生效状态，不含真实记忆条目、对话历史或凭据',
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            QiaoyueSegmentedControl<ConversationMode>(
              key: const ValueKey('assembly-preview-mode-segment'),
              value: _previewMode,
              options: const [
                (value: ConversationMode.chat, label: 'Chat 预览'),
                (value: ConversationMode.agent, label: 'Agent 预览'),
              ],
              onChanged: (mode) => setState(() => _previewMode = mode),
            ),
            const SizedBox(height: 12),
            QiaoyueGroupedCard(
              children: [
                for (final trace in assembled.traces)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                trace.label,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: qy.ink,
                                ),
                              ),
                              Text(
                                [
                                  trace.source.label,
                                  if (trace.detail != null &&
                                      trace.detail!.isNotEmpty)
                                    trace.detail!,
                                ].join(' · '),
                                style: TextStyle(fontSize: 12, color: qy.ink2),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        QiaoyueStatusPill(
                          label: trace.status == PromptModuleStatus.active
                              ? '${trace.status.label} · ~${trace.estimatedTokens}'
                              : trace.status.label,
                          tone: trace.status == PromptModuleStatus.active
                              ? QiaoyuePillTone.ready
                              : QiaoyuePillTone.neutral,
                          showDot: false,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              '实际拼装正文（只读）',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: qy.ink2,
              ),
            ),
            const SizedBox(height: 6),
            Container(
              constraints: const BoxConstraints(maxHeight: 220),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.line),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  assembled.text,
                  key: const ValueKey('assembly-preview-text'),
                  style: TextStyle(fontSize: 12.5, height: 1.5, color: qy.ink3),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
