import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';

/// 会话侧栏推压：侧栏展开时，聊天页顶栏与阅读区随侧栏实际位置向后缩成圆角卡片、
/// 被推向侧栏对侧，卡片外圈再压暗一层；侧栏收起时沿同一进度复原。
///
/// - 输入：[ChatDrawerPushBackProbe] 包住侧栏内容，提供侧栏实时几何；
///   [ChatDrawerPushBackSurface] 包住顶栏与正文；[ChatDrawerPushBackScope] 包住
///   Scaffold，在触摸时唤醒逐帧刷新。
/// - 输出：只改变绘制与命中变换，不参与布局，也不重建子树；推压期间将表面冻结为
///   单张 GPU 纹理（[ui.Image]）进行缩放与圆角裁剪，避免逐帧缩放矢量 DisplayList
///   导致大量中文字形在 Impeller / Skia 字形图集中反复重光栅化。
/// - 副作用：侧栏移动期间用 [Ticker] 逐帧标记重绘，进度连续数帧不变后自动停止；
///   侧栏收起或释放表面时立即销毁纹理句柄。
///
/// Scaffold 内置侧栏不公开动画进度，拖动与 fling 只改变内部 Align 的宽度系数。
/// 这里在绘制阶段读取侧栏位置：此时本帧布局已完成，卡片与侧栏同帧移动、不落后一帧；
/// 进度只跟随侧栏，物理手感完全沿用侧栏自身的跟手与 fling。

/// 侧栏完全展开时卡片的缩放比例。
const double _pushBackScale = 0.9;

/// 卡片被推向侧栏对侧后，与屏幕边缘保留的呼吸距（与预测性返回缩略页一致）。
const double _oppositeEdgeMargin = 8;

/// 设备不提供物理屏幕圆角时，卡片圆角随进度增长到的半径（与侧栏右侧圆角一致）。
const double _fallbackCornerRadius = AppRadius.sheet;

/// 进度连续这么多帧不变即视为停稳，停止逐帧刷新。
const int _settleTicks = 3;
const double _settleEpsilon = 1e-4;

/// 抽屉挂载边：起始侧（会话侧栏，向右侧推压聊天页）或结束侧（工作台，向左侧推压聊天页）。
enum ChatDrawerPushBackSide { start, end }

/// 连接侧栏探针与推压表面，由页面持有并在 dispose 时释放。
class ChatDrawerPushBackController {
  ChatDrawerPushBackController() {
    _ticker = Ticker(_onTick, debugLabel: 'ChatDrawerPushBack');
  }

  late final Ticker _ticker;
  final _surfaces = <_RenderPushBackSurface>{};
  _RenderPushBackProbe? _startProbe;
  _RenderPushBackProbe? _endProbe;
  ChatDrawerPushBackSide _activeSide = ChatDrawerPushBackSide.start;
  double _progress = 0;
  double _tickedProgress = 0;
  int _settledTicks = 0;
  bool _settled = true;
  bool _disposed = false;
  int _snapshotCaptureCount = 0;
  int _livePaintCountDuringPushBack = 0;

  /// 最近一次绘制采用的侧栏展开进度（0 收起，1 完全展开）。
  @visibleForTesting
  double get progress => _progress;

  /// 当前驱动推压方向的抽屉边。
  @visibleForTesting
  ChatDrawerPushBackSide get activeSide => _activeSide;

  /// 累计触发的 GPU 纹理快照捕获次数（测试用于断言拖动期间不逐帧重复捕获）。
  @visibleForTesting
  int get debugSnapshotCaptureCount => _snapshotCaptureCount;

  /// 推压进行期间（progress > 0）回退到实时绘制子树的帧数。
  @visibleForTesting
  int get debugLivePaintCountDuringPushBack => _livePaintCountDuringPushBack;

  /// 当前是否仍有推压表面持有快照纹理（侧栏完全收起后应为 false）。
  @visibleForTesting
  bool get debugHasActiveSnapshot =>
      _surfaces.any((surface) => surface._snapshot != null);

