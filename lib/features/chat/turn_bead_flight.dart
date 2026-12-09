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

  /// 从下方分段针脚条中直接脱出的已落定针脚（尺寸沿用对应 [StitchKind]）。
  stitch,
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
    this.fallbackCursorKey,
    this.headerKey,
    this.viaGlobalRailX,
    this.startDelayMs,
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

  /// 目标针脚尚未布局时的兜底指示针脚 [GlobalKey]（紧邻实际针脚尾端，避免落向整行中心）。
  final GlobalKey? fallbackCursorKey;

  /// 所属回合抬头与针脚行区域的 [GlobalKey]，用于计算下沿起飞底线。
  final GlobalKey? headerKey;

  /// 可选丝线轨道全局横坐标：当起飞点来自下方分段针脚条（偏右于丝线）时，
  /// 先左滑圆角归入丝线，再沿丝线上行转入顶部总针脚行，避免斜穿正在收起的正文。
  final double? viaGlobalRailX;

  /// 可选自定义起飞错峰延迟（毫秒）；未指定时按 `order * 70ms` 排程。
  final int? startDelayMs;

  /// 珠子飞行进度到达 `0.66`（着陆交接）时触发一次。
  final VoidCallback? onLand;
}

/// 供测试验证单颗飞行珠子实时位置与落点的几何快照。
@visibleForTesting
class BeadFlightSnapshot {
  const BeadFlightSnapshot({
    required this.stitchId,
    required this.position,
    required this.target,
    required this.start,
    required this.progress,
    required this.resolvedFromStitch,
  });

