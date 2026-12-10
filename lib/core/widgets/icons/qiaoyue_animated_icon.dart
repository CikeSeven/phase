// 巧月动效图标：按 `QiaoyueMotion` 的图层与关键帧逐帧绘制。
//
// 输入：动效常量、尺寸与颜色；触发型另需 `trigger`（值变化即播放一次）。
// 输出：CustomPaint 画面；未播放、减少动态效果或 TickerMode 关闭时画静态图标。
// 生命周期：
// - 触发型用 AnimationController，首次构建默认不播放（`playOnMount` 除外），
//   只在 `trigger` 变为新的非空值时从头播放；
// - 循环型用 Ticker，相位取帧时间戳对周期取模，同屏多个实例天然同步，
//   且测试里的假时钟同样生效；TickerMode 关闭时 Ticker 静音、不再出帧；
// - `MediaQuery.disableAnimations` 为真时不建动画，直接画静态终态。
import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../theme/qiaoyue_colors.dart';
import 'qiaoyue_icon.dart';
import 'qiaoyue_icon_data.dart';
import 'qiaoyue_motion_data.dart';

class QiaoyueAnimatedIcon extends StatefulWidget {
  /// 循环型：可见期间一直播放（运行中、思考、等你确认等）。
  const QiaoyueAnimatedIcon.loop(
    this.motion, {
    super.key,
    this.icon,
    this.size,
    this.color,
    this.active = false,
    this.semanticLabel,
  }) : trigger = null,
       playOnMount = false;

  /// 触发型：[trigger] 变为另一个非空值即播放一次（复制次数、开关状态等）；
  /// 变为 null 只复位不播放，便于「开启时播、关闭时不播」。
  /// [playOnMount] 为真时首次出现也播一次，用于结果提示这类「出现即事件」的图标。
  const QiaoyueAnimatedIcon.trigger(
    this.motion, {
    required this.trigger,
    super.key,
    this.icon,
    this.size,
    this.color,
    this.active = false,
    this.semanticLabel,
    this.playOnMount = false,
  });

  final QiaoyueMotion motion;
  final Object? trigger;
  final bool playOnMount;

  /// 静态画面；缺省为动效自带的图标。眨眼、涟漪的底图也取这里。
  final QiaoyueIconData? icon;
  final double? size;
  final Color? color;
  final bool active;
  final String? semanticLabel;

  QiaoyueIconData get restIcon => icon ?? motion.icon;

  @override
  State<QiaoyueAnimatedIcon> createState() => _QiaoyueAnimatedIconState();
}

