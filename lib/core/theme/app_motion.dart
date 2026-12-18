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
  static const modelPickerOpen = Duration(milliseconds: 420);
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
  static const chevronBounce = Duration(milliseconds: 280);
  static const toggleBounce = Duration(milliseconds: 420);
  static const snapDuration = Duration(milliseconds: 280);
  static const pageOpen = Duration(milliseconds: 420);
  static const pageClose = Duration(milliseconds: 320);

  // 消息编排专用时长（对齐相月消息编排交互原型）。
  static const userMsgIn = Duration(milliseconds: 420);
  static const rowGrow = Duration(milliseconds: 340);
  static const rowRise = Duration(milliseconds: 380);
  static const knotMorph = Duration(milliseconds: 320);
  static const sectionFold = Duration(milliseconds: 440);
  static const sectionFoldFade = Duration(milliseconds: 260);
  static const rollingFold = Duration(milliseconds: 440);
  static const rollingFoldFade = Duration(milliseconds: 300);
  static const rollingRowCollapseDelay = Duration(milliseconds: 160);
  static const clampResize = Duration(milliseconds: 320);
  static const beadFlight = Duration(milliseconds: 900);
  static const beadStagger = Duration(milliseconds: 70);
  static const stitchSlot = Duration(milliseconds: 300);
  static const stitchSlotLead = Duration(milliseconds: 170);
  static const stitchPop = Duration(milliseconds: 420);
  static const cursorNudge = Duration(milliseconds: 380);
  static const cursorFadeOutDelay = Duration(milliseconds: 200);
  static const cursorFadeOut = Duration(milliseconds: 300);
  static const double beadLandFraction = 0.66;
  static const collapseSub = Duration(milliseconds: 320);
  static const collapseSubFade = Duration(milliseconds: 200);
  static const thinkingPreviewCollapse = Duration(milliseconds: 460);
  static const thinkingPreviewFade = Duration(milliseconds: 320);
  static const thinkingStepDwell = Duration(milliseconds: 720);
  static const thinkingStepDwellCatchUp = Duration(milliseconds: 420);
  static const thinkingDrainStepDwell = Duration(milliseconds: 450);
  static const thinkingStepScrollMin = Duration(milliseconds: 200);
  static const thinkingStepScroll = Duration(milliseconds: 320);
  static const thinkingSectionSwitch = Duration(milliseconds: 240);
  static const thinkingTokenFade = Duration(milliseconds: 180);
  static const thinkingHoldMin = Duration(milliseconds: 1500);
  static const thinkingHoldMax = Duration(milliseconds: 2500);
  static const toolCardBody = Duration(milliseconds: 360);
  static const toolCardBodyFade = Duration(milliseconds: 220);
  static const stitchIn = Duration(milliseconds: 360);
  static const stitchBaseDelay = Duration(milliseconds: 80);
  static const stitchStaggerStep = Duration(milliseconds: 28);
  static const tokenFade = Duration(milliseconds: 320);
  static const termLineFade = Duration(milliseconds: 260);
  static const codeLineFade = Duration(milliseconds: 220);
  static const emptyExit = Duration(milliseconds: 380);
  static const emptyExitFade = Duration(milliseconds: 240);

  static const contentRise = Duration(milliseconds: 300);
  static const emptyRise = Duration(milliseconds: 360);
  static const cardBounce = Duration(milliseconds: 420);
  // 留给入口图标和标题一段可见的移动距离，避免第一帧就跳到屏幕中间。
  static const Curve cardRevealCurve = Cubic(.30, .62, .40, 1);
  static final Curve cardRevealReverseCurve = cardRevealCurve.flipped;
  static const knotPop = Duration(milliseconds: 420);
  static const knotPopDelay = Duration(milliseconds: 130);
  static const contentRiseDelay = Duration(milliseconds: 30);
  static const topLineDelay = Duration(milliseconds: 60);
  static const lineGrow = Duration(milliseconds: 190);
  static const lineColorFade = Duration(milliseconds: 200);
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

  // 生成式 UI 专用时长（对齐生成式 UI 规范 04）。
  static const uiNodeWeave = Duration(milliseconds: 420);
  static const uiNodeFade = Duration(milliseconds: 200);
  static const uiSkeletonCrossfade = Duration(milliseconds: 180);
  static const uiSliderKnob = Duration(milliseconds: 240);
  static const uiSubmitFreeze = Duration(milliseconds: 280);
  static const uiSupersede = Duration(milliseconds: 440);
  static const uiChipEnter = Duration(milliseconds: 420);
  static const uiChipExit = Duration(milliseconds: 240);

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
    criticalSpring,
    durationSeconds: 0.28,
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
  static final Curve userMsgCurve = QiaoyueSpringCurve(
    standardSpring,
    durationSeconds: 0.42,
  );
  static final Curve rowGrowCurve = QiaoyueSpringCurve(
    criticalSpring,
    durationSeconds: 0.34,
  );
  static final Curve rowRiseCurve = QiaoyueSpringCurve(
    standardSpring,
    durationSeconds: 0.38,
  );
  static final Curve knotMorphCurve = QiaoyueSpringCurve(
    standardSpring,
    durationSeconds: 0.32,
  );
  static final Curve sectionFoldCurve = QiaoyueSpringCurve(
    criticalSpring,
    durationSeconds: 0.44,
  );
  static final Curve collapseSubCurve = QiaoyueSpringCurve(
    criticalSpring,
    durationSeconds: 0.32,
  );
  static final Curve thinkingPreviewCurve = QiaoyueSpringCurve(
    criticalSpring,
    durationSeconds: 0.46,
  );
  static final Curve toolCardBodyCurve = QiaoyueSpringCurve(
    criticalSpring,
    durationSeconds: 0.36,
  );
  static final Curve stitchInCurve = QiaoyueSpringCurve(
    bounceSpring,
    durationSeconds: 0.36,
  );
  static final Curve uiSliderKnobCurve = QiaoyueSpringCurve(
    bounceSpring,
    durationSeconds: 0.24,
  );

  /// 线生长与丝线路径绘制缓出曲线（Prototype `--out`: cubic-bezier(.2,.9,.25,1)）。
  static const Curve lineOutCurve = Cubic(0.2, 0.9, 0.25, 1);

  /// 滚动窗口编排折展、卡片切换、限高放宽与针脚弹入曲线（cubic-bezier(.2,.8,.2,1)）。
  static const Curve rollingCurve = Cubic(0.2, 0.8, 0.2, 1);
  static final Curve rollingReverseCurve = rollingCurve.flipped;

  /// 思考流式预览窗步进滑行曲线：起手轻快利落、末尾丝滑缓停，兼顾灵动感与末行视线衔接。
  static const Curve thinkingStepCurve = Cubic(0.18, 0.88, 0.24, 1.0);

  // 反向曲线令牌（细则见 docs/rules/motion.md）：CurvedAnimation.reverseCurve、Hero.reverseCurve、
  // AnimatedSwitcher.switchOutCurve 与 AnimationStyle.reverseCurve 在收起 / 关闭时按
  // transform(t)（t 由 1 到 0）求值，直接传减速曲线会被倒放成先慢后快、起手迟滞。
  // 这些位置统一传下列翻转令牌；保持单例，底板等组件会断言前后 reverseCurve 为同一实例。
  static final Curve criticalReverseCurve = criticalCurve.flipped;
  static final Curve criticalFastReverseCurve = criticalFastCurve.flipped;
  static final Curve bounceReverseCurve = bounceCurve.flipped;

  /// 菜单 / 弹窗专用曲线（打开回弹，关闭临界阻尼不回弹）。
  static final Curve menuCurve = bounceCurve;
  static final Curve menuReverseCurve = criticalFastReverseCurve;

  /// 页面与展开收起曲线（水平整页入场/滑出采用零起手迟滞、零超调的顺滑减速曲线）。
  static final Curve pageCurve = standardCurve;
  static const Curve pageEnterCurve = Cubic(0.23, 0.72, 0.32, 1.0);
  static const Curve pageExitCurve = Cubic(0.20, 0.78, 0.28, 1.0);
  static final Curve pageReverseCurve = pageExitCurve.flipped;

  /// 底板退场反向曲线：起手即滑、末尾缓停。
  static final Curve sheetCloseReverseCurve = pageExitCurve.flipped;
  static final Curve expansionCurve = criticalCurve;
  static final Curve expansionSpacingCurve = Interval(
    0.15,
    1,
    curve: criticalCurve,
  );

  // Android 无障碍控件读取也会开启 accessibleNavigation，并不代表减少动画。
  static bool reduce(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context);

  /// 底部面板过渡：380ms 标准弹簧打开、280ms 起手即滑的减速退场（不回弹）。
  static AnimationStyle sheetStyle(
    BuildContext context, {
    Duration openDuration = sheetOpen,
  }) => reduce(context)
      ? AnimationStyle.noAnimation
      : AnimationStyle(
          duration: openDuration,
          reverseDuration: sheetClose,
          curve: sheetOpenCurve,
          reverseCurve: sheetCloseReverseCurve,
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
