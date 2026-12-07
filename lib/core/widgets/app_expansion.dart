import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_motion.dart';

/// 巧月展开内容区：使用 280ms 临界阻尼展开收起，内容透明度延迟 40ms 淡入、120ms 淡出，
/// 不逐帧挤压内部滚动视口。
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
    duration: AppMotion.expansionOpen,
    reverseDuration: AppMotion.expansionClose,
    value: widget.expanded ? 1 : 0,
  );
  late final _sizeFactor = CurvedAnimation(
    parent: _progress,
    curve: AppMotion.criticalCurve,
    reverseCurve: AppMotion.criticalReverseCurve,
  );
  // 对齐 Prototype foldStyle：展开 40ms 后 180ms 淡入，收起 120ms 淡出。
  late final _opacity = CurvedAnimation(
    parent: _progress,
    curve: const Interval(40 / 280, 220 / 280, curve: Curves.easeOut),
    reverseCurve: const Interval(160 / 280, 1.0, curve: Curves.easeIn),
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
      _progress.forward();
    } else {
      _progress.reverse();
    }
  }

  @override
  void dispose() {
    _sizeFactor.dispose();
    _opacity.dispose();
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
                    sizeFactor: _sizeFactor,
                    alignment: Alignment.topCenter,
                    child: FadeTransition(opacity: _opacity, child: child),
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

/// 巧月展开箭头：16dp chevronRight，280ms 临界阻尼旋转（收起 0、展开/预览 +0.25、钉住展开 -0.25）。
class AppExpansionArrow extends StatelessWidget {
  const AppExpansionArrow({
    required this.expanded,
    required this.color,
    super.key,
    this.size = 16,
    this.turnsOverride,
  });

  final bool expanded;
  final Color color;
  final double size;

  /// 指定显式圈数（如预览态 `0.25` 朝下、钉住态 `-0.25` 朝上）；为空时按 [expanded] 在 `0 / 0.25` 切换。
  final double? turnsOverride;

  @override
  Widget build(BuildContext context) => AnimatedRotation(
    turns: turnsOverride ?? (expanded ? 0.25 : 0),
    duration: AppMotion.reduce(context)
        ? Duration.zero
        : AppMotion.chevronBounce,
    curve: AppMotion.rollingCurve,
    child: Icon(LucideIcons.chevronRight, size: size, color: color),
  );
}
