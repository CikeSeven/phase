import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_icon_badge.dart';
import '../../../core/widgets/qiaoyue_motion.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../core/widgets/icons/icons.dart';
import '../../data/models/assistant.dart';
import 'active_conversation.dart';
import 'chat_providers.dart';

/// 巧月聊天空状态：左对齐 40dp 留白、丝线与结描边图形、Serif 28/38 动态助手标题与描边助手入口（错峰 360ms 标准弹簧入场）。
class ChatEmptyState extends ConsumerWidget {
  const ChatEmptyState({
    super.key,
    this.topPadding = 0,
    this.bottomPadding = 0,
    this.projectName,
    this.assistantName,
  });

  final double topPadding;
  final double bottomPadding;
  final String? projectName;

  /// 可选显式助手名称；留空时按当前生效助手名称动态生成，无助手时回退默认名称。
  final String? assistantName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final explicitName = assistantName?.trim();
    String displayAssistantName = defaultAssistantName;
    if (projectName == null) {
      if (explicitName != null && explicitName.isNotEmpty) {
        displayAssistantName = explicitName;
      } else {
        final active = ref.watch(activeConversationProvider);
        final resolved = ref.watch(
          currentAssistantProvider(active)
              .select((assistant) => assistant?.name.trim()),
        );
        if (resolved != null && resolved.isNotEmpty) {
          displayAssistantName = resolved;
        }
      }
    }

    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        key: const ValueKey('chat-empty-scroll'),
        primary: false,
        padding: EdgeInsets.fromLTRB(
          AppSpacing.xxxl,
          AppSpacing.xl + topPadding,
          AppSpacing.xxxl,
          AppSpacing.xl + bottomPadding,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: math.max(
              0,
              constraints.maxHeight -
                  AppSpacing.section -
                  topPadding -
                  bottomPadding,
            ),
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (projectName == null)
                    const QiaoyueThreadEmptyArtwork(width: 150, height: 96)
                  else
                    const AppIconBadge(
                      icon: QiaoyueIcons.folder,
                      tone: AppTone.primary,
                      size: 44,
                      iconSize: 22,
                    ),
                  const SizedBox(height: AppSpacing.xl),
                  QiaoyueReveal(
                    kind: QiaoyueRevealKind.emptyRise,
                    delay: const Duration(milliseconds: 90),
                    alignment: Alignment.centerLeft,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Semantics(
                          header: true,
                          child: Text(
                            projectName == null
                                ? '向$displayAssistantName提问'
                                : '在「$projectName」中开始',
                            style: QiaoyueTypography.serif(
                              fontSize: 28,
                              height: 38,
                              fontWeight: FontWeight.w600,
                              color: qy.ink,
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.s),
                        Text(
                          projectName == null
                              ? '或选择一个助手'
                              : '输入目标或代码问题，当前对话将自动关联项目工作区',
                          style: TextStyle(
                            fontSize: 15,
                            height: 24 / 15,
                            color: qy.ink2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (projectName == null) ...[
                    const SizedBox(height: AppSpacing.xl),
                    QiaoyueReveal(
                      kind: QiaoyueRevealKind.emptyRise,
                      delay: const Duration(milliseconds: 130),
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        style: AppControlStyle.secondaryOutlined(
                          context,
                          compact: true,
                        ),
                        onPressed: () => context.push('/assistants'),
                        icon: const QiaoyueIcon(
                          QiaoyueIcons.assistant,
                          size: 18,
                        ),
                        label: const Text('选择助手'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
