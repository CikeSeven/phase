import 'dart:ui' show clampDouble, lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_menu_anchor.dart';
import '../../chat/chat_drawer_push_back.dart';

/// 右侧工作台滑出面板控制器：仅由按钮 / 代码开关与系统返回触发，不响应水平拖拽手势。
///
/// 职责边界：
/// - 输入：[open] / [close] 开关指令；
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

  void dispose() {
    _state = null;
    _isOpen.dispose();
    _progress.dispose();
  }
}

/// 铺满全屏的右侧工作台滑出容器（严格对齐设计稿 01）：
/// - 仅通过按钮或系统返回 / Android 预测性返回手势开关，无左右边缘滑动手势；
/// - 滑动与预测性返回拖动期间（0 < progress < 1）前缘（左侧）保持 20dp 圆角与向左阴影；
/// - 展开落稳后（progress == 1）贴合全屏直角，避免四角露出暗色底角；
/// - 经 [ChatDrawerPushBackProbe] 驱动聊天页向左侧缩成圆角卡片并在返回手势中同步复原。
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
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const double _maxBackRetract = 0.28;
  static const Duration _backCancelDuration = Duration(milliseconds: 220);
  static const Curve _backDragCurve = Curves.easeOutQuad;
  static const Curve _backCancelCurve = Curves.easeOutCubic;

  late final AnimationController _animation =
      AnimationController(
          vsync: this,
          duration: AppMotion.drawerOpen,
          reverseDuration: AppMotion.drawerClose,
        )
        ..addListener(_onAnimationTick)
        ..addStatusListener(_onStatusChanged);

  LocalHistoryEntry? _historyEntry;
  bool _backGestureActive = false;
  double _backGestureStartValue = 1.0;

  bool get _canHandleBackGesture {
    if (!mounted) return false;
    if (AppMotion.reduce(context)) return false;
    if (!widget.controller.isOpen || _animation.value <= 0.2) return false;
    if (AppMenuAnchor.hasOpenMenu) return false;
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
      widget.controller._syncProgress(_animation.value);
      widget.controller._syncOpen(_animation.value > 0.5);
    }
  }

  @override
  void dispose() {
    // 路由销毁阶段不再反向调用 entry.remove()，防止在树卸载过程中触发 OverlayEntry.setState。
    _historyEntry = null;
    WidgetsBinding.instance.removeObserver(this);
    widget.controller._detach(this);
    _animation.removeListener(_onAnimationTick);
    _animation.removeStatusListener(_onStatusChanged);
    _animation.dispose();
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

  void _onAnimationTick() {
    widget.controller._syncProgress(_animation.value);
    widget.pushBackController.wake();
    setState(() {});
  }

  void _onStatusChanged(AnimationStatus status) {
    // animateTo(0.0) 结束时也会上报 AnimationStatus.completed，必须按实际进度判定开关态。
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      final isOpen = _animation.value >= 0.5;
      if (!isOpen) _removeHistoryEntry();
      widget.controller._syncOpen(isOpen);
    }
  }

  void open() {
    FocusManager.instance.primaryFocus?.unfocus();
    _backGestureActive = false;
    _ensureHistoryEntry();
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
    _backGestureActive = false;
    _removeHistoryEntry();
    widget.pushBackController.wake();
    widget.controller._syncOpen(false);
    if (_animation.value <= 0) return;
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

  void _applyBackProgress(double rawProgress) {
    final eased = _backDragCurve.transform(clampDouble(rawProgress, 0, 1));
    final minVal = (_backGestureStartValue - _maxBackRetract).clamp(0.0, 1.0);
    _animation.value = lerpDouble(_backGestureStartValue, minVal, eased)!;
  }

  // WidgetsBindingObserver: Android 预测性返回手势回调。

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent || !_canHandleBackGesture) {
      return false;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    _backGestureActive = true;
    _animation.stop();
    _backGestureStartValue = _animation.value;
    widget.pushBackController.wake();
    _applyBackProgress(backEvent.progress);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!mounted || !_backGestureActive) return;
    widget.pushBackController.wake();
    _applyBackProgress(backEvent.progress);
  }

  @override
  void handleCancelBackGesture() {
    if (!mounted || !_backGestureActive) return;
    _backGestureActive = false;
    widget.pushBackController.wake();
    if (_animation.value >= 0.999) {
      _animation.value = 1.0;
      return;
    }
    _animation.animateTo(
      1.0,
      duration: _backCancelDuration,
      curve: _backCancelCurve,
    );
  }

  @override
  void handleCommitBackGesture() {
    if (!mounted || !_backGestureActive) return;
    _backGestureActive = false;
    // 直接从当前已退缩的 _animation.value 起步丝滑收拢至 0，零跳变。
    close();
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
              child: ClipRRect(borderRadius: radius, child: widget.child),
            ),
          ),
        ),
      ],
    );
  }
}
