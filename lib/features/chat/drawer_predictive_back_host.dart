import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../core/theme/app_motion.dart';
import '../../core/widgets/app_menu_anchor.dart';
import 'chat_drawer_push_back.dart';

enum _DrawerBackPhase { idle, dragging, cancelling, committing }

/// 为左侧会话侧栏接入与 [AppOptionSheet] 一致的贴边缩略预测性返回手势（`SystemChannels.backGesture`）。
///
/// 职责边界：
/// - 输入：[isOpenListenable]、[pushBackController] 与 [onCommitClose]；
/// - 输出：拖动期间以侧栏锚边中点（LTR 左缘中点）为锚点等比缩至 90% 并向退出方向轻移 24dp，
///   取消时平滑回弹复原，提交时保持当前缩略基线交由 [Scaffold] 无缝向左滑出；
/// - 副作用：仅在侧栏挂载期间注册 [WidgetsBindingObserver]，关闭卸载后自动注销。
class DrawerPredictiveBackHost extends StatefulWidget {
  const DrawerPredictiveBackHost({
    required this.isOpenListenable,
    required this.pushBackController,
    required this.onCommitClose,
    required this.child,
    super.key,
  });

  final ValueListenable<bool> isOpenListenable;
  final ChatDrawerPushBackController pushBackController;
  final VoidCallback onCommitClose;
  final Widget child;

  @override
  State<DrawerPredictiveBackHost> createState() =>
      _DrawerPredictiveBackHostState();
}

class _DrawerPredictiveBackHostState extends State<DrawerPredictiveBackHost>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  // 与 AppOptionSheet 预测性返回保持同一套物理比例与阻尼曲线：
  // 以锚边中点等比缩至 90% 并向离场方向轻移 24dp，避免另造视觉样式。
  static const double _minScale = 0.90;
  static const double _maxExitShift = 24.0;
  static const Duration _cancelDuration = Duration(milliseconds: 220);
  static const Curve _dragCurve = Curves.easeOutQuad;
  static const Curve _cancelCurve = Curves.easeOutCubic;

  late final AnimationController _dragProgress = AnimationController(
    vsync: this,
    value: 0,
  )..addListener(_onDragTick);

  _DrawerBackPhase _phase = _DrawerBackPhase.idle;
  double _commitScale = 1.0;
  double _commitShift = 0.0;

  bool get _canStartGesture {
    if (!mounted) return false;
    if (AppMotion.reduce(context)) return false;
    if (!widget.isOpenListenable.value) return false;
    if (AppMenuAnchor.hasOpenMenu) return false;
    return ModalRoute.isCurrentOf(context) == true;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.isOpenListenable.addListener(_onOpenChanged);
  }

  @override
  void didUpdateWidget(covariant DrawerPredictiveBackHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.isOpenListenable, widget.isOpenListenable)) {
      oldWidget.isOpenListenable.removeListener(_onOpenChanged);
      widget.isOpenListenable.addListener(_onOpenChanged);
    }
  }

  @override
  void dispose() {
    widget.isOpenListenable.removeListener(_onOpenChanged);
    WidgetsBinding.instance.removeObserver(this);
    _dragProgress.removeListener(_onDragTick);
    _dragProgress.dispose();
    super.dispose();
  }

  void _onDragTick() {
    widget.pushBackController.wake();
  }

  void _onOpenChanged() {
    if (widget.isOpenListenable.value &&
        _phase == _DrawerBackPhase.committing) {
      setState(() {
        _phase = _DrawerBackPhase.idle;
        _commitScale = 1.0;
        _commitShift = 0.0;
      });
      _dragProgress.value = 0;
    }
  }

  // WidgetsBindingObserver: Android 预测性返回手势回调。

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent || !_canStartGesture) {
      return false;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    _phase = _DrawerBackPhase.dragging;
    _dragProgress.stop();
    _dragProgress.value = _dragCurve.transform(
      clampDouble(backEvent.progress, 0, 1),
    );
    widget.pushBackController.wake();
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!mounted || _phase != _DrawerBackPhase.dragging) return;
    _dragProgress.value = _dragCurve.transform(
      clampDouble(backEvent.progress, 0, 1),
    );
    widget.pushBackController.wake();
  }

  @override
  void handleCancelBackGesture() {
    if (!mounted || _phase != _DrawerBackPhase.dragging) return;
    if (_dragProgress.value <= 0.001) {
      _dragProgress.value = 0;
      _phase = _DrawerBackPhase.idle;
      return;
    }
    _phase = _DrawerBackPhase.cancelling;
    _dragProgress
        .animateTo(0, duration: _cancelDuration, curve: _cancelCurve)
        .whenCompleteOrCancel(() {
          if (!mounted || _phase != _DrawerBackPhase.cancelling) return;
          _phase = _DrawerBackPhase.idle;
        });
  }

  @override
  void handleCommitBackGesture() {
    if (!mounted ||
        (_phase != _DrawerBackPhase.dragging &&
            _phase != _DrawerBackPhase.cancelling)) {
      return;
    }
    final t = _dragProgress.value;
    _dragProgress.stop();
    setState(() {
      _commitScale = lerpDouble(1.0, _minScale, t)!;
      _commitShift = lerpDouble(0.0, _maxExitShift, t)!;
      _phase = _DrawerBackPhase.committing;
    });
    widget.pushBackController.wake();
    // 保持当前缩略基线并交由 Scaffold 侧栏继续向左收起，首帧零跳变。
    widget.onCommitClose();
  }

  @override
  Widget build(BuildContext context) {
    final dir = Directionality.of(context);
    final sign = dir == TextDirection.ltr ? -1.0 : 1.0;
    final anchor = AlignmentDirectional.centerStart.resolve(dir);
    // 保持静息态与拖动期节点拓扑一致，避免子树 reparent 重置侧栏滚动与搜索状态。
    return AnimatedBuilder(
      animation: _dragProgress,
      child: widget.child,
      builder: (context, child) {
        final double scale;
        final double shift;
        switch (_phase) {
          case _DrawerBackPhase.idle:
            scale = 1.0;
            shift = 0.0;
          case _DrawerBackPhase.dragging:
          case _DrawerBackPhase.cancelling:
            final t = _dragProgress.value;
            scale = lerpDouble(1.0, _minScale, t)!;
            shift = lerpDouble(0.0, _maxExitShift, t)!;
          case _DrawerBackPhase.committing:
            scale = _commitScale;
            shift = _commitShift;
        }
        final matrix = scale == 1.0 && shift == 0.0
            ? Matrix4.identity()
            : (Matrix4.translationValues(shift * sign, 0, 0)
                ..scaleByDouble(scale, scale, 1, 1));
        return Transform(alignment: anchor, transform: matrix, child: child);
      },
    );
  }
}
