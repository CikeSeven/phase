import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';

/// 丝线节点（结）形态。
enum QiaoyueKnotKind {
  /// 无节点，仅延续左侧丝线（正文段落等）。
  none,

  /// 助手轮次起笔结（进行中 / 已完成，10dp 实心茜圆）。
  startAccent,

  /// 助手轮次起笔结（失败 / 停止，10dp 实心丝线圆）。
  startMuted,

  /// 已完成思考 / 区块抬头（8dp 空心丝线圆）。
  thinkingDone,

  /// 钉住态思考（8dp 空心茜圆，无呼吸晕）。
  thinkingPinned,

  /// 进行中思考 / 区块旁白流式（10dp 空心茜圆 + 呼吸晕）。
  thinkingLive,

  /// 已完成工具 / 针脚行（8dp 旋转 45° 实心丝线菱形）。
  toolDone,

  /// 活跃轮中已完成工具（8dp 旋转 45° 实心茜菱形）。
  toolDoneActive,

  /// 已拒绝 / 已取消工具（8dp 旋转 45° 空心丝线菱形）。
  toolMuted,

  /// 运行中工具 / 查阅聚合（12dp 旋转 45° 实心茜菱形 + 呼吸晕）。
  toolRunning,

  /// 等待确认工具（14dp 茜色粗环 + 呼吸晕）。
  toolConfirming,

  /// 执行失败工具（14dp 赭色圆 + 内绘 ×）。
  toolFailed,

  /// 重试卡片（12dp 虚线圆结）。
  retryDashed,

  /// 已完成生成式 UI（8dp 实心丝线圆角方结，r=2）。
  uiDone,

  /// 构建中生成式 UI（10dp 实心茜色圆角方结 + 呼吸晕，r=2）。
  uiStreaming,

  /// 界面内工具动作待确认（14dp 茜色粗环 + 呼吸晕）。
  uiConfirming,

  /// 已被新版取代的旧版 UI（8dp 空心丝线圆角方结，r=2）。
  uiSuperseded,

  /// 轮次结尾操作栏（8dp 实心丝线圆）。
  endDone,
}

/// 丝线段落颜色与线型。
enum QiaoyueLineTone { none, thread, accent, dashed }

/// 单个节点在任意时刻的连续几何快照，用于原位变形插值（如 `ring → run → done`）。
class _KnotVisual {
  const _KnotVisual({
    required this.size,
    required this.radius,
    required this.angle,
    required this.fill,
    required this.stroke,
    required this.strokeWidth,
    required this.haloStrength,
    required this.crossOpacity,
    required this.dashedOpacity,
    required this.visible,
  });

  final double size;
  final double radius;
  final double angle;
  final Color fill;
  final Color stroke;
  final double strokeWidth;
  final double haloStrength;
  final double crossOpacity;
  final double dashedOpacity;
  final bool visible;

