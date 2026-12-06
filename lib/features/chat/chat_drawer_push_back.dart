import 'dart:math' as math;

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
/// - 输出：只改变绘制与命中变换，不参与布局，也不重建子树。
/// - 副作用：侧栏移动期间用 [Ticker] 逐帧标记重绘，进度连续数帧不变后自动停止。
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

/// 连接侧栏探针与推压表面，由页面持有并在 dispose 时释放。
class ChatDrawerPushBackController {
  ChatDrawerPushBackController() {
    _ticker = Ticker(_onTick, debugLabel: 'ChatDrawerPushBack');
  }

  late final Ticker _ticker;
  final _surfaces = <_RenderPushBackSurface>{};
  _RenderPushBackProbe? _probe;
  double _progress = 0;
  double _tickedProgress = 0;
  int _settledTicks = 0;
  bool _disposed = false;

  /// 最近一次绘制采用的侧栏展开进度（0 收起，1 完全展开）。
  @visibleForTesting
  double get progress => _progress;

  /// 侧栏可能开始移动时调用（触摸、程序化开关）。
  ///
  /// 侧栏收起且无探针时不会凭空移动：首帧移动会挂载探针并由探针唤醒，
  /// 这里直接返回，避免普通滚动也逐帧重绘正文。
  void wake() {
    if (_disposed || (_probe == null && _progress == 0)) return;
    _settledTicks = 0;
    if (!_ticker.isActive) _ticker.start();
  }

  void dispose() {
    _disposed = true;
    _ticker.dispose();
    _surfaces.clear();
    _probe = null;
  }

  void _onTick(Duration _) {
    // Ticker 在构建与布局之前回调：先标记重绘，进度留到本帧绘制时再读取。
    _markSurfaces();
    // _progress 是上一帧绘制时解析的值；手指按住不动或 fling 结束都会连续不变。
    // 停下后若侧栏再动，触摸或开关回调会重新唤醒。
    if ((_progress - _tickedProgress).abs() < _settleEpsilon) {
      _settledTicks += 1;
      if (_settledTicks >= _settleTicks) _ticker.stop();
    } else {
      _settledTicks = 0;
    }
    _tickedProgress = _progress;
  }

  void _markSurfaces() {
    for (final surface in _surfaces) {
      if (surface.attached) surface.markNeedsPaint();
    }
  }

  void _attachProbe(_RenderPushBackProbe probe) {
    _probe = probe;
    // 探针在侧栏离开收起态的那一帧挂载，当帧就要按侧栏位置绘制。
    _markSurfaces();
    wake();
  }

  void _detachProbe(_RenderPushBackProbe probe) {
    if (!identical(_probe, probe)) return;
    _probe = null;
    // 侧栏收回到底后探针随之卸载，必须再画一帧把卡片复原。
    _markSurfaces();
  }

  /// 在表面自身（未变换）的坐标系里测量侧栏露出的比例。
  double _resolve(RenderBox surface, TextDirection direction, Size stage) {
    final probe = _probe;
    if (probe == null || !probe.attached || !probe.hasSize) {
      return _progress = 0;
    }
    // 侧栏与正文是 Scaffold 的兄弟槽位，经公共祖先换算，
    // 路由转场或预测性返回施加在整页上的变换会相互抵消。
    final toSurface = probe.getTransformTo(surface);
    final left = MatrixUtils.transformPoint(toSurface, Offset.zero).dx;
    final right = MatrixUtils.transformPoint(
      toSurface,
      Offset(probe.size.width, 0),
    ).dx;
    final width = right - left;
    if (width <= 0) return _progress = 0;
    final visible = direction == TextDirection.ltr ? right : stage.width - left;
    return _progress = (visible / width).clamp(0.0, 1.0);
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
    super.key,
  });

  final ChatDrawerPushBackController controller;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPushBackProbe(controller);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderPushBackProbe).controller = controller;
  }
}

class _RenderPushBackProbe extends RenderProxyBox {
  _RenderPushBackProbe(this._controller);

  ChatDrawerPushBackController _controller;

  set controller(ChatDrawerPushBackController value) {
    if (identical(value, _controller)) return;
    if (attached) _controller._detachProbe(this);
    _controller = value;
    if (attached) _controller._attachProbe(this);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _controller._attachProbe(this);
  }

  @override
  void detach() {
    _controller._detachProbe(this);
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
      displayRadii: MediaQuery.maybeDisplayCornerRadiiOf(context),
      textDirection: Directionality.of(context),
      backdropColor: _isBody ? qy.scrim : null,
      cardColor: _isBody ? qy.bg : null,
      outlineColor: _isBody ? null : qy.line,
      // 逐帧只重新合成变换与裁剪，子树图层直接复用，不随动画重绘。
      child: RepaintBoundary(child: child),
    );
  }
}

class _PushBackSurface extends SingleChildRenderObjectWidget {
  const _PushBackSurface({
    required this.controller,
    required this.enabled,
    required this.stage,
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
    required this._displayRadii,
    required this._textDirection,
    required this._backdropColor,
    required this._cardColor,
    required this._outlineColor,
  });

  final _transformLayer = LayerHandle<TransformLayer>();
  final _clipLayer = LayerHandle<ClipRRectLayer>();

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
    markNeedsPaint();
  }

  Size _stage;
  set stage(Size value) {
    if (value == _stage) return;
    _stage = value;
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
    markNeedsPaint();
  }

  Color? _cardColor;
  set cardColor(Color? value) {
    if (value == _cardColor) return;
    _cardColor = value;
    markNeedsPaint();
  }

  Color? _outlineColor;
  set outlineColor(Color? value) {
    if (value == _outlineColor) return;
    _outlineColor = value;
    markNeedsPaint();
  }

  // 逐帧重绘只限于本层：变换、裁剪与几笔底色，不牵连父级。
  @override
  bool get isRepaintBoundary => true;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _controller._surfaces.add(this);
  }

  @override
  void detach() {
    _controller._surfaces.remove(this);
    super.detach();
  }

  @override
  void dispose() {
    _transformLayer.layer = null;
    _clipLayer.layer = null;
    super.dispose();
  }

  double _scaleAt(double t) => 1 - (1 - _pushBackScale) * t;

  /// 绕舞台中心缩放，再整体推向侧栏对侧，满进度时离屏幕边缘留 [_oppositeEdgeMargin]。
  Matrix4 _transformAt(double t) {
    final scale = _scaleAt(t);
    final maxShift = math.max(
      0.0,
      _stage.width * (1 - _pushBackScale) / 2 - _oppositeEdgeMargin,
    );
    final direction = _textDirection == TextDirection.ltr ? 1.0 : -1.0;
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

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    final t = _enabled
        ? _controller._resolve(this, _textDirection, _stage)
        : 0.0;
    _painted = t;
    if (child == null || t <= 0) {
      _transformLayer.layer = null;
      _clipLayer.layer = null;
      if (child != null) context.paintChild(child, offset);
      return;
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
