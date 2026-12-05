import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

/// 巧月风格物理弹簧与时长令牌（DESIGN.md §7）。
abstract final class AppMotion {
  static const effects = Duration(milliseconds: 180);
  static const drawerOpen = Duration(milliseconds: 360);
  static const drawerClose = Duration(milliseconds: 280);
  static const sheetOpen = Duration(milliseconds: 380);
  static const sheetClose = Duration(milliseconds: 280);
  static const menuOpen = Duration(milliseconds: 260);
  static const menuClose = Duration(milliseconds: 240);
  static const expansionOpen = Duration(milliseconds: 280);
  static const expansionClose = Duration(milliseconds: 280);
  static const pageOpen = Duration(milliseconds: 340);
  static const pageClose = Duration(milliseconds: 280);
  static const lineGrow = Duration(milliseconds: 190);
  static const emptyThreadDraw = Duration(milliseconds: 620);
  static const haloBreathe = Duration(milliseconds: 1500);
  static const shimmer = Duration(milliseconds: 1600);
  static const skeleton = Duration(milliseconds: 1300);

  /// 标准弹簧（ζ=0.70, ω=28）：侧栏、底板、内容抬升。
  static const standardSpring = SpringDescription(
    mass: 1,
    stiffness: 784,
    damping: 39.2,
  );

  /// 回弹弹簧（ζ=0.50, ω=32）：节点出现、卡片、勾选、开关、菜单、SnackBar。
  static const bounceSpring = SpringDescription(
    mass: 1,
    stiffness: 1024,
    damping: 32,
  );

  /// 滑块弹簧（ζ=0.80, ω=30）：分段选择器滑块、单选切换。
  static const snapSpring = SpringDescription(
    mass: 1,
    stiffness: 900,
    damping: 48,
  );

  /// 临界阻尼（ζ=1.00, ω=34）：关闭浮层、展开收起高度。
  static const criticalSpring = SpringDescription(
    mass: 1,
    stiffness: 1156,
    damping: 68,
  );

  /// 兼容旧引用，统一指向滑块弹簧。
  static const shapeSpring = snapSpring;

  static final Curve standardCurve = QiaoyueSpringCurve(
    standardSpring,
    durationSeconds: 0.36,
  );
  static final Curve bounceCurve = QiaoyueSpringCurve(
    bounceSpring,
    durationSeconds: 0.42,
  );
  static final Curve snapCurve = QiaoyueSpringCurve(
    snapSpring,
    durationSeconds: 0.28,
  );
  static final Curve criticalCurve = QiaoyueSpringCurve(
    criticalSpring,
    durationSeconds: 0.28,
  );

  static const menuCurve = Cubic(0.22, 0.9, 0.28, 1);
  static const menuReverseCurve = Cubic(0.32, 0, 0.68, 1);
  static const pageCurve = Cubic(0.24, 0.86, 0.26, 1);
  static const expansionCurve = Curves.easeOutCubic;
  static const expansionSpacingCurve = Interval(
    0.4,
    1,
    curve: Curves.easeOutCubic,
  );

  // Android 无障碍控件读取也会开启 accessibleNavigation，并不代表减少动画。
  static bool reduce(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context);

  static AnimationStyle sheetStyle(BuildContext context) => reduce(context)
      ? AnimationStyle.noAnimation
      : const AnimationStyle(duration: sheetOpen, reverseDuration: sheetClose);
}

/// 将 SpringDescription 映射为标准 Flutter Curve，供隐式与显式过渡复用。
class QiaoyueSpringCurve extends Curve {
  QiaoyueSpringCurve(this.spring, {this.durationSeconds = 0.36})
    : _sim = SpringSimulation(spring, 0, 1, 0);

  final SpringDescription spring;
  final double durationSeconds;
  final SpringSimulation _sim;

  @override
  double transformInternal(double t) {
    final end = _sim.x(durationSeconds);
    if (end == 0) return t;
    return _sim.x(t * durationSeconds) / end;
  }
}

class AppPageTransitionsBuilder extends PageTransitionsBuilder {
  const AppPageTransitionsBuilder();
  static final slide = Tween<Offset>(
    begin: const Offset(1, 0),
    end: Offset.zero,
  ).chain(CurveTween(curve: AppMotion.pageCurve));
  @override
  Duration get transitionDuration => AppMotion.pageOpen;
  @override
  Duration get reverseTransitionDuration => AppMotion.pageClose;
  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => AppMotion.reduce(context)
      ? child
      : SlideTransition(position: animation.drive(slide), child: child);
}

/// SDK 按钮的 Material 形状动画不自行读取减少动画偏好，在装配处统一适配。
class AppMotionTheme extends StatelessWidget {
  const AppMotionTheme({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final reduced = AppMotion.reduce(context);
    ButtonStyle immediate(ButtonStyle? style) => (style ?? const ButtonStyle())
        .copyWith(animationDuration: Duration.zero);
    return Theme(
      // 保持 Theme 节点身份稳定，切换无障碍偏好时不重建导航和表单状态。
      data: reduced
          ? theme.copyWith(
              filledButtonTheme: FilledButtonThemeData(
                style: immediate(theme.filledButtonTheme.style),
              ),
              elevatedButtonTheme: ElevatedButtonThemeData(
                style: immediate(theme.elevatedButtonTheme.style),
              ),
              outlinedButtonTheme: OutlinedButtonThemeData(
                style: immediate(theme.outlinedButtonTheme.style),
              ),
              textButtonTheme: TextButtonThemeData(
                style: immediate(theme.textButtonTheme.style),
              ),
              iconButtonTheme: IconButtonThemeData(
                style: immediate(theme.iconButtonTheme.style),
              ),
              segmentedButtonTheme: SegmentedButtonThemeData(
                style: immediate(theme.segmentedButtonTheme.style),
              ),
              menuButtonTheme: MenuButtonThemeData(
                style: immediate(theme.menuButtonTheme.style),
              ),
            )
          : theme,
      child: child,
    );
  }
}