  static _KnotVisual fromKind(QiaoyueKnotKind kind, QiaoyueColors qy) =>
      switch (kind) {
        QiaoyueKnotKind.none => _KnotVisual(
          size: 0,
          radius: 0,
          angle: 0,
          fill: Colors.transparent,
          stroke: Colors.transparent,
          strokeWidth: 0,
          haloStrength: 0,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: false,
        ),
        QiaoyueKnotKind.startAccent => _KnotVisual(
          size: 10,
          radius: 5,
          angle: 0,
          fill: qy.accent,
          stroke: Colors.transparent,
          strokeWidth: 0,
          haloStrength: 0,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: true,
        ),
        QiaoyueKnotKind.startMuted => _KnotVisual(
          size: 10,
          radius: 5,
          angle: 0,
          fill: qy.thread,
          stroke: Colors.transparent,
          strokeWidth: 0,
          haloStrength: 0,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: true,
        ),
        QiaoyueKnotKind.endDone => _KnotVisual(
          size: 8,
          radius: 4,
          angle: 0,
          fill: qy.thread,
          stroke: Colors.transparent,
          strokeWidth: 0,
          haloStrength: 0,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: true,
        ),
        QiaoyueKnotKind.thinkingDone => _KnotVisual(
          size: 8,
          radius: 4,
          angle: 0,
          fill: qy.bg,
          stroke: qy.thread,
          strokeWidth: 2,
          haloStrength: 0,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: true,
        ),
        QiaoyueKnotKind.thinkingPinned => _KnotVisual(
          size: 8,
          radius: 4,
          angle: 0,
          fill: qy.bg,
          stroke: qy.accent,
          strokeWidth: 2,
          haloStrength: 0,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: true,
        ),
        QiaoyueKnotKind.thinkingLive => _KnotVisual(
          size: 10,
          radius: 5,
          angle: 0,
          fill: qy.bg,
          stroke: qy.accent,
          strokeWidth: 2,
          haloStrength: 1,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: true,
        ),
        QiaoyueKnotKind.toolDone => _KnotVisual(
          size: 8,
          radius: 2,
          angle: math.pi / 4,
          fill: qy.thread,
          stroke: Colors.transparent,
          strokeWidth: 0,
          haloStrength: 0,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: true,
        ),
        QiaoyueKnotKind.toolDoneActive => _KnotVisual(
          size: 8,
          radius: 2,
          angle: math.pi / 4,
          fill: qy.accent,
          stroke: Colors.transparent,
          strokeWidth: 0,
          haloStrength: 0,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: true,
        ),
        QiaoyueKnotKind.toolMuted => _KnotVisual(
          size: 8,
          radius: 2,
          angle: math.pi / 4,
          fill: qy.bg,
          stroke: qy.thread,
          strokeWidth: 2,
          haloStrength: 0,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: true,
        ),
        QiaoyueKnotKind.toolRunning => _KnotVisual(
          size: 12,
          radius: 3,
          angle: math.pi / 4,
          fill: qy.accent,
          stroke: Colors.transparent,
          strokeWidth: 0,
          haloStrength: 1,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: true,
        ),
        QiaoyueKnotKind.toolConfirming => _KnotVisual(
          size: 14,
          radius: 7,
          angle: 0,
          fill: qy.bg,
          stroke: qy.accent,
          strokeWidth: 3,
          haloStrength: 1,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: true,
        ),
        QiaoyueKnotKind.toolFailed => _KnotVisual(
          size: 14,
          radius: 7,
          angle: 0,
          fill: qy.bg,
          stroke: qy.err,
          strokeWidth: 1.5,
          haloStrength: 0,
          crossOpacity: 1,
          dashedOpacity: 0,
          visible: true,
        ),
        QiaoyueKnotKind.retryDashed => _KnotVisual(
          size: 12,
          radius: 6,
          angle: 0,
          fill: qy.bg,
          stroke: qy.knotDash,
          strokeWidth: 1.6,
          haloStrength: 0,
          crossOpacity: 0,
          dashedOpacity: 1,
          visible: true,
        ),
        QiaoyueKnotKind.uiDone => _KnotVisual(
          size: 8,
          radius: 2,
          angle: 0,
          fill: qy.thread,
          stroke: Colors.transparent,
          strokeWidth: 0,
          haloStrength: 0,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: true,
        ),
        QiaoyueKnotKind.uiStreaming => _KnotVisual(
          size: 10,
          radius: 2,
          angle: 0,
          fill: qy.accent,
          stroke: Colors.transparent,
          strokeWidth: 0,
          haloStrength: 1,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: true,
        ),
        QiaoyueKnotKind.uiConfirming => _KnotVisual(
          size: 14,
          radius: 7,
          angle: 0,
          fill: qy.bg,
          stroke: qy.accent,
          strokeWidth: 3,
          haloStrength: 1,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: true,
        ),
        QiaoyueKnotKind.uiSuperseded => _KnotVisual(
          size: 8,
          radius: 2,
          angle: 0,
          fill: qy.bg,
          stroke: qy.thread,
          strokeWidth: 2,
          haloStrength: 0,
          crossOpacity: 0,
          dashedOpacity: 0,
          visible: true,
        ),
      };

  static _KnotVisual lerp(
    _KnotVisual a,
    _KnotVisual b,
    double geomT,
    double colorT,
  ) {
    if (!a.visible) return b;
    if (!b.visible) return a;
    final clampedColor = colorT.clamp(0.0, 1.0);
    return _KnotVisual(
      size: math.max(0, a.size + (b.size - a.size) * geomT),
      radius: math.max(0, a.radius + (b.radius - a.radius) * geomT),
      angle: a.angle + (b.angle - a.angle) * geomT,
      fill: Color.lerp(a.fill, b.fill, clampedColor) ?? b.fill,
      stroke: Color.lerp(a.stroke, b.stroke, clampedColor) ?? b.stroke,
      strokeWidth: math.max(
        0,
        a.strokeWidth + (b.strokeWidth - a.strokeWidth) * clampedColor,
      ),
      haloStrength:
          (a.haloStrength + (b.haloStrength - a.haloStrength) * clampedColor)
              .clamp(0.0, 1.0),
      crossOpacity:
          (a.crossOpacity + (b.crossOpacity - a.crossOpacity) * clampedColor)
              .clamp(0.0, 1.0),
      dashedOpacity:
          (a.dashedOpacity + (b.dashedOpacity - a.dashedOpacity) * clampedColor)
              .clamp(0.0, 1.0),
      visible: true,
    );
  }
}

