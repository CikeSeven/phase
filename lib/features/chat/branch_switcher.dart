import 'package:flutter/material.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import 'message_branch_tree.dart';
import '../../core/widgets/icons/icons.dart';

/// 巧月紧凑型同级分支切换器（`< 1/2 >`）。
///
/// 输入：单条可见消息的 [MessageBranchInfo]、切换回调及禁用状态。
/// 输出：左箭头 + 等宽数字序号 + 右箭头，适配 320dp 窄屏与深浅色主题。
/// 副作用：点击左右箭头触发 [onSwitchToRoot]，将当前会话切换到对应同级分支。
class BranchSwitcher extends StatelessWidget {
  const BranchSwitcher({
    required this.branchInfo,
    required this.onSwitchToRoot,
    this.disabled = false,
    super.key,
  });

  static const double _arrowWidth = 28;
  static const double _arrowHeight = 40;
  static const double _iconSize = 15;

  final MessageBranchInfo branchInfo;
  final ValueChanged<String>? onSwitchToRoot;
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    if (!branchInfo.hasSiblings) return const SizedBox.shrink();

    final qy = context.qy;
    final prevRoot = branchInfo.previousRootId;
    final nextRoot = branchInfo.nextRootId;
    final canPrev = !disabled && onSwitchToRoot != null && prevRoot != null;
    final canNext = !disabled && onSwitchToRoot != null && nextRoot != null;
    final style = IconButton.styleFrom(
      minimumSize: const Size(_arrowWidth, _arrowHeight),
      maximumSize: const Size(_arrowWidth, _arrowHeight),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.standard,
      foregroundColor: qy.ink2,
      disabledForegroundColor: qy.disFg,
      shape: const RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
    );
    final counter = '${branchInfo.currentIndex + 1}/${branchInfo.totalCount}';

    return Semantics(
      container: true,
      label: '分支 $counter',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: ValueKey('branch-prev-${branchInfo.visibleMessageId}'),
            tooltip: '上一分支',
            style: style,
            onPressed: canPrev ? () => onSwitchToRoot!(prevRoot) : null,
            icon: const QiaoyueIcon(QiaoyueIcons.chevronLeft, size: _iconSize),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Text(
              counter,
              key: ValueKey('branch-counter-${branchInfo.visibleMessageId}'),
              maxLines: 1,
              softWrap: false,
              style: QiaoyueTypography.mono(
                fontSize: 12,
                height: 16,
                color: disabled ? qy.disFg : qy.ink2,
              ),
            ),
          ),
          IconButton(
            key: ValueKey('branch-next-${branchInfo.visibleMessageId}'),
            tooltip: '下一分支',
            style: style,
            onPressed: canNext ? () => onSwitchToRoot!(nextRoot) : null,
            icon: const QiaoyueIcon(QiaoyueIcons.chevronRight, size: _iconSize),
          ),
        ],
      ),
    );
  }
}
