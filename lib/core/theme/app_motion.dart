import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

/// 巧月风格物理弹簧与时长令牌（严格对齐 DESIGN.md §7 与 Spec-Motion / Prototype）。
abstract final class AppMotion {
  static const effects = Duration(milliseconds: 180);
  static const colorTransition = Duration(milliseconds: 220);
  static const themeTransition = Duration(milliseconds: 360);
  static const scrimFade = Duration(milliseconds: 200);

  static const drawerOpen = Duration(milliseconds: 360);
  static const drawerClose = Duration(milliseconds: 280);
  static const sheetOpen = Duration(milliseconds: 380);
  static const sheetClose = Duration(milliseconds: 280);
  static const menuOpen = Duration(milliseconds: 420);
  static const menuClose = Duration(milliseconds: 240);
  static const menuFade = Duration(milliseconds: 120);
  static const snackOpen = Duration(milliseconds: 420);
  static const snackClose = Duration(milliseconds: 240);
  static const snackFadeIn = Duration(milliseconds: 120);
  static const snackFadeOut = Duration(milliseconds: 160);
  static const expansionOpen = Duration(milliseconds: 280);
  static const expansionClose = Duration(milliseconds: 280);
  static const chevronBounce = Duration(milliseconds: 360);
  static const toggleBounce = Duration(milliseconds: 420);
  static const snapDuration = Duration(milliseconds: 280);
  static const pageOpen = Duration(milliseconds: 340);
  static const pageClose = Duration(milliseconds: 280);

  static const contentRise = Duration(milliseconds: 300);
  static const emptyRise = Duration(milliseconds: 360);
  static const cardBounce = Duration(milliseconds: 420);
  static const knotPop = Duration(milliseconds: 420);
  static const knotPopDelay = Duration(milliseconds: 130);
  static const contentRiseDelay = Duration(milliseconds: 30);
  static const topLineDelay = Duration(milliseconds: 60);
  static const lineGrow = Duration(milliseconds: 190);
  static const lineColorFade = Duration(milliseconds: 300);
  static const failShake = Duration(milliseconds: 360);
  static const failShakeDelay = Duration(milliseconds: 80);

  static const listStaggerStep = Duration(milliseconds: 24);
  static const listStaggerMax = 14;
  static const menuItemStaggerStep = Duration(milliseconds: 28);
  static const drawerItemStaggerStep = Duration(milliseconds: 22);

  static const emptyThreadDraw = Duration(milliseconds: 620);
  static const emptyKnotDelay = Duration(milliseconds: 410);
  static const emptyRightDraw = Duration(milliseconds: 500);
  static const emptyRightDelay = Duration(milliseconds: 490);
  static const emptyTotalDraw = Duration(milliseconds: 990);

  static const haloBreathe = Duration(milliseconds: 1500);
  static const shimmer = Duration(milliseconds: 1600);
  static const skeleton = Duration(milliseconds: 1300);

  /// 标准弹簧（ζ=0.70, ω=28，超调 ~4.6%）：侧栏、底板打开、内容入场。
  static const standardSpring = SpringDescription(
    mass: 1,
    stiffness: 784,
    damping: 39.2,
  );

  /// 回弹弹簧（ζ=0.50, ω=32，超调 ~16%）：结、卡片、勾选、开关、菜单、提示条。
  static const bounceSpring = SpringDescription(
    mass: 1,
    stiffness: 1024,
    damping: 32,
  );

  /// 滑块弹簧（ζ=0.80, ω=30，超调 ~1.5%）：分段控件滑块、单选切换。
  static const snapSpring = SpringDescription(
    mass: 1,
    stiffness: 900,
    damping: 48,
  );

  /// 临界阻尼（ζ=1.00, ω=34，0% 超调）：关闭浮层、展开收起高度变化。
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
  static final Curve sheetOpenCurve = QiaoyueSpringCurve(
    standardSpring,
    durationSeconds: 0.38,
  );
  static final Curve contentRiseCurve = QiaoyueSpringCurve(
    standardSpring,
    durationSeconds: 0.30,
  );
  static final Curve bounceCurve = QiaoyueSpringCurve(
    bounceSpring,
    durationSeconds: 0.42,
  );
  static final Curve chevronCurve = QiaoyueSpringCurve(
    bounceSpring,
    durationSeconds: 0.36,
  );
  static final Curve snapCurve = QiaoyueSpringCurve(
    snapSpring,
    durationSeconds: 0.28,
  );
  static final Curve criticalCurve = QiaoyueSpringCurve(
    criticalSpring,
    durationSeconds: 0.28,
  );
  static final Curve criticalFastCurve = QiaoyueSpringCurve(
    criticalSpring,
    durationSeconds: 0.24,
  );

  /// 线生长与丝线路径绘制缓出曲线（Prototype `--out`: cubic-bezier(.2,.9,.25,1)）。
  static const Curve lineOutCurve = Cubic(0.2, 0.9, 0.25, 1);

  /// 菜单 / 弹窗专用曲线（打开回弹，关闭临界阻尼不回弹）。
  static final Curve menuCurve = bounceCurve;
  static final Curve menuReverseCurve = criticalFastCurve;

  /// 页面与展开收起曲线。
  static final Curve pageCurve = standardCurve;
  static final Curve expansionCurve = criticalCurve;
  static final Curve expansionSpacingCurve = Interval(
    0.15,
    1,
    curve: criticalCurve,
  );

  // Android 无障碍控件读取也会开启 accessibleNavigation，并不代表减少动画。
  static bool reduce(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context);

  /// 底部面板过渡：380ms 标准弹簧打开、280ms 临界阻尼关闭（不回弹）。
  static AnimationStyle sheetStyle(BuildContext context) => reduce(context)
      ? AnimationStyle.noAnimation
      : AnimationStyle(
          duration: sheetOpen,
          reverseDuration: sheetClose,
          curve: sheetOpenCurve,
          reverseCurve: criticalCurve,
        );
}

/// 将 SpringDescription 映射为标准 Flutter Curve，供隐式与显式过渡复用。
///
/// 注意：超调弹簧曲线返回值可大于 1.0，不得直接用于 Opacity / FadeTransition，
/// 透明度请使用夹紧区间的 ease 曲线。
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
  static final reverseSlide = Tween<Offset>(
    begin: const Offset(1, 0),
    end: Offset.zero,
  ).chain(CurveTween(curve: AppMotion.criticalCurve));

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
  ) {
    if (AppMotion.reduce(context)) return child;
    final tween = animation.status == AnimationStatus.reverse
        ? reverseSlide
        : slide;
    return SlideTransition(position: animation.drive(tween), child: child);
  }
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