  /// 重置测试统计计数。
  @visibleForTesting
  void debugResetMetrics() {
    _snapshotCaptureCount = 0;
    _livePaintCountDuringPushBack = 0;
  }

  bool get _isSettled => _settled;

  /// 侧栏可能开始移动时调用（触摸、程序化开关）。
  ///
  /// 侧栏收起且无探针时不会凭空移动：首帧移动会挂载探针并由探针唤醒，
  /// 这里直接返回，避免普通滚动也逐帧重绘正文。
  void wake() {
    if (_disposed ||
        (_startProbe == null && _endProbe == null && _progress == 0)) {
      return;
    }
    _settledTicks = 0;
    _settled = false;
    if (!_ticker.isActive) _ticker.start();
  }

  /// 会话切换或内容整页替换时失效已有快照，避免收起侧栏时闪回旧画面。
  void invalidateSnapshots() {
    if (_disposed) return;
    for (final surface in _surfaces) {
      surface._invalidateForContentReplacement();
    }
  }

  void dispose() {
    _disposed = true;
    _ticker.dispose();
    _surfaces.clear();
    _startProbe = null;
    _endProbe = null;
  }

  void _onTick(Duration _) {
    // Ticker 在构建与布局之前回调：先标记重绘，进度留到本帧绘制时再读取。
    _markSurfaces();
    // _progress 是上一帧绘制时解析的值；手指按住不动或 fling 结束都会连续不变。
    // 停下后若侧栏再动，触摸或开关回调会重新唤醒。
    if ((_progress - _tickedProgress).abs() < _settleEpsilon) {
      _settledTicks += 1;
      if (_settledTicks >= _settleTicks) {
        _ticker.stop();
        _settled = true;
      }
    } else {
      _settledTicks = 0;
      _settled = false;
    }
    _tickedProgress = _progress;
  }

  void _markSurfaces() {
    for (final surface in _surfaces) {
      if (surface.attached) surface.markNeedsPaint();
    }
  }

  void _attachProbe(_RenderPushBackProbe probe) {
    switch (probe.side) {
      case ChatDrawerPushBackSide.start:
        _startProbe = probe;
      case ChatDrawerPushBackSide.end:
        _endProbe = probe;
    }
    // 探针在侧栏离开收起态的那一帧挂载，当帧就要按侧栏位置绘制。
    _markSurfaces();
    wake();
  }

  void _detachProbe(_RenderPushBackProbe probe) {
    var removed = false;
    if (identical(_startProbe, probe)) {
      _startProbe = null;
      removed = true;
    }
    if (identical(_endProbe, probe)) {
      _endProbe = null;
      removed = true;
    }
    if (!removed) return;
    // 侧栏收回到底后探针随之卸载，必须再画一帧把卡片复原并释放快照纹理。
    _markSurfaces();
  }

  double _measureProbe(
    _RenderPushBackProbe? probe,
    RenderBox surface,
    TextDirection direction,
    Size stage,
  ) {
    if (probe == null || !probe.attached || !probe.hasSize) return 0;
    // 侧栏与正文是公共舞台的兄弟槽位，经公共祖先换算，
    // 路由转场或预测性返回施加在整页上的变换会相互抵消。
    final toSurface = probe.getTransformTo(surface);
    final left = MatrixUtils.transformPoint(toSurface, Offset.zero).dx;
    final right = MatrixUtils.transformPoint(
      toSurface,
      Offset(probe.size.width, 0),
    ).dx;
    final width = right - left;
    if (width <= 0) return 0;
    final fromLeftEdge =
        (probe.side == ChatDrawerPushBackSide.start) ==
        (direction == TextDirection.ltr);
    final visible = fromLeftEdge ? right : stage.width - left;
    return (visible / width).clamp(0.0, 1.0);
  }

