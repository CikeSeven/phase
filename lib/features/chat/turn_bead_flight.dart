/// 巧月滚动窗口挤出消息时的「结 → 珠 → 针脚」飞行叠加层引擎。
///
/// 输入：待起飞珠子规格（所属回合、源结坐标、目标针脚 Key、起飞错峰序号、源结形态与目标针脚类型）
/// 及可选着陆回调（触发顶部指示针脚 380ms 挤压回弹）。
/// 输出：单 `CustomPaint` + 单 `Ticker` 在聊天阅读区 Overlay 层绘制 900ms 沿丝线上行、
/// `14dp` 圆角转弯、横移入位并变形交接的茜色珠子与领头珠 3 颗拖尾。
/// 副作用：仅在存在未落地珠子期间启动 `Ticker`，最后一颗落地后立刻停止，空闲零帧开销。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/qiaoyue_colors.dart';
import 'turn_choreography.dart';

/// 珠子起飞时的源结形态。
enum BeadStartKind {
  /// 思考空心圆结（8×8 圆）。
  think,

  /// 工具 / 查阅菱形结（8×8 旋转 45°）。
  diamond,

  /// 同一条内跟随冒出的后续珠（2×2 圆点，到起飞时刻才显现）。
  follower,
}

/// 单颗飞行珠子的生成请求。
class BeadSpawnRequest {
  const BeadSpawnRequest({
    required this.turnId,
    required this.stitchId,
    required this.lead,
    required this.order,
    required this.globalStart,
    required this.startKind,
    required this.targetKind,
    required this.targetStitchKey,
    required this.fallbackStripKey,
    this.stickyHeaderKey,
    this.onLand,
  });

  final String turnId;
  final String stitchId;
  final bool lead;
  final int order;

  /// 起飞结的全局屏幕中心坐标（将被转换并钳制到针脚行下沿以下）。
  final Offset globalStart;
  final BeadStartKind startKind;
  final StitchKind targetKind;

  /// 目标针脚的 [GlobalKey]；飞行每帧实时查询其最新坐标以跟随滚动与换行。
  final GlobalKey? targetStitchKey;

  /// 目标针脚尚未布局时的兜底针脚条 [GlobalKey]。
  final GlobalKey? fallbackStripKey;

  /// 所属回合固定针脚头部的 [GlobalKey]，用于计算下沿起飞底线。
  final GlobalKey? stickyHeaderKey;

  /// 珠子飞行进度到达 `0.66`（着陆交接）时触发一次。
  final VoidCallback? onLand;
}

class _StartShape {
  const _StartShape({
    required this.width,
    required this.height,
    required this.radius,
    required this.rotation,
  });

  final double width;
  final double height;
  final double radius;
  final double rotation;
}

class _EndShape {
  const _EndShape({
    required this.width,
    required this.height,
    required this.radius,
    required this.borderWidth,
    required this.fill,
    required this.border,
  });

  final double width;
  final double height;
  final double radius;
  final double borderWidth;
  final Color fill;
  final Color border;
}

class _FlyingBead {
  _FlyingBead({
    required this.turnId,
    required this.stitchId,
    required this.lead,
    required this.startTimeMs,
    required this.sx,
    required this.dy,
    required this.lastTx,
    required this.lastTy,
    required this.startShape,
    required this.targetKind,
    required this.targetStitchKey,
    required this.fallbackStripKey,
    this.onLand,
  });

  final String turnId;
  final String stitchId;
  final bool lead;
  final double startTimeMs;
  final double sx;

  /// 起点相对目标针脚纵坐标的偏移：飞行途中列表滚动时整条路径随针脚行一起移动，不斜穿正文。
  final double dy;
  double lastTx;
  double lastTy;
  final _StartShape startShape;
  final StitchKind targetKind;
  final GlobalKey? targetStitchKey;
  final GlobalKey? fallbackStripKey;
  final VoidCallback? onLand;
  bool landedFired = false;
}

