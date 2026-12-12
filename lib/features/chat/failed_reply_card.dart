/// 巧月失败回复重试卡片组件。
///
/// 职责边界：
/// - 输入：失败标题、具体原因文案、可选异步重试回调 [onRetry]、是否显示「换个模型」次按钮及入场动画开关。
/// - 输出：遵循 `DESIGN.md §4` 的赭底描边圆角 14 提示卡（墨色主按钮「重试」+ 描边次按钮「换个模型」）。
/// - 副作用：点击「重试」时防重入并等待回调收口；点击「换个模型」时呼出模型选择底板。
library;

import 'package:flutter/material.dart';

import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_motion.dart';
import 'chat_selection_area.dart';
import 'model_picker_sheet.dart';

/// 巧月回复未完成重试卡（赭色底 + 描边 + 墨色重试 + 描边换个模型）。
class FailedReplyCard extends StatefulWidget {
  const FailedReplyCard({
    required this.reason,
    this.title = '回复未完成',
    this.onRetry,
    this.showSwitchModel = false,
    this.animate = false,
    this.selectableReason = true,
    this.margin,
    super.key,
  });

  static const defaultReason = '连接中断或模型未返回完整结果，可重试或切换其他模型。';

  final String title;
  final String reason;
  final Future<void> Function()? onRetry;
  final bool showSwitchModel;
  final bool animate;
  final bool selectableReason;
  final EdgeInsetsGeometry? margin;

  @override
  State<FailedReplyCard> createState() => _FailedReplyCardState();
}

class _FailedReplyCardState extends State<FailedReplyCard> {
  bool _retrying = false;

  Future<void> _handleRetry() async {
    final onRetry = widget.onRetry;
    if (_retrying || onRetry == null) return;
    setState(() => _retrying = true);
    try {
      await onRetry();
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final trimmedReason = widget.reason.trim();
    final reasonText = trimmedReason.isEmpty
        ? FailedReplyCard.defaultReason
        : trimmedReason;
    final hasActions = widget.onRetry != null || widget.showSwitchModel;

    final reasonWidget = Text(
      reasonText,
      style: TextStyle(fontSize: 13, height: 19 / 13, color: qy.ink3),
    );

    return QiaoyueReveal(
      kind: QiaoyueRevealKind.card,
      animate: widget.animate,
      child: Container(
        margin: widget.margin,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: qy.errBg,
          borderRadius: AppRadius.cardAll,
          border: Border.all(color: qy.errBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: QiaoyueIcon(
                    QiaoyueIcons.error,
                    size: 16,
                    color: qy.err,
                  ),
                ),
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child: Text(
                    widget.title,
                    style: TextStyle(
                      fontSize: 14,
                      height: 20 / 14,
                      fontWeight: FontWeight.w600,
                      color: qy.err,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            widget.selectableReason
                ? ChatSelectionArea(child: reasonWidget)
                : reasonWidget,
            if (hasActions) ...[
              const SizedBox(height: AppSpacing.m),
              Wrap(
                spacing: AppSpacing.s,
                runSpacing: AppSpacing.s,
                children: [
                  if (widget.onRetry != null)
                    FilledButton(
                      key: const ValueKey('retry-failed-message'),
                      style: AppControlStyle.inkPrimary(context, compact: true),
                      onPressed: _retrying ? null : _handleRetry,
                      child: const Text('重试'),
                    ),
                  if (widget.showSwitchModel)
                    OutlinedButton(
                      key: const ValueKey('switch-model-failed-message'),
                      style: AppControlStyle.secondaryOutlined(
                        context,
                        compact: true,
                      ),
                      onPressed: _retrying
                          ? null
                          : () => showModelPickerSheet(context),
                      child: const Text('换个模型'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