/// 巧月左侧丝线轨道行包装（对标相月消息编排交互原型 `.rw` / `.ri` / `.rt` / `.rb` / `.k` / `.k2`）。
///
/// 输入：上下丝线色调、主结形态与纵坐标、是否叠放双菱形结（[stacked]）及入场动效开关。
/// 输出：左侧垂直丝线与结 + 右侧业务内容；丝线纯视觉装饰，自动包裹 `ExcludeSemantics`。
/// 副作用：管理入场（行高 `340ms` 临界生长 + 内容 `380ms` 标准抬升 + 线 `190ms` 缓出 + 结 `420ms` 回弹）、
/// 原位形态变形（`320ms` 标准弹簧）、双叠结弹出（`420ms` 回弹）、呼吸光晕（`1.5s`）与失败轻抖（`360ms`）。
class QiaoyueThreadRow extends StatefulWidget {
  const QiaoyueThreadRow({
    required this.child,
    super.key,
    this.topLine = QiaoyueLineTone.none,
    this.bottomLine = QiaoyueLineTone.none,
    this.knot = QiaoyueKnotKind.none,
    this.knotY = 18,
    this.railWidth = AppSpacing.turnRail,
    this.centerX = AppSpacing.turnRailCenterX,
    this.contentStart,
    this.stacked = false,
    this.accentStacked = false,
    this.hideKnot = false,
    this.animateEntrance = false,
    this.growHeightOnEntrance = true,
    this.slideContentOnEntrance = true,
    this.staggerDelay = Duration.zero,
  });

  final Widget child;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone bottomLine;
  final QiaoyueKnotKind knot;
  final double knotY;

  /// 丝线轨道保留宽度（默认 26dp，正文距左缘 26dp）。
  final double railWidth;

  /// 丝线与节点圆心的水平坐标（默认 12dp，留足 11dp 呼吸光晕余量不裁切）。
  final double centerX;

  /// 内容起始水平偏移；未传时等于 [railWidth]（结尾操作栏可设为 16dp 让图标与正文对齐）。
  final double? contentStart;

  /// 是否显示双叠菱形结（`.stk`：针脚行与多条查阅聚合行完成态）。
  final bool stacked;

  /// 双叠次结是否使用茜色（钉住态多条查阅行）。
  final bool accentStacked;

  /// 隐藏原位结（行被挤出窗口且飞行珠子接替其结时置 true，避免同时出现两个结）。
  final bool hideKnot;

  final bool animateEntrance;
  final bool growHeightOnEntrance;

  /// 入场期间是否附带 6dp 弹簧上移；正文行设为 false 以保证首帧起零垂直位移与零超调。
  final bool slideContentOnEntrance;
  final Duration staggerDelay;

  bool get _breathes =>
      knot == QiaoyueKnotKind.thinkingLive ||
      knot == QiaoyueKnotKind.toolRunning ||
      knot == QiaoyueKnotKind.toolConfirming ||
      knot == QiaoyueKnotKind.uiStreaming ||
      knot == QiaoyueKnotKind.uiConfirming;

  double get _effectiveKnotY => stacked ? knotY - 4 : knotY;

  @override
  State<QiaoyueThreadRow> createState() => _QiaoyueThreadRowState();
}