  /// 在表面自身（未变换）的坐标系里测量侧栏露出的比例。
  double _resolve(RenderBox surface, TextDirection direction, Size stage) {
    final startT = _measureProbe(_startProbe, surface, direction, stage);
    final endT = _measureProbe(_endProbe, surface, direction, stage);
    if (endT > startT) {
      _activeSide = ChatDrawerPushBackSide.end;
      return _progress = endT;
    }
    if (startT > 0) {
      _activeSide = ChatDrawerPushBackSide.start;
    }
    return _progress = startT;
  }
}

/// 包住 Scaffold：任意触摸都可能拖动侧栏或其遮罩，借此唤醒逐帧刷新。
class ChatDrawerPushBackScope extends StatelessWidget {
  const ChatDrawerPushBackScope({
    required this.controller,
    required this.child,
    super.key,
  });

  final ChatDrawerPushBackController controller;
  final Widget child;

  void _wake(PointerEvent _) => controller.wake();

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: _wake,
    onPointerMove: _wake,
    onPointerUp: _wake,
    onPointerCancel: _wake,
    child: child,
  );
}

/// 包住侧栏内容；只在侧栏可见期间挂载，提供侧栏实时几何。
class ChatDrawerPushBackProbe extends SingleChildRenderObjectWidget {
  const ChatDrawerPushBackProbe({
    required this.controller,
    required super.child,
    this.side = ChatDrawerPushBackSide.start,
    this.active = true,
    super.key,
  });

  final ChatDrawerPushBackController controller;
  final ChatDrawerPushBackSide side;

  /// 为 false 时保持节点拓扑不变（不触发子树 reparent），仅暂停向推压控制器上报几何。
  final bool active;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPushBackProbe(controller, side, active);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderPushBackProbe)
      ..controller = controller
      ..side = side
      ..active = active;
  }
}

class _RenderPushBackProbe extends RenderProxyBox {
  _RenderPushBackProbe(this._controller, this._side, this._active);

  ChatDrawerPushBackController _controller;
  ChatDrawerPushBackSide _side;
  bool _active;

  ChatDrawerPushBackSide get side => _side;

  set side(ChatDrawerPushBackSide value) {
    if (value == _side) return;
    if (attached && _active) _controller._detachProbe(this);
    _side = value;
    if (attached && _active) _controller._attachProbe(this);
  }

  set controller(ChatDrawerPushBackController value) {
    if (identical(value, _controller)) return;
    if (attached && _active) _controller._detachProbe(this);
    _controller = value;
    if (attached && _active) _controller._attachProbe(this);
  }

  set active(bool value) {
    if (value == _active) return;
    if (attached && _active) _controller._detachProbe(this);
    _active = value;
    if (attached && _active) _controller._attachProbe(this);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    if (_active) _controller._attachProbe(this);
  }

  @override
  void detach() {
    if (_active) _controller._detachProbe(this);
    super.detach();
  }
}

/// 随侧栏进度向后缩放的页面表面。
///
/// 正文用 [ChatDrawerPushBackSurface.body]：先铺卡片外圈压暗层，再铺卡片底色；
/// 顶栏用 [ChatDrawerPushBackSurface.topBar]：最后绘制，负责卡片 1dp 描边。
/// 两者共用同一舞台（屏幕尺寸）与变换，原点都在 Scaffold 左上角。
class ChatDrawerPushBackSurface extends StatelessWidget {
  const ChatDrawerPushBackSurface.body({
    required this.controller,
    required this.child,
    super.key,
  }) : _isBody = true;

  const ChatDrawerPushBackSurface.topBar({
    required this.controller,
    required this.child,
    super.key,
  }) : _isBody = false;

  final ChatDrawerPushBackController controller;
  final Widget child;
  final bool _isBody;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return _PushBackSurface(
      controller: controller,
      enabled: !AppMotion.reduce(context),
      stage: MediaQuery.sizeOf(context),
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      displayRadii: MediaQuery.maybeDisplayCornerRadiiOf(context),
      textDirection: Directionality.of(context),
      backdropColor: _isBody ? qy.scrim : null,
      cardColor: _isBody ? qy.bg : null,
      outlineColor: _isBody ? null : qy.line,
      // 独立重绘边界：空闲时隔离常规重绘，推压启动时直接复用其已绘 OffsetLayer
      // 零重绘捕获 GPU 纹理快照。
      child: _PushBackSnapshotChild(child: child),
    );
  }
}