/// 管理当前阅读区全部飞行珠子的状态与单 Ticker 驱动。
class TurnBeadFlightController extends ChangeNotifier {
  static const int maxConcurrentBeads = 64;
  static const double _flightMs = 900.0;
  static const double _landFraction = AppMotion.beadLandFraction;
  static const double _staggerMs = 70.0;

  final GlobalKey overlayKey = GlobalKey(debugLabel: 'turn-bead-overlay');
  final List<_FlyingBead> _beads = <_FlyingBead>[];
  Ticker? _ticker;
  Duration? _lastTickElapsed;
  double _clockMs = 0;
  bool _disposed = false;
  int _spawnedTotal = 0;

  /// 当前仍在飞行的珠子数量。
  int get activeCount => _beads.length;

  /// 是否存在活跃飞行珠子（便于测试与调试检查）。
  @visibleForTesting
  bool get hasActiveBeads => _beads.isNotEmpty;

  /// 累计成功生成的珠子数量（测试用于验证飞行触发与减少动画降级）。
  @visibleForTesting
  int get debugSpawnedCount => _spawnedTotal;

  /// 驱动 Ticker 是否正在运行（空闲时必为 false）。
  @visibleForTesting
  bool get debugTickerActive => _ticker?.isActive ?? false;

  /// 绑定宿主 `TickerProvider`；由 [ChatTranscript] 挂载时调用。
  void attachTickerProvider(TickerProvider vsync) {
    if (_disposed) return;
    _ticker?.dispose();
    _ticker = vsync.createTicker(_onTick);
    if (_beads.isNotEmpty) {
      _startTicker();
    }
  }

  /// 批量生成飞行珠子（严格对齐 `Demo.dc.html` `spawnGhosts` 排程与相对针脚偏移公式）。
  void spawnBatch(List<BeadSpawnRequest> requests, {required bool reduced}) {
    if (_disposed || reduced || requests.isEmpty) return;
    final overlayBox = _boxOf(overlayKey);
    if (overlayBox == null) return;

    final now = _clockMs;
    var added = false;

    for (final req in requests) {
      if (_beads.length >= maxConcurrentBeads) break;
      final localStart = overlayBox.globalToLocal(req.globalStart);
      if (!localStart.dx.isFinite || !localStart.dy.isFinite) continue;

      var floorY = 0.0;
      final stickyBox = _boxOf(req.stickyHeaderKey);
      if (stickyBox != null) {
        final stickyBottom = overlayBox.globalToLocal(
          stickyBox.localToGlobal(Offset(0, stickyBox.size.height)),
        );
        if (stickyBottom.dy.isFinite) {
          floorY = stickyBottom.dy + 6.0;
        }
      }

      final targetCenter = _resolveTargetCenter(
        overlayBox,
        req.targetStitchKey,
        req.fallbackStripKey,
      );
      final tx = targetCenter?.dx ?? (localStart.dx + 40.0);
      final ty = targetCenter?.dy ?? math.max(0.0, floorY - 14.0);
      // 原位的结被固定针脚行挡住时，从针脚行下沿的丝线上起飞。
      final sy = math.max(floorY, localStart.dy);

      _beads.add(
        _FlyingBead(
          turnId: req.turnId,
          stitchId: req.stitchId,
          lead: req.lead,
          startTimeMs: now + req.order * _staggerMs,
          sx: localStart.dx,
          dy: sy - ty,
          lastTx: tx,
          lastTy: ty,
          startShape: _startShapeFor(req.startKind),
          targetKind: req.targetKind,
          targetStitchKey: req.targetStitchKey,
          fallbackStripKey: req.fallbackStripKey,
          onLand: req.onLand,
        ),
      );
      _spawnedTotal++;
      added = true;
    }

    if (added) {
      _startTicker();
      notifyListeners();
    }
  }

