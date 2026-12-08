import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../chat/chat_drawer_push_back.dart';

/// 右侧工作台滑出面板控制器：支持程序化开关、全屏左滑跟手拖动与左缘右滑跟手收起。
///
/// 职责边界：
/// - 输入：手势增量、释放速度与开关指令；
/// - 输出：[progressListenable]（0 收起 → 1 铺满全屏）与 [isOpenListenable]；
/// - 副作用：驱动内部 [AnimationController] 并在状态变化时回调页面级状态同步。
class WorkbenchDrawerController {
  WorkbenchDrawerController({this.onChanged});

  final ValueChanged<bool>? onChanged;
  final ValueNotifier<bool> _isOpen = ValueNotifier<bool>(false);
  final ValueNotifier<double> _progress = ValueNotifier<double>(0);
  _WorkbenchDrawerOverlayState? _state;

  ValueListenable<bool> get isOpenListenable => _isOpen;
  ValueListenable<double> get progressListenable => _progress;
  bool get isOpen => _isOpen.value;
  double get progress => _progress.value;

  void _attach(_WorkbenchDrawerOverlayState state) {
    _state = state;
  }

  void _detach(_WorkbenchDrawerOverlayState state) {
    if (identical(_state, state)) _state = null;
  }

  void _syncProgress(double value) {
    _progress.value = value;
  }

  void _syncOpen(bool open) {
    if (_isOpen.value == open) return;
    _isOpen.value = open;
    onChanged?.call(open);
  }

  void open() => _state?.open();

  void close() => _state?.close();

  void startDrag() => _state?.startDrag();

  void updateDrag(double deltaX, double viewportWidth, TextDirection dir) =>
      _state?.updateDrag(deltaX, viewportWidth, dir);

  void endDrag(double velocityX, double viewportWidth, TextDirection dir) =>
      _state?.endDrag(velocityX, viewportWidth, dir);

  void cancelDrag() => _state?.cancelDrag();

  void dispose() {
    _state = null;
    _isOpen.dispose();
    _progress.dispose();
  }
}