// 同一位置可能从循环型（运行中）换成触发型（完成），State 被复用，
// 因此要能先后持有 Ticker 与 AnimationController 两个计时器。
class _QiaoyueAnimatedIconState extends State<QiaoyueAnimatedIcon>
    with TickerProviderStateMixin {
  /// 当前绘制时刻（毫秒）；为空表示画静态图标。
  final ValueNotifier<double?> _time = ValueNotifier<double?>(null);
  AnimationController? _controller;
  Ticker? _ticker;
  bool _reduceMotion = false;
  bool _mountHandled = false;

  bool get _isLoop => widget.motion.kind == QiaoyueMotionKind.loop;

  @override
  void initState() {
    super.initState();
    assert(
      (widget.trigger == null) || !_isLoop,
      '循环型动效 ${widget.motion} 不接收 trigger',
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _syncLoop();
    if (_reduceMotion) {
      _controller?.stop();
      _time.value = null;
    }
    // 依赖首次就绪时才知道是否减少动态效果，出现即播放放在这里而非 initState。
    if (!_mountHandled) {
      _mountHandled = true;
      if (widget.playOnMount && !_isLoop) _play();
    }
  }

  @override
  void didUpdateWidget(QiaoyueAnimatedIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.motion, widget.motion)) {
      _controller
        ?..stop()
        ..duration = widget.motion.duration;
      // 换了动效：旧动效的末帧不再适用，先回到静态图标，等触发再播。
      _time.value = null;
      _syncLoop();
    }
    if (_isLoop) return;
    // 播完后停在末帧；末帧之后静态图标变了（取消置顶、复制回执结束等），
    // 回到静态画面，免得末帧盖住新状态。播放中不打断，播完前的变化由末帧兜住。
    final idle = !(_controller?.isAnimating ?? false);
    if (idle && !identical(oldWidget.restIcon, widget.restIcon)) {
      _time.value = null;
    }
    // 变成 null 表示「复位」，只换静态画面不播放；其余任何变化都从头播一次。
    if (oldWidget.trigger != widget.trigger && widget.trigger != null) _play();
  }

  void _play() {
    if (_reduceMotion) return;
    final controller = _controller ??=
        AnimationController(vsync: this, duration: widget.motion.duration)
          ..addListener(_onTriggerTick)
          ..addStatusListener(_onTriggerStatus);
    controller.forward(from: 0);
  }

  /// 末帧与静态图标相同（静态图标就是动效自带的那枚）时回到静态绘制；
  /// 否则（如复制回执期间静态图标是对勾）停在末帧，等静态图标变化再复位。
  void _onTriggerStatus(AnimationStatus status) {
    if (status.isCompleted && identical(widget.restIcon, widget.motion.icon)) {
      _time.value = null;
    }
  }

  void _onTriggerTick() {
    final controller = _controller!;
    _time.value = controller.value * widget.motion.durationMs;
  }

  /// 循环型在允许动画时持有一个 Ticker；相位来自帧时间戳，不依赖启动时刻。
  void _syncLoop() {
    final shouldRun = _isLoop && !_reduceMotion;
    if (shouldRun && _ticker == null) {
      _ticker = createTicker(_onLoopTick)..start();
    } else if (!shouldRun && _ticker != null) {
      _ticker!.dispose();
      _ticker = null;
      _time.value = null;
    }
  }

  void _onLoopTick(Duration _) {
    final stamp = SchedulerBinding.instance.currentFrameTimeStamp;
    final period = widget.motion.durationMs;
    _time.value = (stamp.inMicroseconds / 1000) % period;
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _controller?.dispose();
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final iconTheme = IconTheme.of(context);
    final size = widget.size ?? iconTheme.size ?? qiaoyueIconGrid;
    final color = resolveQiaoyueIconColor(context, widget.color);
    final accent = context.qy.accent;
    final painted = SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: QiaoyueMotionPainter(
          motion: widget.motion,
          restIcon: widget.restIcon,
          time: _time,
          color: color,
          knotColor: widget.active ? accent : color,
          accent: accent,
          strokeWidth: qiaoyueStrokeWidthFor(size),
        ),
      ),
    );
    return Semantics(
      label: widget.semanticLabel,
      child: ExcludeSemantics(
        child: _isLoop ? RepaintBoundary(child: painted) : painted,
      ),
    );
  }
}

class QiaoyueMotionPainter extends CustomPainter {
  QiaoyueMotionPainter({
    required this.motion,
    required this.restIcon,
    required this.time,
    required this.color,
    required this.knotColor,
    required this.accent,
    required this.strokeWidth,
  }) : super(repaint: time);

