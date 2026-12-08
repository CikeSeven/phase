import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/predictive_back_kinematics.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_menu_anchor.dart';
import '../../chat/chat_drawer_push_back.dart';

/// 右侧工作台滑出面板控制器：仅由按钮 / 代码开关与系统返回触发，不响应水平拖拽手势。
///
/// 职责边界：
/// - 输入：[open] / [close] 开关指令；
/// - 输出：[progressListenable]（0 收起 → 1 铺满全屏）、[isOpenListenable] 与 [isSettledListenable]；
/// - 副作用：驱动内部动画并在状态变化时回调页面级状态同步。
class WorkbenchDrawerController {
  WorkbenchDrawerController({this.onChanged});

  final ValueChanged<bool>? onChanged;
  final ValueNotifier<bool> _isOpen = ValueNotifier<bool>(false);
  final ValueNotifier<double> _progress = ValueNotifier<double>(0);
  final ValueNotifier<bool> _isSettled = ValueNotifier<bool>(false);
  bool _nestedBackBlocked = false;
  _WorkbenchDrawerOverlayState? _state;

  ValueListenable<bool> get isOpenListenable => _isOpen;
  ValueListenable<double> get progressListenable => _progress;

  /// 工作台是否已完全展开落稳（滑入动画完成且未处于预测返回手势中）。
  ValueListenable<bool> get isSettledListenable => _isSettled;

  bool get isOpen => _isOpen.value;
  double get progress => _progress.value;
  bool get isSettled => _isSettled.value;
  bool get _hasNestedBack => _nestedBackBlocked;

  /// 当工作台内部标签持有局部返回层（如文件管理进入子目录）时暂停外层预测性返回，
  /// 让系统返回手势优先逐级回退内部状态。
  void setNestedBackBlocked(bool blocked) {
    _nestedBackBlocked = blocked;
  }

  void _attach(_WorkbenchDrawerOverlayState state) {
    _state = state;
  }

  void _detach(_WorkbenchDrawerOverlayState state) {
    if (identical(_state, state)) _state = null;
  }

  void _syncProgress(double value) {
    _progress.value = value;
  }

  void _syncSettled(bool settled) {
    if (_isSettled.value == settled) return;
    _isSettled.value = settled;
  }

  void _syncOpen(bool open) {
    if (_isOpen.value == open) return;
    _isOpen.value = open;
    onChanged?.call(open);
  }

  void open() => _state?.open();

  void close() => _state?.close();

  void dispose() {
    _state = null;
    _isOpen.dispose();
    _progress.dispose();
    _isSettled.dispose();
  }
}

enum _WorkbenchBackPhase { idle, dragging, cancelling, committing }

/// 铺满全屏的右侧工作台滑出容器：
/// - 仅通过按钮或系统返回 / Android 预测性返回手势开合，无左右边缘滑动手势；
/// - 预测性返回直接复用页面级 [PredictiveBackKinematics]（缩至 0.88、向手势对侧偏移、
///   屏幕物理圆角与 1dp 描边、取消复原、确认向右滑出），与应用内其他页面保持完全一致；
/// - 常规开合使用单次光栅化的 [RepaintBoundary] + GPU 仿射变换，零逐帧 `setState` 与阴影模糊开销。
class WorkbenchDrawerOverlay extends StatefulWidget {
  const WorkbenchDrawerOverlay({
    required this.controller,
    required this.pushBackController,
    required this.child,
    super.key,
  });

  final WorkbenchDrawerController controller;
  final ChatDrawerPushBackController pushBackController;
  final Widget child;

  @override
  State<WorkbenchDrawerOverlay> createState() => _WorkbenchDrawerOverlayState();
}