class _PushBackSnapshotChild extends SingleChildRenderObjectWidget {
  const _PushBackSnapshotChild({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPushBackSnapshotChild();
}

/// 作为推压表面直接子节点的重绘边界，追踪自身在快照遮盖期间是否变脏。
class _RenderPushBackSnapshotChild extends RenderRepaintBoundary {
  /// 快照替代绘制期间子图层未挂到主场景，记录其间是否有脏标记以便恢复时避免抓旧图。
  bool dirtyWhileDetached = false;
  VoidCallback? onNeedsPaint;

  @override
  void markNeedsPaint() {
    super.markNeedsPaint();
    final currentLayer = layer;
    if (currentLayer == null || !currentLayer.attached) {
      dirtyWhileDetached = true;
    }
    onNeedsPaint?.call();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    dirtyWhileDetached = false;
    super.paint(context, offset);
  }
}

class _PushBackSurface extends SingleChildRenderObjectWidget {
  const _PushBackSurface({
    required this.controller,
    required this.enabled,
    required this.stage,
    required this.devicePixelRatio,
    required this.displayRadii,
    required this.textDirection,
    required this.backdropColor,
    required this.cardColor,
    required this.outlineColor,
    required super.child,
  });

  final ChatDrawerPushBackController controller;
  final bool enabled;
  final Size stage;
  final double devicePixelRatio;
  final BorderRadius? displayRadii;
  final TextDirection textDirection;
  final Color? backdropColor;
  final Color? cardColor;
  final Color? outlineColor;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPushBackSurface(
        controller: controller,
        enabled: enabled,
        stage: stage,
        devicePixelRatio: devicePixelRatio,
        displayRadii: displayRadii,
        textDirection: textDirection,
        backdropColor: backdropColor,
        cardColor: cardColor,
        outlineColor: outlineColor,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderPushBackSurface renderObject,
  ) {
    renderObject
      ..controller = controller
      ..enabled = enabled
      ..stage = stage
      ..devicePixelRatio = devicePixelRatio
      ..displayRadii = displayRadii
      ..textDirection = textDirection
      ..backdropColor = backdropColor
      ..cardColor = cardColor
      ..outlineColor = outlineColor;
  }
}

class _RenderPushBackSurface extends RenderProxyBox {
  _RenderPushBackSurface({
    required this._controller,
    required this._enabled,
    required this._stage,
    required this._devicePixelRatio,
    required this._displayRadii,
    required this._textDirection,
    required this._backdropColor,
    required this._cardColor,
    required this._outlineColor,
  });

  final _transformLayer = LayerHandle<TransformLayer>();
  final _clipLayer = LayerHandle<ClipRRectLayer>();

  ui.Image? _snapshot;
  Size? _snapshotSourceSize;
  Size? _snapshotLogicalSize;
  bool _snapshotBlocked = false;

  /// 在侧栏停稳态发生主题切换或子树更新时，暂缓重新快照直到侧栏进度真正变化，
  /// 让停稳时的深浅主题过渡与内容更新可实时可见，再次滑动时再一键冻结。
  double? _deferSnapshotAtProgress;

  /// 最近一次绘制采用的进度；命中测试与坐标换算必须与屏幕上的画面一致。
  double _painted = 0;

  ChatDrawerPushBackController _controller;
  set controller(ChatDrawerPushBackController value) {
    if (identical(value, _controller)) return;
    if (attached) _controller._surfaces.remove(this);
    _controller = value;
    if (attached) _controller._surfaces.add(this);
    markNeedsPaint();
  }

  bool _enabled;
  set enabled(bool value) {
    if (value == _enabled) return;
    _enabled = value;
    if (!value) _clearSnapshot();
    markNeedsPaint();
  }

  Size _stage;
  set stage(Size value) {
    if (value == _stage) return;
    _stage = value;
    _clearSnapshot();
    markNeedsPaint();
  }

  double _devicePixelRatio;
  set devicePixelRatio(double value) {
    if (value == _devicePixelRatio) return;
    _devicePixelRatio = value;
    _clearSnapshot();
    markNeedsPaint();
  }

  BorderRadius? _displayRadii;
  set displayRadii(BorderRadius? value) {
    if (value == _displayRadii) return;
    _displayRadii = value;
    markNeedsPaint();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsPaint();
  }

  Color? _backdropColor;
  set backdropColor(Color? value) {
    if (value == _backdropColor) return;
    _backdropColor = value;
    _onAppearanceChanged();
    markNeedsPaint();
  }

  Color? _cardColor;
  set cardColor(Color? value) {
    if (value == _cardColor) return;
    _cardColor = value;
    _onAppearanceChanged();
    markNeedsPaint();
  }

  Color? _outlineColor;
  set outlineColor(Color? value) {
    if (value == _outlineColor) return;
    _outlineColor = value;
    _onAppearanceChanged();
    markNeedsPaint();
  }

  // 逐帧重绘只限于本层：变换、裁剪与单张纹理/底色，不牵连父级。
  @override
  bool get isRepaintBoundary => true;

  // 顶栏表面自身高度仅覆盖 AppBar，但需要沿整屏舞台绘制卡片 1dp 描边，
  // 扩大 paintBounds 防止引擎按局部高度裁切卡片下缘描边。
  @override
  Rect get paintBounds => _outlineColor == null && _backdropColor == null
      ? super.paintBounds
      : super.paintBounds.expandToInclude(Offset.zero & _stage);

  void _bindSnapshotChild(RenderBox? target, bool attachCallback) {
    if (target is _RenderPushBackSnapshotChild) {
      target.onNeedsPaint = attachCallback ? _onSnapshotChildNeedsPaint : null;
    }
  }

  @override
  set child(RenderBox? value) {
    if (identical(child, value)) return;
    _bindSnapshotChild(child, false);
    _clearSnapshot();
    super.child = value;
    if (attached) _bindSnapshotChild(value, true);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _controller._surfaces.add(this);
    _bindSnapshotChild(child, true);
  }

  @override
  void detach() {
    _bindSnapshotChild(child, false);
    _controller._surfaces.remove(this);
    _clearSnapshot();
    super.detach();
  }

  @override
  void dispose() {
    _bindSnapshotChild(child, false);
    _clearSnapshot();
    _transformLayer.layer = null;
    _clipLayer.layer = null;
    super.dispose();
  }

  @override
  void performLayout() {
    super.performLayout();
    final childSize = child?.size;
    if (_snapshot != null && childSize != _snapshotLogicalSize) {
      _clearSnapshot();
    }
  }

  void _clearSnapshot() {
    _snapshot?.dispose();
    _snapshot = null;
    _snapshotSourceSize = null;
    _snapshotLogicalSize = null;
    _snapshotBlocked = false;
  }

  void _onAppearanceChanged() {
    if (_painted > 0) {
      _clearSnapshot();
      // 停稳态切换主题时保持实时绘制直到侧栏再次移动；若在移动中途持续变色
      // （例如刚切深色模式立刻收起侧栏），直接退回实时绘制至收起，避免逐帧反复抓快照。
      _deferSnapshotAtProgress = _controller._isSettled ? _painted : -1;
    }
  }

  void _onSnapshotChildNeedsPaint() {
    // 滑动过程中不因光标闪烁或后台流式增量打断快照；仅在侧栏停稳打开时切回实时显示。
    if (_painted > 0 && _controller._isSettled && _snapshot != null) {
      _clearSnapshot();
      _deferSnapshotAtProgress = _painted;
      markNeedsPaint();
    }
  }

  void _invalidateForContentReplacement() {
    _clearSnapshot();
    // 点击侧栏会话项本身会触发 Listener.onPointerUp -> wake() 将 _isSettled 临时置 false；
    // 不可因此锁死 _deferSnapshotAtProgress = -1，否则收起全程都会回退 _paintLive()
    // 逐帧重光栅化中文字形。改为清空延缓标记 + 标记 dirtyWhileDetached，先在侧栏静息首帧
    // 实时绘制一次新会话，随后收起时立即冻结单张新纹理零重绘滑回。
    _deferSnapshotAtProgress = null;
    // 强制先走一帧实时绘制更新子图层内容，避免在子树完成新内容绘制前抓回旧画面；
    // 必须同步标脏该重绘边界：若内部子树自带 RepaintBoundary（如滚动视口），
    // 未标脏时 paintChild 会跳过 currentChild.paint()，导致 dirtyWhileDetached 永不清零、
    // 收起全程跳过纹理快照并回退到逐帧缩放矢量字形。
    final currentChild = child;
    if (currentChild is _RenderPushBackSnapshotChild) {
      currentChild.dirtyWhileDetached = true;
      currentChild.markNeedsPaint();
    }
    if (attached && _painted > 0) {
      markNeedsPaint();
    }
  }

  double _scaleAt(double t) => 1 - (1 - _pushBackScale) * t;

  /// 绕舞台中心缩放，再整体推向侧栏对侧，满进度时离屏幕边缘留 [_oppositeEdgeMargin]。
  Matrix4 _transformAt(double t) {
    final scale = _scaleAt(t);
    final maxShift = math.max(
      0.0,
      _stage.width * (1 - _pushBackScale) / 2 - _oppositeEdgeMargin,
    );
    final baseDirection = _textDirection == TextDirection.ltr ? 1.0 : -1.0;
    final direction = _controller._activeSide == ChatDrawerPushBackSide.start
        ? baseDirection
        : -baseDirection;
    final center = _stage.center(Offset.zero);
    return Matrix4.translationValues(
        center.dx + direction * maxShift * t,
        center.dy,
        0,
      )
      ..scaleByDouble(scale, scale, 1, 1)
      ..translateByDouble(-center.dx, -center.dy, 0, 1);
  }

  /// 有物理屏幕圆角时全程沿用，起步露出的四角恰被屏幕圆角遮住；
  /// 否则圆角随进度从直角长到侧栏圆角。
  BorderRadius _radiusAt(double t) {
    final display = _displayRadii;
    if (display != null && display != BorderRadius.zero) return display;
    return BorderRadius.circular(_fallbackCornerRadius * t);
  }

  /// 直接从子重绘边界已就绪的 [OffsetLayer] 捕获原生分辨率纹理，
  /// 不触发子树重绘，且按 1.0x 原生 DPR 复用现有字形图集。
  bool _ensureSnapshot(RenderBox child) {
    if (_snapshot != null) return true;
    if (_snapshotBlocked || _devicePixelRatio <= 0 || !child.hasSize) {
      return false;
    }
    final logicalSize = child.size;
    if (logicalSize.isEmpty) return false;
    final pixelWidth = (logicalSize.width * _devicePixelRatio).ceil();
    final pixelHeight = (logicalSize.height * _devicePixelRatio).ceil();
    if (pixelWidth <= 0 || pixelHeight <= 0) return false;
    if (child is! _RenderPushBackSnapshotChild) return false;
    if (child.dirtyWhileDetached) return false;
    final childLayer = child.layer;
    if (childLayer is! OffsetLayer) return false;
    if (!childLayer.supportsRasterization()) {
      _snapshotBlocked = true;
      return false;
    }
    _snapshot = childLayer.toImageSync(
      Offset.zero & logicalSize,
      pixelRatio: _devicePixelRatio,
    );
    _snapshotSourceSize = logicalSize * _devicePixelRatio;
    _snapshotLogicalSize = logicalSize;
    _controller._snapshotCaptureCount += 1;
    return true;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    final t = _enabled
        ? _controller._resolve(this, _textDirection, _stage)
        : 0.0;
    _painted = t;
    if (child == null || t <= 0) {
      _clearSnapshot();
      _deferSnapshotAtProgress = null;
      _transformLayer.layer = null;
      _clipLayer.layer = null;
      if (child != null) context.paintChild(child, offset);
      return;
    }

    final deferAt = _deferSnapshotAtProgress;
    if (deferAt != null &&
        deferAt >= 0 &&
        (t - deferAt).abs() > _settleEpsilon) {
      _deferSnapshotAtProgress = null;
    }

    final backdrop = _backdropColor;
    if (backdrop != null) {
      // 外圈压暗与侧栏遮罩叠加后比卡片更深，形成前后层次。
      context.canvas.drawRect(
        offset & _stage,
        Paint()..color = backdrop.withValues(alpha: backdrop.a * t),
      );
    }

    final stageRect = Offset.zero & _stage;
    final card = _radiusAt(t).toRRect(stageRect);
    final scale = _scaleAt(t);

    if (_deferSnapshotAtProgress == null && _ensureSnapshot(child)) {
      _paintSnapshot(context, offset, t, stageRect, card, scale);
      return;
    }

    _paintLive(context, offset, child, t, stageRect, card, scale);
  }

  void _paintSnapshot(
    PaintingContext context,
    Offset offset,
    double t,
    Rect stageRect,
    RRect card,
    double scale,
  ) {
    // 走纹理快速路径时释放旧的合成变换/裁剪层句柄，单次 Canvas 指令即可完成绘制。
    _transformLayer.layer = null;
    _clipLayer.layer = null;

    final canvas = context.canvas;
    canvas.save();
    if (offset != Offset.zero) {
      canvas.translate(offset.dx, offset.dy);
    }
    canvas.transform(_transformAt(t).storage);
    canvas.save();
    canvas.clipRRect(card);
    final fill = _cardColor;
    if (fill != null) {
      canvas.drawRect(stageRect, Paint()..color = fill);
    }
    canvas.drawImageRect(
      _snapshot!,
      Offset.zero & _snapshotSourceSize!,
      Offset.zero & _snapshotLogicalSize!,
      // 0.9x–1.0x 轻量缩放使用双线性采样，既保持文字锐度又免去首帧 mipmap 生成开销。
      Paint()..filterQuality = FilterQuality.low,
    );
    canvas.restore();
    final outline = _outlineColor;
    if (outline != null) {
      final width = 1 / scale;
      canvas.drawRRect(
        card.deflate(width / 2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..color = outline.withValues(alpha: outline.a * 0.85 * t),
      );
    }
    canvas.restore();
  }

  void _paintLive(
    PaintingContext context,
    Offset offset,
    RenderBox child,
    double t,
    Rect stageRect,
    RRect card,
    double scale,
  ) {
    _controller._livePaintCountDuringPushBack += 1;
    _transformLayer.layer = context.pushTransform(
      needsCompositing,
      offset,
      _transformAt(t),
      (context, offset) {
        _clipLayer.layer = context.pushClipRRect(
          needsCompositing,
          offset,
          stageRect,
          card,
          (context, offset) {
            final fill = _cardColor;
            if (fill != null) {
              // 正文本身透明、依赖页面底色；缩小后要自带画布色才能成为卡片。
              context.canvas.drawRect(offset & _stage, Paint()..color = fill);
            }
            context.paintChild(child, offset);
            final outline = _outlineColor;
            if (outline != null) {
              // 描边画在缩放之前，线宽按比例补偿，屏幕上始终约 1dp。
              final width = 1 / scale;
              context.canvas.drawRRect(
                card.shift(offset).deflate(width / 2),
                Paint()
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = width
                  ..color = outline.withValues(alpha: outline.a * 0.85 * t),
              );
            }
          },
          oldLayer: _clipLayer.layer,
        );
      },
      oldLayer: _transformLayer.layer,
    );
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (_painted <= 0) {
      return super.hitTestChildren(result, position: position);
    }
    return result.addWithPaintTransform(
      transform: _transformAt(_painted),
      position: position,
      hitTest: (result, position) =>
          super.hitTestChildren(result, position: position),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (_painted > 0) transform.multiply(_transformAt(_painted));
  }
}
