/// 垂直嵌套滚动原生跟手移交控制器与通用容器。
///
/// 输入：内层垂直滚动视图（[SingleChildScrollView] / [ListView] / `reverse: true` 虚拟列表），
/// 与外层垂直 [Scrollable]（如聊天消息列表）。
/// 输出：
/// - 内层尚未触顶/触底时正常在卡片内滚动；
/// - 到达顶部或底部边界继续拖动（或起点已在边界并朝外侧拖动）时，同一手指无需抬起，
///   在边界帧精确拆分位移并切换为外层 [ScrollPosition.drag] 原生拖动会话，
///   全量透传逐帧 `DragUpdateDetails` 与松手速度 `DragEndDetails`（完整保留外层惯性 Fling
///   与越界拉伸反馈），彻底消除传统 `OverscrollNotification + jumpTo` 的粘滞与刹停感；
/// - 鼠标滚轮 / 触控板在触边时同步转发剩余增量至外层 `pointerScroll`；
/// - 内层内容未超限高时配合 [ClampingScrollPhysics] 不抢占手势竞技场，由外层直接接管。
/// 副作用：管理内层与外层的 [ScrollHoldController] / [Drag] 生命周期，卸载或打断时安全释放。
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 支持在触顶 / 触底时无缝把原生 [Drag] 与惯性 Fling 移交给外层垂直 [Scrollable] 的控制器。
class NestedScrollHandoffController extends ScrollController {
  NestedScrollHandoffController({
    super.initialScrollOffset,
    super.keepScrollOffset,
    super.debugLabel,
    this.handoffEnabled = true,
  });

  /// 是否允许在触顶 / 触底时将手势移交给最近的外层垂直滚动容器。
  final bool handoffEnabled;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _NestedScrollHandoffPosition(
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
    debugLabel: debugLabel,
    handoffEnabled: handoffEnabled,
  );
}