class _QiaoyueThreadRowState extends State<QiaoyueThreadRow>
    with TickerProviderStateMixin {
  static const _entranceTotalMs = 420;

  AnimationController? _breathe;
  AnimationController? _entrance;
  AnimationController? _morph;
  AnimationController? _lineFade;
  AnimationController? _stackPop;
  CurvedAnimation? _stackScale;
  CurvedAnimation? _stackFade;
  AnimationController? _failShake;
  Timer? _staggerTimer;
  Timer? _shakeDelayTimer;

  late double _fromKnotY = widget._effectiveKnotY;
  late double _toKnotY = widget._effectiveKnotY;
  late QiaoyueKnotKind _fromKnot = widget.knot;
  late QiaoyueLineTone _fromTopLine = widget.topLine;
  late QiaoyueLineTone _fromBottomLine = widget.bottomLine;
  bool _entranceScheduled = false;
  bool _reduced = false;

  @override
  void initState() {
    super.initState();
    if (widget.animateEntrance) {
      _entrance = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: _entranceTotalMs),
      );
    }
    if (widget.stacked) {
      _createStackPop(widget.animateEntrance ? 0 : 1);
    }
  }

  // 次结 420ms 回弹显现；取消叠放时以翻转令牌起手即缩、透明度起手即淡，不倒放回弹弹簧。
  void _createStackPop(double value) {
    final pop = _stackPop = AnimationController(
      vsync: this,
      duration: AppMotion.knotPop,
      reverseDuration: AppMotion.lineColorFade,
      value: value,
    );
    _stackScale = CurvedAnimation(
      parent: pop,
      curve: AppMotion.bounceCurve,
      reverseCurve: AppMotion.criticalFastReverseCurve,
    );
    _stackFade = CurvedAnimation(
      parent: pop,
      curve: const Interval(0, 1 / 2.1, curve: Curves.easeOut),
      reverseCurve: const Interval(1 - 1 / 2.1, 1, curve: Curves.easeIn),
    );
  }

  void _syncBreathe() {
    final shouldAnimate =
        widget._breathes && !_reduced && TickerMode.valuesOf(context).enabled;
    if (shouldAnimate) {
      _breathe ??= AnimationController(
        vsync: this,
        duration: AppMotion.haloBreathe,
      );
      if (!_breathe!.isAnimating) _breathe!.repeat(reverse: true);
    } else {
      _breathe?.stop();
    }
  }

  void _startEntranceIfNeeded() {
    if (_entranceScheduled || _entrance == null) return;
    _entranceScheduled = true;
    if (_reduced) {
      _entrance!.value = 1;
      if (widget.stacked) _stackPop?.value = 1;
      return;
    }
    void fire() {
      if (!mounted) return;
      _entrance?.forward();
      if (widget.stacked) _stackPop?.forward();
    }

    if (widget.staggerDelay == Duration.zero) {
      fire();
    } else {
      _staggerTimer = Timer(widget.staggerDelay, fire);
    }
  }

  void _triggerFailShake() {
    if (_reduced) return;
    _failShake ??= AnimationController(
      vsync: this,
      duration: AppMotion.failShake,
    );
    _shakeDelayTimer?.cancel();
    _shakeDelayTimer = Timer(AppMotion.failShakeDelay, () {
      if (mounted) _failShake?.forward(from: 0);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) {
      _staggerTimer?.cancel();
      _shakeDelayTimer?.cancel();
      _entrance?.value = 1;
      _morph?.value = 1;
      _lineFade?.value = 1;
      _failShake?.value = 1;
      _stackPop?.value = widget.stacked ? 1 : 0;
    }
    _startEntranceIfNeeded();
    _syncBreathe();
  }

  @override
  void didUpdateWidget(covariant QiaoyueThreadRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget._breathes != widget._breathes) _syncBreathe();

    final oldEffY = oldWidget._effectiveKnotY;
    final newEffY = widget._effectiveKnotY;
    if (oldEffY != newEffY || oldWidget.knot != widget.knot) {
      _fromKnotY = _currentKnotY();
      _toKnotY = newEffY;
      _fromKnot = oldWidget.knot;
      if (!_reduced) {
        _morph ??= AnimationController(
          vsync: this,
          duration: AppMotion.knotMorph,
        );
        _morph!.forward(from: 0);
      } else {
        _fromKnotY = newEffY;
        _fromKnot = widget.knot;
      }
      if (widget.knot == QiaoyueKnotKind.toolFailed &&
          oldWidget.knot != QiaoyueKnotKind.toolFailed) {
        _triggerFailShake();
      }
    }

    if (oldWidget.stacked != widget.stacked) {
      if (_stackPop == null) _createStackPop(oldWidget.stacked ? 1 : 0);
      if (_reduced) {
        _stackPop!.value = widget.stacked ? 1 : 0;
      } else if (widget.stacked) {
        _stackPop!.forward();
      } else {
        _stackPop!.reverse();
      }
    }

    if (oldWidget.topLine != widget.topLine ||
        oldWidget.bottomLine != widget.bottomLine) {
      _fromTopLine = oldWidget.topLine;
      _fromBottomLine = oldWidget.bottomLine;
      if (!_reduced) {
        _lineFade ??= AnimationController(
          vsync: this,
          duration: AppMotion.lineColorFade,
        );
        _lineFade!.forward(from: 0);
      } else {
        _fromTopLine = widget.topLine;
        _fromBottomLine = widget.bottomLine;
      }
    }
  }

  double _currentKnotY() {
    final morph = _morph;
    if (morph == null || morph.value >= 1 || _reduced) return _toKnotY;
    final t = AppMotion.knotMorphCurve.transform(morph.value);
    return _fromKnotY + (_toKnotY - _fromKnotY) * t;
  }

  @override
  void dispose() {
    _staggerTimer?.cancel();
    _shakeDelayTimer?.cancel();
    _breathe?.dispose();
    _entrance?.dispose();
    _morph?.dispose();
    _lineFade?.dispose();
    _stackScale?.dispose();
    _stackFade?.dispose();
    _stackPop?.dispose();
    _failShake?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final paintRepaint = Listenable.merge([
      ?_breathe,
      ?_entrance,
      ?_morph,
      ?_lineFade,
      ?_stackPop,
      ?_failShake,
    ]);

    final startInset = widget.contentStart ?? widget.railWidth;
    Widget content = Padding(
      padding: EdgeInsetsDirectional.only(start: startInset),
      child: widget.child,
    );

    if (_entrance != null && !_reduced) {
      content = AnimatedBuilder(
        animation: _entrance!,
        child: content,
        builder: (context, child) {
          final ms = _entrance!.value * _entranceTotalMs;
          final riseRaw = (ms / AppMotion.rowRise.inMilliseconds).clamp(
            0.0,
            1.0,
          );
          final settled = riseRaw >= 1;
          final opacity = settled
              ? 1.0
              : Curves.easeOut.transform((riseRaw * 1.9).clamp(0.0, 1.0));
          final riseT = settled || !widget.slideContentOnEntrance
              ? 1.0
              : AppMotion.rowRiseCurve.transform(riseRaw);
          // 保持与入场期间一致的包装树，避免结束帧拆壳重建内部 ToolCard 状态。
          return Opacity(
            opacity: opacity,
            child: Transform.translate(
              offset: settled || !widget.slideContentOnEntrance
                  ? Offset.zero
                  : Offset(0, 6 * (1 - riseT)),
              child: child,
            ),
          );
        },
      );
    }

    // 将丝线轨道 CustomPaint 隔离到独立 RepaintBoundary 兄弟层，
    // 呼吸/变形/抖动动画高频重绘时不再牵连正文或工具卡片子树重绘。
    Widget painted = Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _QiaoyueThreadPainter(
                  qy: qy,
                  repaint: paintRepaint,
                  centerX: widget.centerX,
                  topLine: widget.topLine,
                  fromTopLine: _fromTopLine,
                  bottomLine: widget.bottomLine,
                  fromBottomLine: _fromBottomLine,
                  knot: widget.knot,
                  fromKnot: _fromKnot,
                  baseKnotY: widget.knotY,
                  fromKnotY: _fromKnotY,
                  toKnotY: _toKnotY,
                  stacked: widget.stacked,
                  accentStacked: widget.accentStacked,
                  hideKnot: widget.hideKnot,
                  breathe: _breathe,
                  entrance: _entrance,
                  morph: _morph,
                  lineFade: _lineFade,
                  stackScale: _stackScale,
                  stackFade: _stackFade,
                  failShake: _failShake,
                  reduced: _reduced,
                ),
              ),
            ),
          ),
        ),
        SizedBox(width: double.infinity, child: content),
      ],
    );

    if (_entrance != null && widget.growHeightOnEntrance && !_reduced) {
      painted = AnimatedBuilder(
        animation: _entrance!,
        child: painted,
        builder: (context, child) {
          final ms = _entrance!.value * _entranceTotalMs;
          final growRaw = (ms / AppMotion.rowGrow.inMilliseconds).clamp(
            0.0,
            1.0,
          );
          final heightFactor = growRaw >= 1
              ? 1.0
              : AppMotion.rowGrowCurve.transform(growRaw).clamp(0.0, 1.0);
          return ClipRect(
            clipBehavior: heightFactor >= 0.999 ? Clip.none : Clip.hardEdge,
            child: Align(
              alignment: AlignmentDirectional.topStart,
              heightFactor: heightFactor,
              child: child,
            ),
          );
        },
      );
    }

    return painted;
  }
}