  /// 清空指定回合未落地的珠子（重播或回合重置时调用）。
  void clearForTurn(String turnId) {
    final before = _beads.length;
    _beads.removeWhere((b) => b.turnId == turnId);
    if (_beads.length == before) return;
    if (_beads.isEmpty) _stopTicker();
    notifyListeners();
  }

  /// 清空全部未落地的珠子（切换会话或开启减少动画时调用）。
  void clearAll() {
    if (_beads.isEmpty) return;
    _beads.clear();
    _stopTicker();
    notifyListeners();
  }

  void _startTicker() {
    final ticker = _ticker;
    if (ticker == null || ticker.isActive) return;
    _lastTickElapsed = null;
    ticker.start();
  }

  void _stopTicker() {
    _ticker?.stop();
    _lastTickElapsed = null;
  }

  void _onTick(Duration elapsed) {
    if (_disposed) return;
    final deltaMs = _lastTickElapsed == null
        ? 0.0
        : (elapsed - _lastTickElapsed!).inMicroseconds / 1000.0;
    _lastTickElapsed = elapsed;
    // 夹紧单帧最大步长（100ms），避免后台切回瞬间跳过全部动画。
    _clockMs += deltaMs.clamp(0.0, 100.0);

    final overlayBox = _boxOf(overlayKey);
    for (var i = _beads.length - 1; i >= 0; i--) {
      final bead = _beads[i];
      final p = ((_clockMs - bead.startTimeMs) / _flightMs).clamp(0.0, 1.0);
      if (overlayBox != null) {
        final liveTarget = _resolveTargetCenter(
          overlayBox,
          bead.targetStitchKey,
          bead.fallbackStripKey,
        );
        if (liveTarget != null) {
          bead.lastTx = liveTarget.dx;
          bead.lastTy = liveTarget.dy;
        }
      }
      if (!bead.landedFired && p >= _landFraction) {
        bead.landedFired = true;
        bead.onLand?.call();
      }
      if (p >= 1.0) {
        _beads.removeAt(i);
      }
    }

    if (_beads.isEmpty) {
      _stopTicker();
    }
    notifyListeners();
  }

  static RenderBox? _boxOf(GlobalKey? key) {
    final ro = key?.currentContext?.findRenderObject();
    if (ro is RenderBox && ro.attached && ro.hasSize && !ro.size.isEmpty) {
      return ro;
    }
    return null;
  }

  static Offset? _resolveTargetCenter(
    RenderBox overlayBox,
    GlobalKey? stitchKey,
    GlobalKey? stripKey,
  ) {
    final box = _boxOf(stitchKey) ?? _boxOf(stripKey);
    if (box == null) return null;
    final global = box.localToGlobal(box.size.center(Offset.zero));
    final local = overlayBox.globalToLocal(global);
    if (!local.dx.isFinite || !local.dy.isFinite) return null;
    return local;
  }

  static _StartShape _startShapeFor(BeadStartKind kind) => switch (kind) {
    BeadStartKind.think => const _StartShape(
      width: 8,
      height: 8,
      radius: 4,
      rotation: 0,
    ),
    BeadStartKind.diamond => const _StartShape(
      width: 8,
      height: 8,
      radius: 2,
      rotation: math.pi / 4,
    ),
    BeadStartKind.follower => const _StartShape(
      width: 2,
      height: 2,
      radius: 1,
      rotation: 0,
    ),
  };

  @override
  void dispose() {
    _disposed = true;
    _beads.clear();
    _ticker?.dispose();
    _ticker = null;
    super.dispose();
  }
}

/// 挂载在 [ChatTranscript] 顶层的珠子飞行绘制叠加层。
class TurnBeadFlightOverlay extends StatelessWidget {
  const TurnBeadFlightOverlay({required this.controller, super.key});

