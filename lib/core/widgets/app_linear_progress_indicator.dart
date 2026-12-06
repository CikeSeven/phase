import 'package:flutter/material.dart';

import '../theme/app_motion.dart';
import '../theme/qiaoyue_colors.dart';

/// 巧月 4dp 直线进度条：`track` 轨道 + `accent` 茜色填充；未知进度使用平滑往复条。
class AppLinearProgressIndicator extends StatefulWidget {
  const AppLinearProgressIndicator({
    super.key,
    this.value,
    this.semanticsLabel = '正在加载',
    this.color,
    this.height = 4,
  }) : assert(value == null || (value >= 0 && value <= 1));

  final double? value;
  final String semanticsLabel;
  final Color? color;
  final double height;

  @override
  State<AppLinearProgressIndicator> createState() =>
      _AppLinearProgressIndicatorState();
}

class _AppLinearProgressIndicatorState extends State<AppLinearProgressIndicator>
    with SingleTickerProviderStateMixin {
  late final _staticPosition = AnimationController(vsync: this, value: 0.5);

  @override
  void dispose() {
    _staticPosition.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final fill = widget.color ?? qy.accent;
    return Semantics(
      label: widget.semanticsLabel,
      value: widget.value == null ? '进行中' : '${(widget.value! * 100).floor()}%',
      child: ExcludeSemantics(
        child: RepaintBoundary(
          child: TickerMode(
            enabled: !reduced,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(widget.height / 2),
              child: SizedBox(
                height: widget.height,
                child: LinearProgressIndicator(
                  value: widget.value,
                  controller: reduced && widget.value == null
                      ? _staticPosition
                      : null,
                  color: fill,
                  backgroundColor: qy.track,
                  minHeight: widget.height,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