class _WorkbenchDrawerOverlayState extends State<WorkbenchDrawerOverlay>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const Duration _backCancelDuration = Duration(milliseconds: 220);

  late final AnimationController _slideAnim =
      AnimationController(
          vsync: this,
          duration: AppMotion.drawerOpen,
          reverseDuration: AppMotion.drawerClose,
        )
        ..addListener(_onSlideTick)
        ..addStatusListener(_onSlideStatusChanged);

  late final AnimationController _backAnim = AnimationController(
    vsync: this,
    value: 1.0,
  );

  late final Listenable _combinedAnim = Listenable.merge([
    _slideAnim,
    _backAnim,
  ]);

  LocalHistoryEntry? _historyEntry;
  bool _visible = false;
  _WorkbenchBackPhase _backPhase = _WorkbenchBackPhase.idle;
  SwipeEdge _swipeEdge = SwipeEdge.left;
  PredictiveBackSnapshot? _releaseSnapshot;
  double _cancelStartRouteAnim = PredictiveBackKinematics.maxRouteAnim;

  bool get _canHandleBackGesture {
    if (!mounted) return false;
    if (AppMotion.reduce(context)) return false;
    if (!widget.controller.isOpen || _slideAnim.value < 0.99) return false;
    if (_backPhase != _WorkbenchBackPhase.idle) return false;
    if (AppMenuAnchor.hasOpenMenu || widget.controller._hasNestedBack) {
      return false;
    }
    return ModalRoute.isCurrentOf(context) == true;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller._attach(this);
  }

  @override
  void didUpdateWidget(covariant WorkbenchDrawerOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller._detach(this);
      widget.controller._attach(this);
      widget.controller._syncProgress(_slideAnim.value);
      widget.controller._syncOpen(_slideAnim.value >= 0.5);
      widget.controller._syncSettled(
        _slideAnim.value >= 0.999 && _backPhase == _WorkbenchBackPhase.idle,
      );
    }
  }

  @override
  void dispose() {
    // 路由销毁阶段不再反向调用 entry.remove()，防止在树卸载过程中触发 OverlayEntry.setState。
    _historyEntry = null;
    WidgetsBinding.instance.removeObserver(this);
    widget.controller._detach(this);
    _slideAnim.removeListener(_onSlideTick);
    _slideAnim.removeStatusListener(_onSlideStatusChanged);
    _slideAnim.dispose();
    _backAnim.dispose();
    super.dispose();
  }

  void _ensureHistoryEntry() {
    if (_historyEntry != null) return;
    final route = ModalRoute.of(context);
    if (route == null) return;
    _historyEntry = LocalHistoryEntry(
      onRemove: _handleHistoryEntryRemoved,
      impliesAppBarDismissal: false,
    );
    route.addLocalHistoryEntry(_historyEntry!);
  }

  void _removeHistoryEntry() {
    final entry = _historyEntry;
    if (entry == null) return;
    _historyEntry = null;
    entry.remove();
  }

  void _handleHistoryEntryRemoved() {
    // 若 _historyEntry 已由 _removeHistoryEntry 清空，说明是 close() 主动清理，避免重入。
    if (_historyEntry == null) return;
    _historyEntry = null;
    if (!mounted) return;
    close();
  }

  void _onSlideTick() {
    final value = _slideAnim.value;
    widget.controller._syncProgress(value);
    if (_backPhase == _WorkbenchBackPhase.idle) {
      widget.pushBackController.wake();
    }
  }

  void _onSlideStatusChanged(AnimationStatus status) {
    // animateTo(0.0) 结束时也会上报 AnimationStatus.completed，必须按实际进度判定开关态。
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      final isOpen = _slideAnim.value >= 0.5;
      if (!isOpen) _removeHistoryEntry();
      widget.controller._syncOpen(isOpen);
      widget.controller._syncSettled(
        isOpen && _backPhase == _WorkbenchBackPhase.idle,
      );
      if (!isOpen && _backPhase == _WorkbenchBackPhase.idle && _visible) {
        setState(() => _visible = false);
      }
    }
  }

  void open() {
    FocusManager.instance.primaryFocus?.unfocus();
    _backAnim.stop();
    _ensureHistoryEntry();
    widget.pushBackController.wake();
    widget.controller._syncOpen(true);

    final needsRebuild = !_visible || _backPhase != _WorkbenchBackPhase.idle;
    if (needsRebuild) {
      setState(() {
        _visible = true;
        _backPhase = _WorkbenchBackPhase.idle;
        _releaseSnapshot = null;
      });
    }

    if (AppMotion.reduce(context)) {
      _slideAnim.value = 1.0;
      widget.controller._syncSettled(true);
      return;
    }
    widget.controller._syncSettled(false);
    _slideAnim.animateTo(
      1.0,
      duration: AppMotion.drawerOpen,
      curve: AppMotion.pageEnterCurve,
    );
  }

  void close() {
    FocusManager.instance.primaryFocus?.unfocus();
    _backAnim.stop();
    _removeHistoryEntry();
    widget.pushBackController.wake();
    widget.controller._syncOpen(false);
    widget.controller._syncSettled(false);

    if (_backPhase != _WorkbenchBackPhase.idle) {
      setState(() {
        _backPhase = _WorkbenchBackPhase.idle;
        _releaseSnapshot = null;
      });
    }
    if (_slideAnim.value <= 0) {
      if (_visible) setState(() => _visible = false);
      return;
    }
    if (AppMotion.reduce(context)) {
      _slideAnim.value = 0.0;
      if (_visible) setState(() => _visible = false);
      return;
    }
    // 使用 pageExitCurve 直接从当前进度向 0 收拢，起手即动、末尾缓停（符合 docs/rules/motion.md）。
    _slideAnim.animateTo(
      0.0,
      duration: AppMotion.drawerClose,
      curve: AppMotion.pageExitCurve,
    );
  }

  PredictiveBackSnapshot _captureBackSnapshot(
    Size screenSize,
    BorderRadius? displayRadii,
  ) => PredictiveBackKinematics.computeDragSnapshot(
    screenSize: screenSize,
    displayRadii: displayRadii,
    progress: PredictiveBackKinematics.dragProgressFromRouteAnim(
      _backAnim.value,
    ),
    swipeEdge: _swipeEdge,
  );

  // WidgetsBindingObserver: 复用 PredictiveBackKinematics 的页面级预测性返回手势。

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent || !_canHandleBackGesture) {
      return false;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    _swipeEdge = backEvent.swipeEdge;
    _releaseSnapshot = null;
    _backAnim.stop();
    _backAnim.value = PredictiveBackKinematics.routeAnimForDrag(
      backEvent.progress,
    );
    widget.controller._syncSettled(false);
    setState(() => _backPhase = _WorkbenchBackPhase.dragging);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!mounted || _backPhase != _WorkbenchBackPhase.dragging) return;
    // 拖动期间仅更新 AnimationController.value，零 setState 开销。
    _swipeEdge = backEvent.swipeEdge;
    _backAnim.value = PredictiveBackKinematics.routeAnimForDrag(
      backEvent.progress,
    );
  }

  @override
  void handleCancelBackGesture() {
    if (!mounted || _backPhase != _WorkbenchBackPhase.dragging) return;
    final snapshot = _captureBackSnapshot(
      MediaQuery.sizeOf(context),
      MediaQuery.maybeDisplayCornerRadiiOf(context),
    );
    _cancelStartRouteAnim = _backAnim.value;
    setState(() {
      _releaseSnapshot = snapshot;
      _backPhase = _WorkbenchBackPhase.cancelling;
    });
    _backAnim
        .animateTo(1.0, duration: _backCancelDuration, curve: Curves.linear)
        .whenCompleteOrCancel(() {
          if (!mounted || _backPhase != _WorkbenchBackPhase.cancelling) return;
          setState(() {
            _backPhase = _WorkbenchBackPhase.idle;
            _releaseSnapshot = null;
          });
          widget.controller._syncSettled(_slideAnim.value >= 0.999);
        });
  }

  @override
  void handleCommitBackGesture() {
    if (!mounted ||
        (_backPhase != _WorkbenchBackPhase.dragging &&
            _backPhase != _WorkbenchBackPhase.cancelling)) {
      return;
    }
    final snapshot = _captureBackSnapshot(
      MediaQuery.sizeOf(context),
      MediaQuery.maybeDisplayCornerRadiiOf(context),
    );
    _removeHistoryEntry();
    widget.controller._syncOpen(false);
    widget.controller._syncSettled(false);
    setState(() {
      _releaseSnapshot = snapshot;
      _backPhase = _WorkbenchBackPhase.committing;
    });
    _backAnim.value = 1.0;
    _backAnim
        .animateTo(0.0, duration: AppMotion.pageClose, curve: Curves.linear)
        .whenCompleteOrCancel(() {
          if (!mounted || _backPhase != _WorkbenchBackPhase.committing) return;
          _slideAnim.value = 0.0;
          widget.controller._syncProgress(0.0);
          setState(() {
            _backPhase = _WorkbenchBackPhase.idle;
            _releaseSnapshot = null;
            _visible = false;
          });
        });
  }

  PageTransitionVisuals _resolvePredictiveVisuals(
    Size screenSize,
    BorderRadius? displayRadii,
  ) => switch (_backPhase) {
    _WorkbenchBackPhase.dragging => PredictiveBackKinematics.fromDragSnapshot(
      _captureBackSnapshot(screenSize, displayRadii),
    ),
    _WorkbenchBackPhase.cancelling =>
      _releaseSnapshot == null
          ? PageTransitionVisuals.idle
          : PredictiveBackKinematics.resolveCancel(
              snap: _releaseSnapshot!,
              routeAnim: _backAnim.value,
              cancelStartRouteAnim: _cancelStartRouteAnim,
            ),
    _WorkbenchBackPhase.committing =>
      _releaseSnapshot == null
          ? PageTransitionVisuals.idle
          : PredictiveBackKinematics.resolveCommit(
              screenSize: screenSize,
              snap: _releaseSnapshot!,
              routeAnim: _backAnim.value,
            ),
    _WorkbenchBackPhase.idle => PageTransitionVisuals.idle,
  };

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();

    final qy = context.qy;
    final screenSize = MediaQuery.sizeOf(context);
    final displayRadii = MediaQuery.maybeDisplayCornerRadiiOf(context);
    final dir = Directionality.of(context);
    final isLtr = dir == TextDirection.ltr;
    final inPredictiveBack = _backPhase != _WorkbenchBackPhase.idle;

    // 始终保持固定 RepaintBoundary + ChatDrawerPushBackProbe 拓扑，避免 reparent
    // 导致原生 AndroidView WebView 被重建，同时将面板缓存为单张 GPU 纹理高速合成。
    final cachedContent = RepaintBoundary(child: widget.child);

    return AnimatedBuilder(
      animation: _combinedAnim,
      child: cachedContent,
      builder: (context, child) {
        final double scrimAlpha;
        final Matrix4 matrix;
        final BorderRadius radius;
        final Color? borderColor;

        if (inPredictiveBack) {
          final v = _resolvePredictiveVisuals(screenSize, displayRadii);
          scrimAlpha = v.active && v.scrimFactor > 0.001
              ? clampDouble(qy.scrim.a * v.scrimFactor, 0, 1)
              : 0.0;
          matrix = !v.active
              ? Matrix4.identity()
              : (Matrix4.translationValues(v.dx, 0, 0)
                  ..scaleByDouble(v.scale, v.scale, 1, 1));
          radius = v.radius;
          borderColor = v.active && v.borderAlpha > 0.001
              ? qy.line.withValues(alpha: clampDouble(v.borderAlpha, 0, 1))
              : null;
        } else {
          final t = _slideAnim.value;
          final sliding = t < 0.999;
          final dx = (1 - t) * screenSize.width * (isLtr ? 1.0 : -1.0);
          scrimAlpha = clampDouble(qy.scrim.a * t, 0, 1);
          matrix = dx == 0
              ? Matrix4.identity()
              : Matrix4.translationValues(dx, 0, 0);
          radius = sliding
              ? BorderRadiusDirectional.horizontal(
                  start: const Radius.circular(AppRadius.sheet),
                ).resolve(dir)
              : BorderRadius.zero;
          borderColor = sliding ? qy.line.withValues(alpha: 0.85) : null;
        }

        return Stack(
          fit: StackFit.expand,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: inPredictiveBack ? null : close,
              child: ColoredBox(
                color: scrimAlpha > 0.001
                    ? qy.scrim.withValues(alpha: scrimAlpha)
                    : Colors.transparent,
              ),
            ),
            Transform(
              alignment: Alignment.center,
              transform: matrix,
              child: ChatDrawerPushBackProbe(
                controller: widget.pushBackController,
                side: ChatDrawerPushBackSide.end,
                // 预测性返回期间停用推压探针，使底层聊天页以 1.0 原尺寸呈现，
                // 与其他页面的预测性返回观感完全一致（避免双层缩略卡片叠加）。
                active: !inPredictiveBack,
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: borderColor == null
                      ? const BoxDecoration()
                      : BoxDecoration(
                          borderRadius: radius,
                          border: Border.all(color: borderColor),
                        ),
                  child: ClipRRect(
                    borderRadius: radius,
                    clipBehavior: radius == BorderRadius.zero
                        ? Clip.none
                        : Clip.antiAlias,
                    child: child,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