/// 铺满全屏的右侧工作台滑出容器（严格对齐设计稿 01）：
/// - 滑动过程中（0 < progress < 1）前缘（左侧）保持 20dp 圆角与向左阴影；
/// - 展开落稳后（progress == 1）贴合全屏直角，避免四角露出暗色底角；
/// - 经 [ChatDrawerPushBackProbe] 驱动聊天页向左侧缩成圆角卡片。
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
    with SingleTickerProviderStateMixin {
  static const _minFlingVelocity = 365.0;
  static const _closeEdgeDragWidth = 24.0;

  late final AnimationController _animation =
      AnimationController(
          vsync: this,
          duration: AppMotion.drawerOpen,
          reverseDuration: AppMotion.drawerClose,
        )
        ..addListener(_onAnimationTick)
        ..addStatusListener(_onStatusChanged);

  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    widget.controller._attach(this);
  }

  @override
  void didUpdateWidget(covariant WorkbenchDrawerOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller._detach(this);
      widget.controller._attach(this);
      widget.controller._syncProgress(_animation.value);
      widget.controller._syncOpen(_animation.value > 0.5);
    }
  }

  @override
  void dispose() {
    widget.controller._detach(this);
    _animation.removeListener(_onAnimationTick);
    _animation.removeStatusListener(_onStatusChanged);
    _animation.dispose();
    super.dispose();
  }

  void _onAnimationTick() {
    widget.controller._syncProgress(_animation.value);
    widget.pushBackController.wake();
    setState(() {});
  }

  void _onStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      widget.controller._syncOpen(true);
    } else if (status == AnimationStatus.dismissed) {
      widget.controller._syncOpen(false);
    }
  }

  void open() {
    FocusManager.instance.primaryFocus?.unfocus();
    widget.pushBackController.wake();
    widget.controller._syncOpen(true);
    if (AppMotion.reduce(context)) {
      _animation.value = 1.0;
      return;
    }
    _animation.animateTo(
      1.0,
      duration: AppMotion.drawerOpen,
      curve: AppMotion.pageEnterCurve,
    );
  }

  void close() {
    FocusManager.instance.primaryFocus?.unfocus();
    widget.pushBackController.wake();
    widget.controller._syncOpen(false);
    if (AppMotion.reduce(context)) {
      _animation.value = 0.0;
      return;
    }
    // 使用 pageExitCurve 直接从当前进度向 0 收拢，起手即动、末尾缓停（符合 docs/rules/motion.md）。
    _animation.animateTo(
      0.0,
      duration: AppMotion.drawerClose,
      curve: AppMotion.pageExitCurve,
    );
  }

  void startDrag() {
    _dragging = true;
    FocusManager.instance.primaryFocus?.unfocus();
    _animation.stop();
    widget.pushBackController.wake();
  }

  void updateDrag(double deltaX, double viewportWidth, TextDirection dir) {
    if (viewportWidth <= 0) return;
    final sign = dir == TextDirection.ltr ? -1.0 : 1.0;
    final next = (_animation.value + (deltaX / viewportWidth) * sign).clamp(
      0.0,
      1.0,
    );
    _animation.value = next;
    widget.controller._syncOpen(next > 0.5);
  }

  void endDrag(double velocityX, double viewportWidth, TextDirection dir) {
    _dragging = false;
    if (_animation.isDismissed) {
      widget.controller._syncOpen(false);
      return;
    }
    final sign = dir == TextDirection.ltr ? -1.0 : 1.0;
    final directedVelocity = velocityX * sign;
    final reduced = AppMotion.reduce(context);
    if (directedVelocity.abs() >= _minFlingVelocity) {
      final shouldOpen = directedVelocity > 0;
      widget.controller._syncOpen(shouldOpen);
      if (reduced) {
        _animation.value = shouldOpen ? 1.0 : 0.0;
        return;
      }
      final normalizedVelocity = (directedVelocity / math.max(1, viewportWidth))
          .clamp(-8.0, 8.0);
      if (shouldOpen) {
        _animation.animateWith(
          SpringSimulation(
            AppMotion.criticalSpring,
            _animation.value,
            1.0,
            normalizedVelocity,
          ),
        );
      } else {
        // 收起始终起手即滑且无回弹。
        _animation.animateTo(
          0.0,
          duration: AppMotion.drawerClose,
          curve: AppMotion.pageExitCurve,
        );
      }
      return;
    }
    if (_animation.value >= 0.38) {
      open();
    } else {
      close();
    }
  }

  void cancelDrag() {
    if (!_dragging) return;
    _dragging = false;
    if (_animation.value >= 0.5) {
      open();
    } else {
      close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = _animation.value;
    if (t <= 0) return const SizedBox.shrink();

    final qy = context.qy;
    final size = MediaQuery.sizeOf(context);
    final dir = Directionality.of(context);
    final isLtr = dir == TextDirection.ltr;
    final slideOffset = (1 - t) * size.width * (isLtr ? 1.0 : -1.0);
    final sliding = t < 0.999;
    final radius = sliding
        ? BorderRadiusDirectional.horizontal(
            start: const Radius.circular(AppRadius.sheet),
          ).resolve(dir)
        : BorderRadius.zero;

    return Stack(
      fit: StackFit.expand,
      children: [
        // 遮罩层：随露出进度渐显，点击可收起。
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: close,
          child: ColoredBox(color: qy.scrim.withValues(alpha: qy.scrim.a * t)),
        ),
        Transform.translate(
          offset: Offset(slideOffset, 0),
          child: ChatDrawerPushBackProbe(
            controller: widget.pushBackController,
            side: ChatDrawerPushBackSide.end,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: radius,
                boxShadow: sliding
                    ? [
                        BoxShadow(
                          color: qy.shadow,
                          blurRadius: 24,
                          offset: Offset(isLtr ? -8 : 8, 0),
                        ),
                      ]
                    : null,
              ),
              child: ClipRRect(
                borderRadius: radius,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    widget.child,
                    // 面板前缘 24dp 边缘热区：支持右滑跟手收起，同时不抢占网页正文横向滑动。
                    PositionedDirectional(
                      start: 0,
                      top: 0,
                      bottom: 0,
                      width: _closeEdgeDragWidth,
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onHorizontalDragStart: (_) => startDrag(),
                        onHorizontalDragUpdate: (details) => updateDrag(
                          details.primaryDelta ?? 0,
                          size.width,
                          dir,
                        ),
                        onHorizontalDragEnd: (details) => endDrag(
                          details.velocity.pixelsPerSecond.dx,
                          size.width,
                          dir,
                        ),
                        onHorizontalDragCancel: cancelDrag,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 仅接受向工作台展开方向（LTR 为左滑）的全屏手势探测器。
///
/// 向右滑动时立刻主动放弃手势竞技场，让位于左侧全屏会话侧栏；
/// 嵌套在 [ChatHorizontalDragRegion] 内，因此代码块/表格横滚仍享有最高优先级。
class WorkbenchOpenSwipeDetector extends StatelessWidget {
  const WorkbenchOpenSwipeDetector({
    required this.controller,
    required this.enabledListenable,
    required this.child,
    this.touchSlop = 36.0,
    super.key,
  });

  final WorkbenchDrawerController controller;
  final ValueListenable<bool> enabledListenable;
  final double touchSlop;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final dir = Directionality.of(context);
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: {
        _DirectionalWorkbenchSwipeRecognizer:
            GestureRecognizerFactoryWithHandlers<
              _DirectionalWorkbenchSwipeRecognizer
            >(
              () => _DirectionalWorkbenchSwipeRecognizer(
                textDirection: dir,
                slop: touchSlop,
                isEnabled: () => enabledListenable.value,
              ),
              (recognizer) {
                recognizer.textDirection = dir;
                recognizer.slop = touchSlop;
                recognizer.isEnabled = () => enabledListenable.value;
                recognizer.onStart = controller.startDrag;
                recognizer.onUpdate = (dx) =>
                    controller.updateDrag(dx, width, dir);
                recognizer.onEnd = (vx) => controller.endDrag(vx, width, dir);
                recognizer.onCancel = controller.cancelDrag;
              },
            ),
      },
      child: child,
    );
  }
}

class _DirectionalWorkbenchSwipeRecognizer
    extends OneSequenceGestureRecognizer {
  _DirectionalWorkbenchSwipeRecognizer({
    required this.textDirection,
    required this.slop,
    required this.isEnabled,
  });

  TextDirection textDirection;
  double slop;
  bool Function() isEnabled;
  VoidCallback? onStart;
  ValueChanged<double>? onUpdate;
  ValueChanged<double>? onEnd;
  VoidCallback? onCancel;

  int? _pointer;
  Offset _startPosition = Offset.zero;
  Offset _lastPosition = Offset.zero;
  bool _accepted = false;
  VelocityTracker? _velocityTracker;

  @override
  String get debugDescription => 'directional workbench open swipe';

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (!isEnabled() || _pointer != null) return;
    _pointer = event.pointer;
    _startPosition = event.position;
    _lastPosition = event.position;
    _accepted = false;
    _velocityTracker = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
    startTrackingPointer(event.pointer, event.transform);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (event is PointerMoveEvent) {
      _velocityTracker?.addPosition(event.timeStamp, event.position);
      final delta = event.position - _lastPosition;
      _lastPosition = event.position;
      if (_accepted) {
        onUpdate?.call(delta.dx);
        return;
      }
      final total = event.position - _startPosition;
      // LTR 需向左拖（dx < 0），RTL 需向右拖（dx > 0）。
      final openingDelta = textDirection == TextDirection.ltr
          ? -total.dx
          : total.dx;
      final absDy = total.dy.abs();
      if (openingDelta < -8 || (absDy > slop && absDy >= openingDelta.abs())) {
        _rejectCurrent();
        return;
      }
      if (openingDelta >= slop && openingDelta > absDy * 1.15) {
        _accepted = true;
        resolve(GestureDisposition.accepted);
        onStart?.call();
        // 越过门槛后的首段有效位移平滑带入，不跳变也不丢失跟手。
        onUpdate?.call(delta.dx);
      }
    } else if (event is PointerUpEvent) {
      final pointer = _pointer;
      final velocity = _velocityTracker?.getVelocity().pixelsPerSecond.dx ?? 0;
      final wasAccepted = _accepted;
      if (!wasAccepted && pointer != null) {
        resolvePointer(pointer, GestureDisposition.rejected);
      }
      _reset();
      if (wasAccepted) {
        onEnd?.call(velocity);
      }
    } else if (event is PointerCancelEvent) {
      final pointer = _pointer;
      final wasAccepted = _accepted;
      if (!wasAccepted && pointer != null) {
        resolvePointer(pointer, GestureDisposition.rejected);
      }
      _reset();
      if (wasAccepted) {
        onCancel?.call();
      }
    }
  }

  void _rejectCurrent() {
    final pointer = _pointer;
    if (pointer != null) {
      resolvePointer(pointer, GestureDisposition.rejected);
    }
    _reset();
  }

  void _reset() {
    final pointer = _pointer;
    _pointer = null;
    _accepted = false;
    _velocityTracker = null;
    if (pointer != null) {
      stopTrackingPointer(pointer);
    }
  }

  @override
  void acceptGesture(int pointer) {
    if (pointer != _pointer) return;
    // 未达到有效左滑门槛时被竞技场 sweep 选中（如空白处轻点）不得误触发展开。
    if (!_accepted) {
      _reset();
    }
  }

  @override
  void rejectGesture(int pointer) {
    if (pointer != _pointer) return;
    final wasAccepted = _accepted;
    _reset();
    if (wasAccepted) {
      onCancel?.call();
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}
}