  final TurnBeadFlightController controller;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: SizedBox.expand(
            key: controller.overlayKey,
            child: ClipRect(
              child: CustomPaint(
                painter: _TurnBeadFlightPainter(
                  controller: controller,
                  qy: context.qy,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TurnBeadFlightPainter extends CustomPainter {
  _TurnBeadFlightPainter({required this.controller, required this.qy})
    : super(repaint: controller);

  final TurnBeadFlightController controller;
  final QiaoyueColors qy;

  static const _trailOffsets = <double>[9.0, 18.0, 27.0];

  @override
  void paint(Canvas canvas, Size size) {
    final beads = controller._beads;
    if (beads.isEmpty) return;

    final now = controller._clockMs;
    final fillPaint = Paint()..style = PaintingStyle.fill;
    final strokePaint = Paint()..style = PaintingStyle.stroke;

    for (final bead in beads) {
      if (now < bead.startTimeMs && !bead.lead) continue;

      final p = ((now - bead.startTimeMs) / TurnBeadFlightController._flightMs)
          .clamp(0.0, 1.0);
      final e = _easeOutQuart(p);
      final tx = bead.lastTx;
      final ty = bead.lastTy;
      final sy = ty + bead.dy;

      final pos = _pathAt(bead.sx, sy, tx, ty, e);
      final grow = (p / 0.12).clamp(0.0, 1.0);
      final morph = ((p - 0.45) / 0.25).clamp(0.0, 1.0);
      final endShape = _endShapeFor(bead.targetKind);

      // 领头珠拖尾：沿同一路径落后 9/18/27px 的 3 颗渐隐茜色小珠（6 / 4.7 / 3.4px）。
      if (bead.lead && morph < 0.99 && p > 0) {
        final len = _pathLen(bead.sx, sy, tx, ty);
        if (len > 1.0) {
          for (var n = _trailOffsets.length - 1; n >= 0; n--) {
            final sd = e * len - _trailOffsets[n];
            final op = sd > 0 ? (0.45 - n * 0.12) * (1.0 - morph) : 0.0;
            if (op <= 0.01) continue;
            final trailPos = _pathAt(bead.sx, sy, tx, ty, sd / len);
            final diameter = 6.0 - n * 1.3;
            fillPaint.color = qy.accent.withValues(alpha: qy.accent.a * op);
            canvas.drawCircle(trailPos, diameter / 2, fillPaint);
          }
        }
      }

      final midSize = bead.lead ? 10.0 : 8.0;
      final w = morph > 0
          ? _lerp(midSize, endShape.width, morph)
          : _lerp(bead.startShape.width, midSize, grow);
      final h = morph > 0
          ? _lerp(midSize, endShape.height, morph)
          : _lerp(bead.startShape.height, midSize, grow);
      final landed = morph >= 0.5;
      final radius = landed
          ? endShape.radius
          : _lerp(bead.startShape.radius, midSize / 2, grow);
      final rotation = _lerp(bead.startShape.rotation, 0.0, morph);
      final opacity =
          1.0 -
          ((p - TurnBeadFlightController._landFraction) / 0.18).clamp(0.0, 1.0);
      if (opacity <= 0.005) continue;

      canvas.save();
      canvas.translate(pos.dx, pos.dy);
      if (rotation.abs() > 0.001) canvas.rotate(rotation);

      // 起飞至变形前环绕 3px 茜晕。
      if (p > 0 && !landed) {
        final haloSpread = (3.0 * (1.0 - morph * 2.0)).clamp(0.0, 3.0);
        if (haloSpread > 0.05) {
          final haloRect = RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset.zero,
              width: w + haloSpread * 2,
              height: h + haloSpread * 2,
            ),
            Radius.circular(radius + haloSpread),
          );
          fillPaint.color = qy.halo.withValues(alpha: qy.halo.a * opacity);
          canvas.drawRRect(haloRect, fillPaint);
        }
      }

      final bodyRect = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: w, height: h),
        Radius.circular(radius.clamp(0.0, math.min(w, h) / 2)),
      );
      final bgColor = landed ? endShape.fill : (p > 0 ? qy.accent : qy.thread);
      if (bgColor.a > 0) {
        fillPaint.color = bgColor.withValues(alpha: bgColor.a * opacity);
        canvas.drawRRect(bodyRect, fillPaint);
      }
      if (landed && endShape.borderWidth > 0 && endShape.border.a > 0) {
        final bw = endShape.borderWidth;
        final insetRect = RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset.zero,
            width: math.max(0.0, w - bw),
            height: math.max(0.0, h - bw),
          ),
          Radius.circular(math.max(0.0, radius - bw / 2)),
        );
        strokePaint
          ..color = endShape.border.withValues(
            alpha: endShape.border.a * opacity,
          )
          ..strokeWidth = bw;
        canvas.drawRRect(insetRect, strokePaint);
      }

      canvas.restore();
    }
  }

  _EndShape _endShapeFor(StitchKind kind) => switch (kind) {
    StitchKind.think => _EndShape(
      width: 6,
      height: 6,
      radius: 3,
      borderWidth: 1.5,
      fill: Colors.transparent,
      border: qy.stitchCircle,
    ),
    StitchKind.read => _EndShape(
      width: 6,
      height: 3,
      radius: 2,
      borderWidth: 0,
      fill: qy.stitch,
      border: Colors.transparent,
    ),
    StitchKind.act => _EndShape(
      width: 12,
      height: 3,
      radius: 2,
      borderWidth: 0,
      fill: qy.ink2,
      border: Colors.transparent,
    ),
    StitchKind.edit => _EndShape(
      width: 12,
      height: 3,
      radius: 2,
      borderWidth: 0,
      fill: qy.ink,
      border: Colors.transparent,
    ),
    StitchKind.fail => _EndShape(
      width: 12,
      height: 3,
      radius: 2,
      borderWidth: 0,
      fill: qy.err,
      border: Colors.transparent,
    ),
    StitchKind.mute => _EndShape(
      width: 12,
      height: 3,
      radius: 2,
      borderWidth: 0,
      fill: qy.dashed,
      border: Colors.transparent,
    ),
    _ => _EndShape(
      width: 6,
      height: 3,
      radius: 2,
      borderWidth: 0,
      fill: qy.stitch,
      border: Colors.transparent,
    ),
  };

  /// 先沿丝线竖直上行，再以 14dp 圆角转入针脚行横移；起点高于终点时直线过去。
  static Offset _pathAt(double sx, double sy, double tx, double ty, double s) {
    final t = s.clamp(0.0, 1.0);
    if (sy <= ty) {
      return Offset(_lerp(sx, tx, t), _lerp(sy, ty, t));
    }
    final lv = sy - ty;
    final lh = math.max(0.0, tx - sx);
    final r = math.min(14.0, math.min(lv, lh));
    final arc = (math.pi * r) / 2.0;
    final total = (lv - r) + arc + (lh - r);
    if (total <= 0.001) return Offset(tx, ty);
    var d = t * total;
    if (d <= lv - r) return Offset(sx, sy - d);
    d -= lv - r;
    if (d <= arc && r > 0) {
      final a = d / r;
      return Offset(sx + r - r * math.cos(a), ty + r - r * math.sin(a));
    }
    d -= arc;
    return Offset(sx + r + d, ty);
  }

  static double _pathLen(double sx, double sy, double tx, double ty) {
    if (sy <= ty) {
      final dx = tx - sx;
      final dy = ty - sy;
      return math.sqrt(dx * dx + dy * dy);
    }
    final lv = sy - ty;
    final lh = math.max(0.0, tx - sx);
    final r = math.min(14.0, math.min(lv, lh));
    return (lv - r) + (math.pi * r) / 2.0 + (lh - r);
  }

  static double _easeOutQuart(double p) {
    final inv = 1.0 - p;
    return 1.0 - inv * inv * inv * inv;
  }

  static double _lerp(double a, double b, double t) => a + (b - a) * t;

  @override
  bool shouldRepaint(_TurnBeadFlightPainter old) =>
      !identical(old.controller, controller) || old.qy != qy;
}
