import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../core/theme/app_motion.dart';
import '../../core/widgets/app_menu_anchor.dart';
import 'chat_drawer_push_back.dart';

enum _DrawerBackPhase { idle, dragging, cancelling, committing }

/// 为左侧会话侧栏接入 Android 预测性返回手势（`SystemChannels.backGesture`）。
///
/// 职责边界：
/// - 输入：[isOpenListenable]、[drawerWidth]、[pushBackController] 与 [onCommitClose]；
/// - 输出：拖动期间沿收起方向平移内部子树（含 [ChatDrawerPushBackProbe]），
///   同步带动聊天页卡片等比复原；取消时平滑回位，提交时保持当前退缩偏移并触发关闭，零跳变；
/// - 副作用：仅在侧栏挂载期间注册 [WidgetsBindingObserver]，关闭卸载后自动注销。
class DrawerPredictiveBackHost extends StatefulWidget {
  const DrawerPredictiveBackHost({
    required this.isOpenListenable,
    required this.pushBackController,
    required this.drawerWidth,
    required this.onCommitClose,
    required this.child,
    super.key,
  });

  final ValueListenable<bool> isOpenListenable;
  final ChatDrawerPushBackController pushBackController;
  final double drawerWidth;
  final VoidCallback onCommitClose;
  final Widget child;

  @override
  State<DrawerPredictiveBackHost> createState() =>
      _DrawerPredictiveBackHostState();
}

class _DrawerPredictiveBackHostState extends State<DrawerPredictiveBackHost>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const double _maxRetractFraction = 0.24;
  static const Duration _cancelDuration = Duration(milliseconds: 220);
  static const Curve _dragCurve = Curves.easeOutQuad;
  static const Curve _cancelCurve = Curves.easeOutCubic;

  late final AnimationController _retract = AnimationController(
    vsync: this,
    value: 0,
  )..addListener(_onRetractTick);

  _DrawerBackPhase _phase = _DrawerBackPhase.idle;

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
    _retract.removeListener(_onRetractTick);
    _retract.dispose();
    super.dispose();
  }

  void _onRetractTick() {
    widget.pushBackController.wake();
  }

  void _onOpenChanged() {
    if (widget.isOpenListenable.value &&
        _phase == _DrawerBackPhase.committing) {
      _phase = _DrawerBackPhase.idle;
      _retract.value = 0;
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
    _retract.stop();
    _retract.value = _dragCurve.transform(
      clampDouble(backEvent.progress, 0, 1),
    );
    widget.pushBackController.wake();
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!mounted || _phase != _DrawerBackPhase.dragging) return;
    _retract.value = _dragCurve.transform(
      clampDouble(backEvent.progress, 0, 1),
    );
    widget.pushBackController.wake();
  }

  @override
  void handleCancelBackGesture() {
    if (!mounted || _phase != _DrawerBackPhase.dragging) return;
    if (_retract.value <= 0.001) {
      _retract.value = 0;
      _phase = _DrawerBackPhase.idle;
      return;
    }
    _phase = _DrawerBackPhase.cancelling;
    _retract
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
    _phase = _DrawerBackPhase.committing;
    _retract.stop();
    widget.pushBackController.wake();
    // 保持当前退缩偏移并交由 Scaffold 侧栏继续向左收起，避免释放瞬间先回弹再收起。
    widget.onCommitClose();
  }

  @override
  Widget build(BuildContext context) {
    final sign = Directionality.of(context) == TextDirection.ltr ? -1.0 : 1.0;
    // 保持静息态与拖动期节点拓扑一致，避免子树 reparent 重置侧栏滚动与搜索状态。
    return AnimatedBuilder(
      animation: _retract,
      child: widget.child,
      builder: (context, child) {
        final dx =
            _retract.value * widget.drawerWidth * _maxRetractFraction * sign;
        return Transform.translate(offset: Offset(dx, 0), child: child);
      },
    );
  }
}