  final String stitchId;
  final Offset position;
  final Offset target;
  final Offset start;
  final double progress;
  final bool resolvedFromStitch;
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
    required this.isMigratingStitch,
    required this.startTimeMs,
    required this.sx,
    required this.dy,
    required this.lastTx,
    required this.lastTy,
    required this.hasResolvedStitch,
    required this.lastStripTop,
    required this.startShape,
    required this.targetKind,
    required this.targetStitchKey,
    required this.fallbackStripKey,
    required this.fallbackCursorKey,
    this.viaRailX,
    this.stitchBox,
    this.stripBox,
    this.cursorBox,
    this.onLand,
  });

  final String turnId;
  final String stitchId;
  final bool lead;

  /// 是否从下方分段针脚条脱出迁移；下方针脚行起手即收起，未到起飞时刻不悬停占位。
  final bool isMigratingStitch;
  final double startTimeMs;
  final double sx;
  final double? viaRailX;

  /// 起点相对目标针脚纵坐标的偏移：飞行途中列表滚动时整条路径随针脚行一起移动，不斜穿正文。
  final double dy;
  double lastTx;
  double lastTy;

  /// 是否已命中真实单针锚点；命中后若单针提前落定卸载，不再回退覆盖水平坐标。
  bool hasResolvedStitch;
  double? lastStripTop;
  final _StartShape startShape;
  final StitchKind targetKind;
  final GlobalKey? targetStitchKey;
  final GlobalKey? fallbackStripKey;
  final GlobalKey? fallbackCursorKey;

  // 缓存活跃 RenderBox：绘制阶段（finalizeTree 之前）只读已挂载 RenderBox，
  // 绝不在 paint 中对可能刚失活的 Element 调用 findRenderObject()。
  RenderBox? stitchBox;
  RenderBox? stripBox;
  RenderBox? cursorBox;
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
  RenderBox? _overlayBox;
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

  /// 当前活跃飞行珠子的实时几何快照（与绘制器共用同一路径公式），供测试校验轨迹与落点。
  @visibleForTesting
  List<BeadFlightSnapshot> get debugBeadSnapshots {
    _refreshTargetsFromKeys();
    final now = _clockMs;
    return [
      for (final bead in _beads)
        () {
          final p = ((now - bead.startTimeMs) / _flightMs).clamp(0.0, 1.0);
          final e = _TurnBeadFlightPainter._easeOutQuart(p);
          final sy = bead.lastTy + bead.dy;
          final pos = _TurnBeadFlightPainter._pathAt(
            bead.sx,
            sy,
            bead.lastTx,
            bead.lastTy,
            e,
            viaRailX: bead.viaRailX,
          );
          return BeadFlightSnapshot(
            stitchId: bead.stitchId,
            position: pos,
            target: Offset(bead.lastTx, bead.lastTy),
            start: Offset(bead.sx, sy),
            progress: p,
            resolvedFromStitch: bead.hasResolvedStitch,
          );
        }(),
    ];
  }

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
    _overlayBox = overlayBox;

    final now = _clockMs;
    var added = false;

    for (final req in requests) {
      if (_beads.length >= maxConcurrentBeads) break;
      final localStart = overlayBox.globalToLocal(req.globalStart);
      if (!localStart.dx.isFinite || !localStart.dy.isFinite) continue;

      var floorY = 0.0;
      final headerBox = _boxOf(req.headerKey);
      if (headerBox != null) {
        final headerBottom = overlayBox.globalToLocal(
          headerBox.localToGlobal(Offset(0, headerBox.size.height)),
        );
        if (headerBottom.dy.isFinite) {
          floorY = headerBottom.dy + 6.0;
        }
      }
      // 针脚行首次由折叠态（heightFactor=0）展开时，headerBox 尚未包含针脚行自然高度；
      // 结合针脚条自然下沿（底部留白 10dp + 6dp 余量）计算起飞底线，避免起飞点落到针脚上方。
      final stripBox = _boxOf(req.fallbackStripKey);
      double? stripTop;
      if (stripBox != null) {
        final localTop = overlayBox.globalToLocal(
          stripBox.localToGlobal(Offset.zero),
        );
        if (localTop.dy.isFinite) {
          stripTop = localTop.dy;
        }
        final stripBottom = overlayBox.globalToLocal(
          stripBox.localToGlobal(Offset(0, stripBox.size.height)),
        );
        if (stripBottom.dy.isFinite) {
          floorY = math.max(floorY, stripBottom.dy + 16.0);
        }
      }

      final stitchBox = _stitchBoxOf(req.targetStitchKey);
      final cursorBox = _boxOf(req.fallbackCursorKey);
      final target = _resolveInitialTargetFromBoxes(
        overlayBox,
        stitchBox: stitchBox,
        cursorBox: cursorBox,
        stripBox: stripBox,
      );
      final tx = target?.point.dx ?? (localStart.dx + 14.0);
      final ty = target?.point.dy ?? math.max(0.0, floorY - 14.0);
      // 防止起飞点越过针脚行上沿，从针脚行下沿的丝线上起飞。
      final sy = math.max(floorY, localStart.dy);

      double? localRailX;
      if (req.viaGlobalRailX != null) {
        final mappedRail = overlayBox.globalToLocal(
          Offset(req.viaGlobalRailX!, req.globalStart.dy),
        );
        if (mappedRail.dx.isFinite) {
          localRailX = mappedRail.dx;
        }
      }

      _beads.add(
        _FlyingBead(
          turnId: req.turnId,
          stitchId: req.stitchId,
          lead: req.lead,
          isMigratingStitch: req.startKind == BeadStartKind.stitch,
          startTimeMs: now + (req.startDelayMs ?? req.order * _staggerMs),
          sx: localStart.dx,
          viaRailX: localRailX,
          dy: sy - ty,
          lastTx: tx,
          lastTy: ty,
          hasResolvedStitch: target?.fromStitch ?? false,
          lastStripTop: stripTop,
          startShape: _startShapeFor(req.startKind, req.targetKind),
          targetKind: req.targetKind,
          targetStitchKey: req.targetStitchKey,
          fallbackStripKey: req.fallbackStripKey,
          fallbackCursorKey: req.fallbackCursorKey,
          stitchBox: stitchBox,
          stripBox: stripBox,
          cursorBox: cursorBox,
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

    _refreshTargetsFromKeys();
    for (var i = _beads.length - 1; i >= 0; i--) {
      final bead = _beads[i];
      final p = ((_clockMs - bead.startTimeMs) / _flightMs).clamp(0.0, 1.0);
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

  /// 在 beginFrame（finalizeTree 之后）安全通过 GlobalKey 刷新缓存的 RenderBox 引用并同步坐标。
  void _refreshTargetsFromKeys() {
    if (_disposed || _beads.isEmpty) return;
    _overlayBox = _boxOf(overlayKey);
    if (_overlayBox == null) return;
    for (final bead in _beads) {
      bead.stitchBox = _stitchBoxOf(bead.targetStitchKey);
      bead.stripBox = _boxOf(bead.fallbackStripKey);
      bead.cursorBox = _boxOf(bead.fallbackCursorKey);
    }
    _refreshTargetsFromBoxes();
  }

  /// 在绘制阶段（layout 之后、finalizeTree 之前）直接读取已缓存 RenderBox，
  /// 同步消除列表滚动与槽位撑开的 1 帧滞后且不触碰刚失活的 Element。
  void _refreshTargetsFromBoxes() {
    if (_disposed || _beads.isEmpty) return;
    final overlayBox = _validBox(_overlayBox);
    if (overlayBox == null) return;
    for (final bead in _beads) {
      final stripBox = _validBox(bead.stripBox);
      if (stripBox == null) bead.stripBox = null;
      final stripTop = _resolveStripTopFromBox(overlayBox, stripBox);

      final stitchBox = _validStitchBox(bead.stitchBox);
      if (stitchBox == null) bead.stitchBox = null;
      final stitchCenter = _resolveBoxCenter(overlayBox, stitchBox);

      if (stitchCenter != null) {
        bead.lastTx = stitchCenter.dx;
        bead.lastTy = stitchCenter.dy;
        bead.hasResolvedStitch = true;
      } else if (bead.hasResolvedStitch) {
        // 已解析过真实单针后若其提前卸载，锁住水平落点，仅同步针脚条纵向滚动偏移。
        if (stripTop != null && bead.lastStripTop != null) {
          bead.lastTy += stripTop - bead.lastStripTop!;
        }
      } else {
        final cursorBox = _validBox(bead.cursorBox);
        if (cursorBox == null) bead.cursorBox = null;
        final fallback = _resolveFallbackTargetFromBoxes(
          overlayBox,
          cursorBox: cursorBox,
          stripBox: stripBox,
        );
        if (fallback != null) {
          bead.lastTx = fallback.dx;
          bead.lastTy = fallback.dy;
        }
      }
      if (stripTop != null) {
        bead.lastStripTop = stripTop;
      }
    }
  }

  static RenderBox? _validBox(RenderBox? box) {
    if (box != null && box.attached && box.hasSize && !box.size.isEmpty) {
      return box;
    }
    return null;
  }

  static RenderBox? _validStitchBox(RenderBox? box) {
    if (box != null &&
        box.attached &&
        box.hasSize &&
        box.size.width >= 0 &&
        box.size.height > 0) {
      return box;
    }
    return null;
  }

  static RenderBox? _boxOf(GlobalKey? key) {
    final ro = key?.currentContext?.findRenderObject();
    return ro is RenderBox ? _validBox(ro) : null;
  }

  /// 单针占位在槽位撑开前（`slotT == 0`）宽为 0、高为 3/6dp；`Size.isEmpty` 会把零宽判空，
  /// 导致飞行前 424ms 误落入整行针脚条兜底中心，因此单针锚点查询必须允许零宽。
  static RenderBox? _stitchBoxOf(GlobalKey? key) {
    final ro = key?.currentContext?.findRenderObject();
    return ro is RenderBox ? _validStitchBox(ro) : null;
  }

  static Offset? _resolveBoxCenter(RenderBox overlayBox, RenderBox? box) {
    if (box == null) return null;
    final global = box.localToGlobal(box.size.center(Offset.zero));
    final local = overlayBox.globalToLocal(global);
    if (!local.dx.isFinite || !local.dy.isFinite) return null;
    return local;
  }

  static double? _resolveStripTopFromBox(
    RenderBox overlayBox,
    RenderBox? stripBox,
  ) {
    if (stripBox == null) return null;
    final local = overlayBox.globalToLocal(stripBox.localToGlobal(Offset.zero));
    return local.dy.isFinite ? local.dy : null;
  }

  static Offset? _resolveFallbackTargetFromBoxes(
    RenderBox overlayBox, {
    required RenderBox? cursorBox,
    required RenderBox? stripBox,
  }) {
    final cursorCenter = _resolveBoxCenter(overlayBox, cursorBox);
    if (cursorCenter != null) return cursorCenter;
    if (stripBox == null) return null;
    // 针脚条容器横向撑满整行，兜底只能取左缘中线，绝不能取容器水平中心（中间靠右）。
    final global = stripBox.localToGlobal(Offset(0, stripBox.size.height / 2));
    final local = overlayBox.globalToLocal(global);
    if (!local.dx.isFinite || !local.dy.isFinite) return null;
    return local;
  }

  static ({Offset point, bool fromStitch})? _resolveInitialTargetFromBoxes(
    RenderBox overlayBox, {
    required RenderBox? stitchBox,
    required RenderBox? cursorBox,
    required RenderBox? stripBox,
  }) {
    final stitchCenter = _resolveBoxCenter(overlayBox, stitchBox);
    if (stitchCenter != null) {
      return (point: stitchCenter, fromStitch: true);
    }
    final fallback = _resolveFallbackTargetFromBoxes(
      overlayBox,
      cursorBox: cursorBox,
      stripBox: stripBox,
    );
    if (fallback == null) return null;
    return (point: fallback, fromStitch: false);
  }

  static _StartShape _startShapeFor(
    BeadStartKind kind,
    StitchKind targetKind,
  ) => switch (kind) {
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
    BeadStartKind.stitch => switch (targetKind) {
      StitchKind.think => const _StartShape(
        width: 6,
        height: 6,
        radius: 3,
        rotation: 0,
      ),
      StitchKind.read => const _StartShape(
        width: 6,
        height: 3,
        radius: 2,
        rotation: 0,
      ),
      _ => const _StartShape(width: 12, height: 3, radius: 2, rotation: 0),
    },
  };

  @override
  void dispose() {
    _disposed = true;
    _beads.clear();
    _overlayBox = null;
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
    // 绘制发生在当帧 layout 之后，此处同步已缓存 RenderBox 可消除滚动/槽位撑开时的 1 帧滞后。
    controller._refreshTargetsFromBoxes();

    final now = controller._clockMs;
    final fillPaint = Paint()..style = PaintingStyle.fill;
    final strokePaint = Paint()..style = PaintingStyle.stroke;

    for (final bead in beads) {
      if (now < bead.startTimeMs && (!bead.lead || bead.isMigratingStitch)) {
        continue;
      }

      final p = ((now - bead.startTimeMs) / TurnBeadFlightController._flightMs)
          .clamp(0.0, 1.0);
      final e = _easeOutQuart(p);
      final tx = bead.lastTx;
      final ty = bead.lastTy;
      final sy = ty + bead.dy;

      final pos = _pathAt(bead.sx, sy, tx, ty, e, viaRailX: bead.viaRailX);
      final grow = (p / 0.12).clamp(0.0, 1.0);
      final morph = ((p - 0.45) / 0.25).clamp(0.0, 1.0);
      final endShape = _endShapeFor(bead.targetKind);

      // 领头珠拖尾：沿同一路径落后 9/18/27px 的 3 颗渐隐茜色小珠（6 / 4.7 / 3.4px）。
      if (bead.lead && morph < 0.99 && p > 0) {
        final len = _pathLen(bead.sx, sy, tx, ty, viaRailX: bead.viaRailX);
        if (len > 1.0) {
          for (var n = _trailOffsets.length - 1; n >= 0; n--) {
            final sd = e * len - _trailOffsets[n];
            final op = sd > 0 ? (0.45 - n * 0.12) * (1.0 - morph) : 0.0;
            if (op <= 0.01) continue;
            final trailPos = _pathAt(
              bead.sx,
              sy,
              tx,
              ty,
              sd / len,
              viaRailX: bead.viaRailX,
            );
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

  /// 两段（沿丝线上行 + 14dp 圆角转入针脚）或三段归槽（下方针脚左滑归入丝线 → 上行 → 右拐入位）。
  static Offset _pathAt(
    double sx,
    double sy,
    double tx,
    double ty,
    double s, {
    double? viaRailX,
  }) {
    final t = s.clamp(0.0, 1.0);
    if (sy <= ty) {
      return Offset(_lerp(sx, tx, t), _lerp(sy, ty, t));
    }
    if (viaRailX != null && sx > viaRailX + 4.0 && sy > ty + 4.0) {
      final rx = viaRailX;
      final lh1 = sx - rx;
      final lv = sy - ty;
      final dx2 = tx - rx;
      final lh2 = dx2.abs();
      final dir2 = dx2 >= 0 ? 1.0 : -1.0;
      final r1 = math.min(10.0, math.min(lh1, lv / 2.0));
      final r2 = math.min(14.0, math.min(lh2, lv / 2.0));
      final seg1 = lh1 - r1;
      final arc1 = (math.pi * r1) / 2.0;
      final seg2 = math.max(0.0, lv - r1 - r2);
      final arc2 = (math.pi * r2) / 2.0;
      final seg3 = lh2 - r2;
      final total = seg1 + arc1 + seg2 + arc2 + seg3;
      if (total <= 0.001) return Offset(tx, ty);
      var d = t * total;
      if (d <= seg1) return Offset(sx - d, sy);
      d -= seg1;
      if (d <= arc1 && r1 > 0) {
        final a = d / r1;
        return Offset(rx + r1 - r1 * math.sin(a), sy - r1 + r1 * math.cos(a));
      }
      d -= arc1;
      if (d <= seg2) return Offset(rx, sy - r1 - d);
      d -= seg2;
      if (d <= arc2 && r2 > 0) {
        final a = d / r2;
        return Offset(
          rx + dir2 * (r2 - r2 * math.cos(a)),
          ty + r2 - r2 * math.sin(a),
        );
      }
      d -= arc2;
      return Offset(rx + dir2 * (r2 + d), ty);
    }
    final lv = sy - ty;
    final dx = tx - sx;
    final lh = dx.abs();
    final dir = dx >= 0 ? 1.0 : -1.0;
    final r = math.min(14.0, math.min(lv, lh));
    final arc = (math.pi * r) / 2.0;
    final total = (lv - r) + arc + (lh - r);
    if (total <= 0.001) return Offset(tx, ty);
    var d = t * total;
    if (d <= lv - r) return Offset(sx, sy - d);
    d -= lv - r;
    if (d <= arc && r > 0) {
      final a = d / r;
      return Offset(sx + dir * (r - r * math.cos(a)), ty + r - r * math.sin(a));
    }
    d -= arc;
    return Offset(sx + dir * (r + d), ty);
  }

  static double _pathLen(
    double sx,
    double sy,
    double tx,
    double ty, {
    double? viaRailX,
  }) {
    if (sy <= ty) {
      final dx = tx - sx;
      final dy = ty - sy;
      return math.sqrt(dx * dx + dy * dy);
    }
    if (viaRailX != null && sx > viaRailX + 4.0 && sy > ty + 4.0) {
      final lh1 = sx - viaRailX;
      final lv = sy - ty;
      final lh2 = (tx - viaRailX).abs();
      final r1 = math.min(10.0, math.min(lh1, lv / 2.0));
      final r2 = math.min(14.0, math.min(lh2, lv / 2.0));
      return (lh1 - r1) +
          (math.pi * r1) / 2.0 +
          math.max(0.0, lv - r1 - r2) +
          (math.pi * r2) / 2.0 +
          (lh2 - r2);
    }
    final lv = sy - ty;
    final lh = (tx - sx).abs();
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