class _QiaoyueThreadPainter extends CustomPainter {
  _QiaoyueThreadPainter({
    required this.qy,
    required Listenable repaint,
    required this.centerX,
    required this.topLine,
    required this.fromTopLine,
    required this.bottomLine,
    required this.fromBottomLine,
    required this.knot,
    required this.fromKnot,
    required this.baseKnotY,
    required this.fromKnotY,
    required this.toKnotY,
    required this.stacked,
    required this.accentStacked,
    required this.hideKnot,
    required this.breathe,
    required this.entrance,
    required this.morph,
    required this.lineFade,
    required this.stackScale,
    required this.stackFade,
    required this.failShake,
    required this.reduced,
  }) : super(repaint: repaint);

  final QiaoyueColors qy;
  final double centerX;
  final QiaoyueLineTone topLine;
  final QiaoyueLineTone fromTopLine;
  final QiaoyueLineTone bottomLine;
  final QiaoyueLineTone fromBottomLine;
  final QiaoyueKnotKind knot;
  final QiaoyueKnotKind fromKnot;
  final double baseKnotY;
  final double fromKnotY;
  final double toKnotY;
  final bool stacked;
  final bool accentStacked;
  final bool hideKnot;
  final Animation<double>? breathe;
  final Animation<double>? entrance;
  final Animation<double>? morph;
  final Animation<double>? lineFade;
  final Animation<double>? stackScale;
  final Animation<double>? stackFade;
  final Animation<double>? failShake;
  final bool reduced;

  static const _entranceTotalMs = 420.0;