  final QiaoyueMotion motion;
  final QiaoyueIconData restIcon;
  final ValueListenable<double?> time;
  final Color color;
  final Color knotColor;
  final Color accent;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas
      ..save()
      ..scale(size.width / qiaoyueIconGrid, size.height / qiaoyueIconGrid);
    final ms = time.value;
    final knot = motion.accentKnot ? accent : knotColor;
    if (ms == null) {
      paintQiaoyueIcon(
        canvas,
        restIcon,
        color: color,
        knotColor: knot,
        strokeWidth: strokeWidth,
      );
    } else {
      for (final layer in motion.layers) {
        _paintLayer(canvas, layer, ms, knot);
      }
    }
    canvas.restore();
  }

  void _paintLayer(
    Canvas canvas,
    QiaoyueMotionLayer layer,
    double ms,
    Color knot,
  ) {
    double value(QiaoyueTrackProperty property) => layer.valueOf(property, ms);
    final opacity = value(QiaoyueTrackProperty.opacity).clamp(0.0, 1.0);
    final scale = value(QiaoyueTrackProperty.scale);
    final scaleY = scale * value(QiaoyueTrackProperty.scaleY);
    // 缩放到 0 的结（尚未弹出）与完全透明的图层直接跳过，避免退化矩阵。
    if (opacity <= 0.001 || scale.abs() < 0.001 || scaleY.abs() < 0.001) {
      return;
    }
    final rotate = value(QiaoyueTrackProperty.rotate);
    canvas
      ..save()
      ..translate(
        value(QiaoyueTrackProperty.tx) + layer.pivotX,
        value(QiaoyueTrackProperty.ty) + layer.pivotY,
      );
    if (rotate != 0) canvas.rotate(rotate * math.pi / 180);
    canvas
      ..scale(scale, scaleY)
      ..translate(-layer.pivotX, -layer.pivotY);
    Color faded(Color c) => c.withValues(alpha: c.a * opacity);
    final lineColor = faded(layer.accent ? accent : color);
    final width = layer.strokeWidth ?? strokeWidth;
    if (layer.base) {
      paintQiaoyueIcon(
        canvas,
        restIcon,
        color: lineColor,
        knotColor: faded(knot),
        strokeWidth: width,
      );
    } else {
      if (layer.stroke.isNotEmpty) {
        final path = _trimmed(
          layer.stroke,
          value(QiaoyueTrackProperty.trimStart),
          value(QiaoyueTrackProperty.trimEnd),
        );
        if (path != null) {
          canvas.drawPath(path, qiaoyueStrokePaint(lineColor, width));
        }
      }
      if (layer.fill.isNotEmpty) {
        canvas.drawPath(
          cachedQiaoyuePath(layer.fill),
          qiaoyueFillPaint(lineColor),
        );
      }
      if (layer.knot.isNotEmpty) {
        canvas.drawPath(
          cachedQiaoyuePath(layer.knot),
          qiaoyueFillPaint(faded(knot)),
        );
      }
    }
    canvas.restore();
  }

  /// 按总长比例截取描线区间；全段时直接复用缓存路径，空区间返回 null。
  Path? _trimmed(List<double> commands, double start, double end) {
    final path = cachedQiaoyuePath(commands);
    final from = start.clamp(0.0, 1.0);
    final to = end.clamp(0.0, 1.0);
    if (from <= 0 && to >= 1) return path;
    if (to <= from) return null;
    final metrics = _metrics[commands] ??= path.computeMetrics().toList();
    final total = metrics.fold<double>(0, (sum, m) => sum + m.length);
    final startAt = from * total;
    final endAt = to * total;
    final result = Path();
    var offset = 0.0;
    for (final metric in metrics) {
      final local0 = math.max(0.0, startAt - offset);
      final local1 = math.min(metric.length, endAt - offset);
      if (local1 > local0) {
        result.addPath(metric.extractPath(local0, local1), Offset.zero);
      }
      offset += metric.length;
    }
    return result;
  }

  static final Expando<List<PathMetric>> _metrics = Expando<List<PathMetric>>(
    'qiaoyueMetrics',
  );

  @override
  bool shouldRepaint(QiaoyueMotionPainter oldDelegate) =>
      !identical(oldDelegate.motion, motion) ||
      !identical(oldDelegate.restIcon, restIcon) ||
      oldDelegate.time != time ||
      oldDelegate.color != color ||
      oldDelegate.knotColor != knotColor ||
      oldDelegate.accent != accent ||
      oldDelegate.strokeWidth != strokeWidth;
}
