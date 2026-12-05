import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_motion.dart';

/// 巧月展开内容区：使用 280ms 临界阻尼展开收起，不逐帧挤压内部滚动视口。
class AppExpansionBody extends StatefulWidget {
  const AppExpansionBody({
    required this.expanded,
    required this.builder,
    super.key,
  });

  final bool expanded;
  final WidgetBuilder builder;

  @override
  State<AppExpansionBody> createState() => _AppExpansionBodyState();
}

class _AppExpansionBodyState extends State<AppExpansionBody>
    with SingleTickerProviderStateMixin {
  late final _progress = AnimationController(
    vsync: this,
    value: widget.expanded ? 1 : 0,
  );
  late bool _contentMounted = widget.expanded;
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = AppMotion.reduce(context);
    if (_reduceMotion) _progress.value = widget.expanded ? 1 : 0;
  }

  @override
  void didUpdateWidget(covariant AppExpansionBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded) _contentMounted = true;
    if (widget.expanded == oldWidget.expanded) return;
    if (_reduceMotion) {
      _progress.value = widget.expanded ? 1 : 0;
    } else if (widget.expanded) {
      _progress.animateTo(
        1,
        duration: AppMotion.expansionOpen,
        curve: AppMotion.criticalCurve,
      );
    } else {
      _progress.animateBack(
        0,
        duration: AppMotion.expansionClose,
        curve: AppMotion.criticalCurve,
      );
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_contentMounted && !widget.expanded && _progress.value == 0) {
      return const SizedBox.shrink();
    }
    return AnimatedBuilder(
      animation: _progress,
      child: SizedBox(
        width: double.infinity,
        child: _contentMounted
            ? widget.builder(context)
            : const SizedBox.shrink(),
      ),
      builder: (context, child) {
        final hidden = !widget.expanded && _progress.value == 0;
        return Offstage(
          offstage: hidden,
          child: TickerMode(
            enabled: !hidden,
            child: ExcludeFocus(
              excluding: !widget.expanded,
              child: IgnorePointer(
                ignoring: !widget.expanded,
                child: ExcludeSemantics(
                  excluding: !widget.expanded,
                  child: SizeTransition(
                    sizeFactor: _progress,
                    alignment: Alignment.topCenter,
                    child: FadeTransition(opacity: _progress, child: child),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 巧月展开箭头：16dp chevronRight，展开旋转 90°（0 → 0.25 圈）。
class AppExpansionArrow extends StatelessWidget {
  const AppExpansionArrow({
    required this.expanded,
    required this.color,
    super.key,
    this.size = 16,
  });

  final bool expanded;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => AnimatedRotation(
    turns: expanded ? 0.25 : 0,
    duration: AppMotion.reduce(context)
        ? Duration.zero
        : AppMotion.expansionOpen,
    curve: AppMotion.criticalCurve,
    child: Icon(LucideIcons.chevronRight, size: size, color: color),
  );
}