  Color _colorForTone(QiaoyueLineTone tone) => switch (tone) {
    QiaoyueLineTone.accent => qy.accent,
    QiaoyueLineTone.dashed => qy.knotDash,
    QiaoyueLineTone.thread => qy.thread,
    QiaoyueLineTone.none => Colors.transparent,
  };

  Color _resolvedLineColor(QiaoyueLineTone from, QiaoyueLineTone to) {
    final target = _colorForTone(to);
    if (reduced ||
        lineFade == null ||
        lineFade!.value >= 1 ||
        from == to ||
        from == QiaoyueLineTone.none) {
      return target;
    }
    final t = Curves.easeOut.transform(lineFade!.value);
    return Color.lerp(_colorForTone(from), target, t) ?? target;
  }

  double _shakeOffset() {
    if (reduced ||
        failShake == null ||
        failShake!.value >= 1 ||
        failShake!.value <= 0) {
      return 0;
    }
    final t = failShake!.value;
    if (t < 0.2) return -3.0 * (t / 0.2);
    if (t < 0.4) return -3.0 + 6.0 * ((t - 0.2) / 0.2);
    if (t < 0.6) return 3.0 - 5.0 * ((t - 0.4) / 0.2);
    if (t < 0.8) return -2.0 + 3.0 * ((t - 0.6) / 0.2);
    return 1.0 * (1 - (t - 0.8) / 0.2);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final morphActive = !reduced && morph != null && morph!.value < 1;
    final geomT = morphActive
        ? AppMotion.knotMorphCurve.transform(morph!.value)
        : 1.0;
    final colorT = morphActive
        ? Curves.easeOut.transform((morph!.value * (320 / 200)).clamp(0.0, 1.0))
        : 1.0;

    final rawCy = fromKnotY + (toKnotY - fromKnotY) * geomT;
    final cy = size.height <= 0 ? 0.0 : rawCy.clamp(0.0, size.height);
    // 丝线接点留在行中心（非叠结偏移位），让双叠菱形对称压在丝线上。
    final lineSplitY = knot == QiaoyueKnotKind.none
        ? size.height
        : (size.height <= 0 ? 0.0 : baseKnotY.clamp(0.0, size.height));

    var railScale = 1.0;
    var knotScale = 1.0;
    var knotAlpha = 1.0;
    if (!reduced && entrance != null && entrance!.value < 1) {
      final ms = entrance!.value * _entranceTotalMs;
      final rRaw = (ms / AppMotion.lineGrow.inMilliseconds).clamp(0.0, 1.0);
      railScale = AppMotion.lineOutCurve.transform(rRaw);
      final kRaw = (ms / AppMotion.knotPop.inMilliseconds).clamp(0.0, 1.0);
      knotScale = 0.2 + 0.8 * AppMotion.bounceCurve.transform(kRaw);
      knotAlpha = Curves.easeOut.transform((kRaw * 2.5).clamp(0.0, 1.0));
    }

    if (knot == QiaoyueKnotKind.none) {
      if (railScale > 0) {
        if (topLine != QiaoyueLineTone.none &&
            (bottomLine == QiaoyueLineTone.none || topLine == bottomLine)) {
          _drawSegment(
            canvas,
            0,
            size.height * railScale,
            topLine,
            _resolvedLineColor(fromTopLine, topLine),
          );
        } else if (topLine == QiaoyueLineTone.none &&
            bottomLine != QiaoyueLineTone.none) {
          _drawSegment(
            canvas,
            0,
            size.height * railScale,
            bottomLine,
            _resolvedLineColor(fromBottomLine, bottomLine),
          );
        } else if (topLine != QiaoyueLineTone.none &&
            bottomLine != QiaoyueLineTone.none) {
          final mid = size.height / 2;
          _drawSegment(
            canvas,
            0,
            mid * railScale,
            topLine,
            _resolvedLineColor(fromTopLine, topLine),
          );
          _drawSegment(
            canvas,
            mid,
            mid + (size.height - mid) * railScale,
            bottomLine,
            _resolvedLineColor(fromBottomLine, bottomLine),
          );
        }
      }
    } else {
      if (topLine != QiaoyueLineTone.none && railScale > 0) {
        _drawSegment(
          canvas,
          0,
          lineSplitY * railScale,
          topLine,
          _resolvedLineColor(fromTopLine, topLine),
        );
      }
      if (bottomLine != QiaoyueLineTone.none && railScale > 0) {
        _drawSegment(
          canvas,
          lineSplitY,
          lineSplitY + (size.height - lineSplitY) * railScale,
          bottomLine,
          _resolvedLineColor(fromBottomLine, bottomLine),
        );
      }
    }

    if (hideKnot) return;

    final visual = morphActive
        ? _KnotVisual.lerp(
            _KnotVisual.fromKind(fromKnot, qy),
            _KnotVisual.fromKind(knot, qy),
            geomT,
            colorT,
          )
        : _KnotVisual.fromKind(knot, qy);

    if (visual.visible && knotScale > 0) {
      final center = Offset(
        centerX + (knot == QiaoyueKnotKind.toolFailed ? _shakeOffset() : 0),
        cy,
      );
      canvas.save();
      if ((knotScale - 1.0).abs() > 0.001) {
        canvas.translate(center.dx, center.dy);
        canvas.scale(knotScale, knotScale);
        canvas.translate(-center.dx, -center.dy);
      }
      _drawVisualKnot(canvas, center, visual, knotAlpha);
      canvas.restore();
    }

    // 双叠菱形结次结（`.k2`）：位于基线 +3dp，带 2dp 画布色描边间隔，420ms 回弹显现。
    final stackAlpha = reduced
        ? (stacked ? 1.0 : 0.0)
        : (stackFade?.value ?? (stacked ? 1.0 : 0.0));
    if (stackAlpha > 0.001 && knot != QiaoyueKnotKind.none) {
      final secondAlpha = stackAlpha * knotAlpha;
      final secondScale = reduced
          ? 1.0
          : (0.3 + 0.7 * (stackScale?.value ?? 1.0));
      final secondY = (baseKnotY + 3).clamp(0.0, size.height);
      final secondCenter = Offset(centerX, secondY);
      final stackFill = accentStacked ? qy.accent : qy.thread;
      canvas.save();
      canvas.translate(secondCenter.dx, secondCenter.dy);
      canvas.scale(secondScale, secondScale);
      canvas.rotate(math.pi / 4);
      final outerRect = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: 11.5, height: 11.5),
        const Radius.circular(3.5),
      );
      canvas.drawRRect(
        outerRect,
        Paint()..color = qy.bg.withValues(alpha: qy.bg.a * secondAlpha),
      );
      final innerRect = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: 8, height: 8),
        const Radius.circular(2),
      );
      canvas.drawRRect(
        innerRect,
        Paint()..color = stackFill.withValues(alpha: stackFill.a * secondAlpha),
      );
      canvas.restore();
    }
  }

  void _drawSegment(
    Canvas canvas,
    double y1,
    double y2,
    QiaoyueLineTone tone,
    Color color,
  ) {
    if (y2 <= y1) return;
    if (tone == QiaoyueLineTone.dashed) {
      final paint = Paint()
        ..color = color
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.butt;
      var y = y1;
      const dash = 4.0;
      const gap = 3.0;
      while (y < y2) {
        canvas.drawLine(
          Offset(centerX, y),
          Offset(centerX, math.min(y + dash, y2)),
          paint,
        );
        y += dash + gap;
      }
      return;
    }
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.butt;
    canvas.drawLine(Offset(centerX, y1), Offset(centerX, y2), paint);
  }

  void _drawVisualKnot(Canvas canvas, Offset c, _KnotVisual v, double alpha) {
    Color fade(Color color, [double factor = 1.0]) {
      final a = alpha * factor;
      return a >= 0.999 ? color : color.withValues(alpha: color.a * a);
    }

    final pulse = breathe == null
        ? 0.5
        : Curves.easeInOut.transform(breathe!.value);

    // 呼吸光晕（2dp ↔ 4dp 外延，对应原型 @keyframes br）。
    if (v.haloStrength > 0.001) {
      final haloSpread = 2.0 + pulse * 2.0;
      final haloSize = v.size + haloSpread * 2;
      final haloRadius = math.min(haloSize / 2, v.radius + haloSpread * 0.7);
      canvas.save();
      canvas.translate(c.dx, c.dy);
      canvas.rotate(v.angle);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset.zero,
            width: haloSize,
            height: haloSize,
          ),
          Radius.circular(haloRadius),
        ),
        Paint()..color = fade(qy.halo, v.haloStrength),
      );
      canvas.restore();
    }

    // 主体填充与描边（平滑支持圆 ↔ 圆角菱形变形）。
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(v.angle);
    final rect = Rect.fromCenter(
      center: Offset.zero,
      width: v.size,
      height: v.size,
    );
    final clampedRadius = v.radius.clamp(0.0, v.size / 2);
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(clampedRadius));
    if (v.fill.a > 0) {
      canvas.drawRRect(rrect, Paint()..color = fade(v.fill));
    }
    if (v.strokeWidth > 0.05 && v.stroke.a > 0 && v.dashedOpacity < 0.95) {
      final inset = v.strokeWidth / 2;
      final strokeRect = Rect.fromCenter(
        center: Offset.zero,
        width: math.max(0, v.size - v.strokeWidth),
        height: math.max(0, v.size - v.strokeWidth),
      );
      final strokeRadius = math.max(0.0, clampedRadius - inset);
      canvas.drawRRect(
        RRect.fromRectAndRadius(strokeRect, Radius.circular(strokeRadius)),
        Paint()
          ..color = fade(v.stroke, 1.0 - v.dashedOpacity)
          ..style = PaintingStyle.stroke
          ..strokeWidth = v.strokeWidth,
      );
    }
    canvas.restore();

    // 重试虚线圆环。
    if (v.dashedOpacity > 0.01) {
      final dashPaint = Paint()
        ..color = fade(qy.knotDash, v.dashedOpacity)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round;
      const segments = 6;
      const sweep = (math.pi * 2) / segments * 0.55;
      final dashRect = Rect.fromCircle(center: c, radius: v.size / 2);
      for (var i = 0; i < segments; i++) {
        final start = i * (math.pi * 2 / segments);
        canvas.drawArc(dashRect, start, sweep, false, dashPaint);
      }
    }

    // 失败结内置 ×。
    if (v.crossOpacity > 0.01) {
      final xPaint = Paint()
        ..color = fade(qy.err, v.crossOpacity)
        ..strokeWidth = 1.5
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(
        c + const Offset(-2.4, -2.4),
        c + const Offset(2.4, 2.4),
        xPaint,
      );
      canvas.drawLine(
        c + const Offset(2.4, -2.4),
        c + const Offset(-2.4, 2.4),
        xPaint,
      );
    }
  }

  @override
  bool shouldRepaint(_QiaoyueThreadPainter old) =>
      old.qy != qy ||
      old.centerX != centerX ||
      old.topLine != topLine ||
      old.fromTopLine != fromTopLine ||
      old.bottomLine != bottomLine ||
      old.fromBottomLine != fromBottomLine ||
      old.knot != knot ||
      old.fromKnot != fromKnot ||
      old.baseKnotY != baseKnotY ||
      old.fromKnotY != fromKnotY ||
      old.toKnotY != toKnotY ||
      old.stacked != stacked ||
      old.accentStacked != accentStacked ||
      old.hideKnot != hideKnot ||
      old.breathe != breathe ||
      old.entrance != entrance ||
      old.morph != morph ||
      old.lineFade != lineFade ||
      old.stackScale != stackScale ||
      old.stackFade != stackFade ||
      old.failShake != failShake ||
      old.reduced != reduced;
}