class _NestedScrollHandoffPosition extends ScrollPositionWithSingleContext {
  _NestedScrollHandoffPosition({
    required super.physics,
    required super.context,
    required this.handoffEnabled,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  static const double _edgeEpsilon = 1e-4;

  final bool handoffEnabled;
  _NestedHandoffDrag? _activeHandoffDrag;

  bool get _isReversed => axisDirectionIsReversed(axisDirection);

  /// 定位严格位于当前 [Scrollable] 之上的最近垂直滚动位置。
  ScrollPosition? _resolveOuterPosition() {
    if (!handoffEnabled) return null;
    final scrollContext = context;
    if (scrollContext is! ScrollableState || !scrollContext.mounted) {
      return null;
    }
    // ScrollableState.context 位于当前 Scrollable 外部（其 _ScrollableScope 在子级），
    // 因此 Scrollable.maybeOf 命中的是严格外层的垂直 Scrollable。
    final outer = Scrollable.maybeOf(
      scrollContext.context,
      axis: Axis.vertical,
    )?.position;
    if (outer == null || identical(outer, this)) return null;
    if (!outer.hasPixels || !outer.hasContentDimensions) return null;
    return outer;
  }

  bool _canOuterAcceptDrag(ScrollPosition outer) =>
      outer.maxScrollExtent > outer.minScrollExtent + _edgeEpsilon ||
      outer.physics.shouldAcceptUserOffset(outer);

  /// 返回屏幕垂直拖动增量 [primaryDelta]（>0 手指下移，<0 手指上移）下，
  /// 内层在对应方向上剩余的可滚动正像素数。
  double _availableRoomForPrimaryDelta(double primaryDelta) {
    if (!hasPixels || !hasContentDimensions) return 0.0;
    final desiredPixelDelta = _isReversed ? primaryDelta : -primaryDelta;
    if (desiredPixelDelta < 0) {
      return (pixels - minScrollExtent).clamp(0.0, double.infinity);
    }
    if (desiredPixelDelta > 0) {
      return (maxScrollExtent - pixels).clamp(0.0, double.infinity);
    }
    return 0.0;
  }

  Drag _startInnerDrag(
    DragStartDetails details,
    VoidCallback onInnerDragCanceled,
  ) => super.drag(details, onInnerDragCanceled);

  bool get _isHolding => activity is HoldScrollActivity;

  void _finishInnerDragSilently() {
    goIdle();
  }

  @override
  Drag drag(DragStartDetails details, VoidCallback dragCancelCallback) {
    _activeHandoffDrag?.cancel();
    late final _NestedHandoffDrag handoff;
    handoff = _NestedHandoffDrag(
      position: this,
      startDetails: details,
      onDragCanceled: () {
        if (identical(_activeHandoffDrag, handoff)) {
          _activeHandoffDrag = null;
        }
        dragCancelCallback();
      },
    );
    _activeHandoffDrag = handoff;
    return handoff;
  }

  @override
  void pointerScroll(double delta) {
    if (delta == 0.0 || !hasPixels || !hasContentDimensions) {
      super.pointerScroll(delta);
      return;
    }
    final clamped = (pixels + delta).clamp(minScrollExtent, maxScrollExtent);
    final consumed = clamped - pixels;
    final overflow = delta - consumed;
    if (consumed.abs() > _edgeEpsilon) {
      super.pointerScroll(consumed);
    }
    if (overflow.abs() > _edgeEpsilon) {
      final outer = _resolveOuterPosition();
      if (outer != null && _canOuterAcceptDrag(outer)) {
        final sameAxisDirection =
            axisDirectionIsReversed(outer.axisDirection) == _isReversed;
        outer.pointerScroll(sameAxisDirection ? overflow : -overflow);
      }
    }
  }

  @override
  void dispose() {
    final active = _activeHandoffDrag;
    _activeHandoffDrag = null;
    active?.disposeFromPosition();
    super.dispose();
  }
}

/// 单次垂直触摸拖动的内外层协调器：
/// - 在内层边界内驱动内层原生 [ScrollDragController]；
/// - 触达边界（或起步即在边界外侧方向）时精确拆分当帧余量并交棒给外层 [ScrollPosition.drag]；
/// - 一旦交棒给外层，本次未抬手的拖动全程由外层原生接管（含反向微调与松手惯性 Fling）。
class _NestedHandoffDrag implements Drag {
  _NestedHandoffDrag({
    required this.position,
    required this.startDetails,
    required this.onDragCanceled,
  });

  final _NestedScrollHandoffPosition position;
  final DragStartDetails startDetails;
  final VoidCallback onDragCanceled;

  Drag? _innerDrag;
  Drag? _outerDrag;
  bool _finished = false;

  void _onInnerDragCanceled() {
    _innerDrag = null;
  }

  void _onOuterDragCanceled() {
    _outerDrag = null;
  }

  void _notifyFinished() {
    if (_finished) return;
    _finished = true;
    onDragCanceled();
  }

  Drag _ensureInnerDrag() {
    if (_innerDrag != null) return _innerDrag!;
    _innerDrag = position._startInnerDrag(startDetails, _onInnerDragCanceled);
    return _innerDrag!;
  }

  bool _startOuterDrag(DragUpdateDetails details, double outerPrimaryDelta) {
    final outer = position._resolveOuterPosition();
    if (outer == null || !position._canOuterAcceptDrag(outer)) {
      return false;
    }
    if (_innerDrag != null || position._isHolding) {
      position._finishInnerDragSilently();
      _innerDrag = null;
    }
    final handoffStart = DragStartDetails(
      sourceTimeStamp: details.sourceTimeStamp ?? startDetails.sourceTimeStamp,
      globalPosition: details.globalPosition - Offset(0, outerPrimaryDelta),
      localPosition: details.localPosition - Offset(0, outerPrimaryDelta),
      kind: startDetails.kind,
    );
    _outerDrag = outer.drag(handoffStart, _onOuterDragCanceled);
    return _outerDrag != null;
  }

  @override
  void update(DragUpdateDetails details) {
    if (_finished) return;
    if (_outerDrag != null) {
      _outerDrag!.update(details);
      return;
    }

    final primaryDelta = details.primaryDelta ?? details.delta.dy;
    if (primaryDelta == 0.0) {
      _innerDrag?.update(details);
      return;
    }

    final available = position._availableRoomForPrimaryDelta(primaryDelta);
    final absDelta = primaryDelta.abs();

    // 情况 1：内层完全足以消费本次拖动增量。
    if (available >= absDelta - _NestedScrollHandoffPosition._edgeEpsilon) {
      _ensureInnerDrag().update(details);
      return;
    }

    // 情况 2：内层已位于对应方向边界（剩余空间为 0），零损耗直接移交外层原生拖动。
    if (available <= _NestedScrollHandoffPosition._edgeEpsilon) {
      if (_startOuterDrag(details, primaryDelta)) {
        _outerDrag!.update(details);
      } else {
        _ensureInnerDrag().update(details);
      }
      return;
    }

    // 情况 3：本帧刚好跨越内层边界，精确拆分位移——先滚至内层边线，剩余像素同帧交给外层。
    final innerPrimaryDelta = available * primaryDelta.sign;
    final outerPrimaryDelta = primaryDelta - innerPrimaryDelta;
    final outer = position._resolveOuterPosition();
    if (outer == null || !position._canOuterAcceptDrag(outer)) {
      _ensureInnerDrag().update(details);
      return;
    }

    final innerUpdate = DragUpdateDetails(
      sourceTimeStamp: details.sourceTimeStamp,
      delta: Offset(0, innerPrimaryDelta),
      primaryDelta: innerPrimaryDelta,
      globalPosition: details.globalPosition - Offset(0, outerPrimaryDelta),
      localPosition: details.localPosition - Offset(0, outerPrimaryDelta),
    );
    _ensureInnerDrag().update(innerUpdate);

    if (_startOuterDrag(details, outerPrimaryDelta)) {
      final outerUpdate = DragUpdateDetails(
        sourceTimeStamp: details.sourceTimeStamp,
        delta: Offset(0, outerPrimaryDelta),
        primaryDelta: outerPrimaryDelta,
        globalPosition: details.globalPosition,
        localPosition: details.localPosition,
      );
      _outerDrag!.update(outerUpdate);
    }
  }

  @override
  void end(DragEndDetails details) {
    if (_finished) return;
    final outerDrag = _outerDrag;
    final innerDrag = _innerDrag;
    _outerDrag = null;
    _innerDrag = null;
    if (outerDrag != null) {
      outerDrag.end(details);
    } else if (innerDrag != null) {
      innerDrag.end(details);
    } else if (position._isHolding) {
      position._finishInnerDragSilently();
    }
    _notifyFinished();
  }

  @override
  void cancel() {
    if (_finished) return;
    final outerDrag = _outerDrag;
    final innerDrag = _innerDrag;
    _outerDrag = null;
    _innerDrag = null;
    outerDrag?.cancel();
    innerDrag?.cancel();
    if (innerDrag == null && position._isHolding) {
      position._finishInnerDragSilently();
    }
    _notifyFinished();
  }

  /// 内层卡片在拖动中途被折叠卸载时，立即取消外层拖动避免外层滞留在 DragScrollActivity。
  void disposeFromPosition() {
    if (_finished) return;
    final outerDrag = _outerDrag;
    _outerDrag = null;
    _innerDrag = null;
    outerDrag?.cancel();
    _notifyFinished();
  }
}

/// 关闭内层越界拉伸光晕、并在触顶 / 触底时无缝移交原生拖动的通用垂直滚动区。
///
/// 用于工具卡片、终端、代码、Diff 与思考全文等受限高滚动容器；
/// 既可传 [child] 构建 [SingleChildScrollView]，也可传 [builder] 自定义 [ListView] 等任意可滚组件。
class NestedScrollArea extends StatefulWidget {
  const NestedScrollArea({
    required Widget this.child,
    this.controller,
    this.scrollKey,
    this.padding,
    this.reverse = false,
    this.scrollable = true,
    this.showScrollbar = false,
    this.scrollbarThumbColor,
    this.autoFollowTail = false,
    this.scrollTriggerKey,
    this.onScrollNotification,
    super.key,
  }) : builder = null;

  /// 自定义内部滚动组件（如 `ListView.builder` / `ListView.separated`），
  /// 回调提供已配置无缝移交的 [ScrollController] 与 [ScrollPhysics]。
  const NestedScrollArea.builder({
    required Widget Function(
      BuildContext context,
      ScrollController controller,
      ScrollPhysics physics,
    )
    this.builder,
    this.controller,
    this.reverse = false,
    this.scrollable = true,
    this.showScrollbar = false,
    this.scrollbarThumbColor,
    this.autoFollowTail = false,
    this.scrollTriggerKey,
    this.onScrollNotification,
    super.key,
  }) : child = null,
       scrollKey = null,
       padding = null;

  final Widget? child;
  final Widget Function(
    BuildContext context,
    ScrollController controller,
    ScrollPhysics physics,
  )?
  builder;

  /// 可选外部控制器（建议为 [NestedScrollHandoffController]）；未传时内部自建并管理释放。
  final ScrollController? controller;
  final Key? scrollKey;
  final EdgeInsetsGeometry? padding;
  final bool reverse;

  /// 为 false 时使用 [NeverScrollableScrollPhysics]（例如卡片收起退场动画期间）。
  final bool scrollable;
  final bool showScrollbar;
  final Color? scrollbarThumbColor;

  /// 是否在内容增长时自动贴底（用户手动滚动后暂停，滑回底部恢复）。
  final bool autoFollowTail;
  final Object? scrollTriggerKey;
  final bool Function(ScrollNotification notification)? onScrollNotification;

  @override
  State<NestedScrollArea> createState() => _NestedScrollAreaState();
}

class _NestedScrollAreaState extends State<NestedScrollArea> {
  NestedScrollHandoffController? _ownedController;
  bool _followTail = true;
  bool _scrollToEndScheduled = false;

  ScrollController get _effectiveController =>
      widget.controller ??
      (_ownedController ??= NestedScrollHandoffController());

  @override
  void initState() {
    super.initState();
    if (widget.autoFollowTail) {
      _scheduleScrollToEnd();
    }
  }

  @override
  void didUpdateWidget(covariant NestedScrollArea oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != null && _ownedController != null) {
      _ownedController!.dispose();
      _ownedController = null;
    }
    if (widget.autoFollowTail && !oldWidget.autoFollowTail) {
      _followTail = true;
      _scheduleScrollToEnd();
    } else if (widget.autoFollowTail &&
        _followTail &&
        widget.scrollTriggerKey != oldWidget.scrollTriggerKey) {
      _scheduleScrollToEnd();
    }
  }

  @override
  void dispose() {
    _ownedController?.dispose();
    super.dispose();
  }

  void _scheduleScrollToEnd() {
    if (!mounted || !widget.autoFollowTail || _scrollToEndScheduled) return;
    _scrollToEndScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToEndScheduled = false;
      if (!mounted || !widget.autoFollowTail || !_followTail) return;
      final controller = _effectiveController;
      if (!controller.hasClients) return;
      final pos = controller.position;
      if (!pos.hasContentDimensions) return;
      final target = widget.reverse ? pos.minScrollExtent : pos.maxScrollExtent;
      if ((target - pos.pixels).abs() > 0.5) {
        pos.jumpTo(target);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _handleNotification(ScrollNotification notification) {
    if (notification.depth == 0 && widget.autoFollowTail) {
      if (notification is UserScrollNotification &&
          notification.direction != ScrollDirection.idle) {
        _followTail = false;
      } else if (notification is ScrollEndNotification) {
        _followTail = widget.reverse
            ? notification.metrics.extentBefore <= 1
            : notification.metrics.extentAfter <= 1;
      }
    }
    return widget.onScrollNotification?.call(notification) ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final controller = _effectiveController;
    final ScrollPhysics physics = widget.scrollable
        ? const ClampingScrollPhysics()
        : const NeverScrollableScrollPhysics();

    Widget scrollableWidget = widget.builder != null
        ? widget.builder!(context, controller, physics)
        : SingleChildScrollView(
            key: widget.scrollKey,
            controller: controller,
            reverse: widget.reverse,
            primary: false,
            physics: physics,
            padding: widget.padding,
            child: widget.child,
          );

    if (widget.showScrollbar) {
      scrollableWidget = RawScrollbar(
        controller: controller,
        thumbColor: widget.scrollbarThumbColor,
        radius: const Radius.circular(3),
        thickness: 3,
        crossAxisMargin: 2,
        child: scrollableWidget,
      );
    }

    Widget result = ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(overscroll: false),
      child: scrollableWidget,
    );

    if (widget.autoFollowTail || widget.onScrollNotification != null) {
      result = NotificationListener<ScrollNotification>(
        onNotification: _handleNotification,
        child: result,
      );
    }
    return result;
  }
}
