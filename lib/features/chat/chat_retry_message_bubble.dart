import 'package:flutter/material.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/icons/icons.dart';
import 'chat_retry_message.dart';
import 'chat_selection_area.dart';
import 'model_retry.dart';
import 'model_retry_status.dart';
import 'qiaoyue_thread_rail.dart';

/// 巧月重试状态卡片：虚线丝线 + 虚线圆结 + 赭色底描边提示卡。
class ChatRetryMessageBubble extends StatelessWidget {
  const ChatRetryMessageBubble({
    required this.message,
    this.onRetryNow,
    this.hasPrecedingAssistant = true,
    super.key,
  });

  final ChatRetryMessage message;
  final VoidCallback? onRetryNow;
  final bool hasPrecedingAssistant;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final canRetryNow =
        onRetryNow != null && message.retry.phase == ModelRetryPhase.waiting;
    return SizeChangedLayoutNotifier(
      child: Semantics(
        container: true,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            0,
            AppSpacing.xs,
            AppSpacing.page,
            AppSpacing.s,
          ),
          child: QiaoyueThreadRow(
            topLine: hasPrecedingAssistant
                ? QiaoyueLineTone.dashed
                : QiaoyueLineTone.none,
            bottomLine: QiaoyueLineTone.none,
            knot: QiaoyueKnotKind.retryDashed,
            knotY: 23,
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: qy.errBg,
                borderRadius: AppRadius.cardAll,
                border: Border.all(color: qy.errBorder),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: QiaoyueIcon(
                      QiaoyueIcons.retry,
                      size: 16,
                      color: qy.err,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (message.text.isNotEmpty) ...[
                          ChatSelectionArea(
                            child: Text(
                              message.text,
                              style: TextStyle(
                                fontSize: 13,
                                height: 19 / 13,
                                color: qy.err,
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                        ],
                        ModelRetryStatus(retry: message.retry),
                        if (canRetryNow) ...[
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: AppSpacing.s,
                            runSpacing: AppSpacing.s,
                            children: [
                              FilledButton(
                                key: const ValueKey('retry-now-button'),
                                style: AppControlStyle.inkPrimary(
                                  context,
                                  compact: true,
                                ),
                                onPressed: onRetryNow,
                                child: const Text('立即重试'),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