/// 侧栏会话列表里的运行/待确认小型茜色菱形标记（1.5s 呼吸光晕）。
class QiaoyueLiveDiamondBadge extends StatefulWidget {
  const QiaoyueLiveDiamondBadge({super.key, this.confirming = false});

  final bool confirming;

  @override
  State<QiaoyueLiveDiamondBadge> createState() =>
      _QiaoyueLiveDiamondBadgeState();
}

class _QiaoyueLiveDiamondBadgeState extends State<QiaoyueLiveDiamondBadge>
    with SingleTickerProviderStateMixin {
  AnimationController? _breathe;

  void _sync() {
    final animate =
        !AppMotion.reduce(context) && TickerMode.valuesOf(context).enabled;
    if (animate) {
      _breathe ??= AnimationController(
        vsync: this,
        duration: AppMotion.haloBreathe,
      );
      if (!_breathe!.isAnimating) _breathe!.repeat(reverse: true);
    } else {
      _breathe?.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void dispose() {
    _breathe?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return RepaintBoundary(
      child: ExcludeSemantics(
        child: SizedBox(
          width: 14,
          height: 14,
          child: CustomPaint(
            painter: _MiniDiamondPainter(
              accent: qy.accent,
              halo: qy.halo,
              bg: qy.surface,
              confirming: widget.confirming,
              breathe: _breathe,
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniDiamondPainter extends CustomPainter {
  const _MiniDiamondPainter({
    required this.accent,
    required this.halo,
    required this.bg,
    required this.confirming,
    required this.breathe,
  }) : super(repaint: breathe);

  final Color accent;
  final Color halo;
  final Color bg;
  final bool confirming;
  final Animation<double>? breathe;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final pulse = breathe == null
        ? 0.5
        : Curves.easeInOut.transform(breathe!.value);
    canvas.drawCircle(
      c,
      5.8 + pulse * 1.4,
      Paint()..color = halo.withValues(alpha: 0.72 + pulse * 0.28),
    );
    if (confirming) {
      canvas.drawCircle(c, 4, Paint()..color = bg);
      canvas.drawCircle(
        c,
        4,
        Paint()
          ..color = accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      return;
    }
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(math.pi / 4);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: 6.5, height: 6.5),
        const Radius.circular(1.5),
      ),
      Paint()..color = accent,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MiniDiamondPainter old) =>
      old.accent != accent ||
      old.halo != halo ||
      old.bg != bg ||
      old.confirming != confirming ||
      old.breathe != breathe;
}
