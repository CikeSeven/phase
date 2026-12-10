import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import 'chat_retry_message.dart';
import 'chat_selection_area.dart';
import 'model_retry_status.dart';
import 'qiaoyue_thread_rail.dart';
import '../../core/widgets/icons/icons.dart';

/// 巧月重试状态卡片：虚线丝线 + 虚线圆结 + 赭色底描边提示卡。
class ChatRetryMessageBubble extends StatelessWidget {
  const ChatRetryMessageBubble({required this.message, super.key});

  final ChatRetryMessage message;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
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
            topLine: QiaoyueLineTone.dashed,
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
