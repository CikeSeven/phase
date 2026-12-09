import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import 'choreography_primitives.dart';
import 'qiaoyue_thread_rail.dart';
import 'turn_choreography.dart';

/// 巧月针脚汇总行（对标滚动窗口编排原型 `.r-stitch` + `.st` + `.late` + `.c`）。
///
/// 输入：编排模型 [choreography]、运行/停止/失败态、展开态、每针着陆延迟 [stitchLandDelaysMs]、
/// 针位 Key 查询回调 [stitchKeyFor]、指示针脚挤压信号 [cursorNudge] 与收尾淡出参数。
/// 输出：双叠菱形结 + 「已收起 N 条 · M 步」（运行中）或「工作了 X 秒 · M 步」（完成）标题行 +
/// 多行可换行针脚条 + 完成态分类摘要；历史已完成回合自动走单 `CustomPaint` 零开销快速绘制路径。
/// 副作用：活跃回合单针在着陆前 `170ms` 用 `300ms` 撑开占位、着陆瞬间 `420ms` 缩放 `2 → 1` 弹出；
/// 指示针脚响应着陆挤压 `380ms` 并在回复完成最后落位 `200ms` 后 `300ms` 淡出。
class TurnStitchRow extends StatelessWidget {
  TurnStitchRow({
    required TurnChoreography choreography,
    required this.running,
    required this.stopped,
    required this.failed,
    required this.expanded,
    required this.onToggle,
    required this.animateEntrance,
    this.toggleKey = const ValueKey('turn-stitch-toggle'),
    this.stitchLandDelaysMs = const {},
    this.stitchKeyFor,
    this.stripKey,
    this.cursorKey,
    this.cursorNudge,
    this.showCursor = false,
    this.cursorFadingOut = false,
    this.cursorFadeDelayMs = 0,
    this.onCursorFadeComplete,
    this.onStitchSettled,
    this.hideStitches = false,
    super.key,
  }) : foldedStitches = choreography.foldedStitches,
       foldedItemCount = choreography.foldedItemCount,
       foldedStepCount = choreography.foldedStepCount,
       totalStepCount = choreography.totalStepCount,
       totalDuration = choreography.totalDuration,
       summaryText = choreography.summaryText,
       failureNote = choreography.failureNote,
       stitchTopLine = choreography.stitchTopLine,
       stitchBottomLine = choreography.stitchBottomLine;

  /// 为按正文切分的单个阶段构建针脚汇总行。
  TurnStitchRow.stage({
    required TurnStage stage,
    required this.running,
    required this.stopped,
    required this.failed,
    required this.expanded,
    required this.onToggle,
    required this.animateEntrance,
    this.toggleKey = const ValueKey('turn-stitch-toggle'),
    this.stitchLandDelaysMs = const {},
    this.stitchKeyFor,
    this.stripKey,
    this.cursorKey,
    this.cursorNudge,
    this.showCursor = false,
    this.cursorFadingOut = false,
    this.cursorFadeDelayMs = 0,
    this.onCursorFadeComplete,
    this.onStitchSettled,
    this.hideStitches = false,
    super.key,
  }) : foldedStitches = stage.foldedStitches,
       foldedItemCount = stage.foldedItemCount,
       foldedStepCount = stage.foldedStepCount,
       totalStepCount = stage.totalStepCount,
       totalDuration = stage.duration,
       summaryText = stage.summaryText,
       failureNote = stage.failureNote,
       stitchTopLine = stage.stitchTopLine,
       stitchBottomLine = stage.stitchBottomLine;

  final List<TurnStitch> foldedStitches;
  final int foldedItemCount;
  final int foldedStepCount;
  final int totalStepCount;
  final Duration? totalDuration;
  final String summaryText;
  final String? failureNote;
  final QiaoyueLineTone stitchTopLine;
  final QiaoyueLineTone stitchBottomLine;

  final bool running;
  final bool stopped;
  final bool failed;
  final bool expanded;
  final VoidCallback onToggle;
  final bool animateEntrance;
  final Key toggleKey;

  /// 针脚整体起飞迁移到顶部总针脚行时，在原分段退场收起期间透明占位避免双重残影。
  final bool hideStitches;

  /// 各针脚 ID 对应的着陆时刻（相对入场排程，毫秒）；未命中表示已落定无需动画。
  final Map<String, int> stitchLandDelaysMs;

  /// 为活跃针脚分配稳定 [GlobalKey]，供飞行珠子逐帧读取目标坐标。
  final GlobalKey Function(String stitchId)? stitchKeyFor;

  /// 针脚条容器 [GlobalKey]，用于计算针脚条基线及兜底落点。
  final GlobalKey? stripKey;

  /// 末尾呼吸指示针脚 [GlobalKey]，单针尚未布局时的兜底落点。
  final GlobalKey? cursorKey;

  /// 每次珠子飞行到达 `66%` 时通知指示针脚播放一次 `380ms` 挤压回弹。
  final Listenable? cursorNudge;

  /// 是否在针脚条末尾渲染运行中呼吸指示针脚（运行中或收尾淡出期间为 true）。
  final bool showCursor;

  /// 回复完成后进入延迟淡出阶段。
  final bool cursorFadingOut;

  /// 淡出前等待时长（最后落位时刻 + `200ms`）。
  final int cursorFadeDelayMs;

  /// 指示针脚淡出完成后的回调，便于上层卸载动态控制器切回静态绘制。
  final VoidCallback? onCursorFadeComplete;

  /// 单针落位弹入完成后回调，供上层回收着陆延迟表与 GlobalKey。
  final ValueChanged<String>? onStitchSettled;

  String get _title {
    if (running) return '已收起 $foldedItemCount 条';
    if (stopped) return '已停止';
    if (failed) return '已中断';
    final dur = totalDuration;
    if (totalStepCount == 0) {
      if (dur != null) return '已思考 ${formatChoreographyDuration(dur)}';
      return '已思考';
    }
    if (dur != null) return '工作了 ${formatChoreographyDuration(dur)}';
    return '已完成 $totalStepCount 步';
  }

  String get _meta {
    if (running) {
      return foldedStepCount > 0 ? '· $foldedStepCount 步' : '';
    }
    if (totalStepCount <= 0) return '';
    return '· $totalStepCount 步';
  }

  String get _semanticsLabel {
    final cleanedMeta = _meta.replaceFirst(RegExp(r'^·\s*'), '');
    if (cleanedMeta.isEmpty) return _title;
    return '$_title，$cleanedMeta';
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final showSummary =
        !running && !stopped && (summaryText.isNotEmpty || failureNote != null);
    final effectiveShowCursor =
        foldedStitches.isNotEmpty &&
        (showCursor || running) &&
        !(reduced && !running);
    // 历史已完成且无需珠子追踪/指示针脚淡出时，整条针脚走单 CustomPaint 零开销快速绘制。
    final useStaticStrip =
        !animateEntrance &&
        !running &&
        !effectiveShowCursor &&
        stitchLandDelaysMs.isEmpty;

    return QiaoyueThreadRow(
      topLine: stitchTopLine,
      bottomLine: expanded ? QiaoyueLineTone.thread : stitchBottomLine,
      knot: QiaoyueKnotKind.toolDone,
      knotY: 18,
      stacked: true,
      animateEntrance: false,
      child: Semantics(
        button: true,
        expanded: expanded,
        label: _semanticsLabel,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: toggleKey,
            borderRadius: AppRadius.innerAll,
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 28),
                    child: Row(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  _title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    height: 20 / 13,
                                    fontWeight: FontWeight.w500,
                                    color: qy.ink,
                                    fontFeatures:
                                        QiaoyueTypography.tabularFeatures,
                                  ),
                                ),
                              ),
                              if (_meta.isNotEmpty) ...[
                                const SizedBox(width: 6),
                                Flexible(
                                  flex: 0,
                                  child: Text(
                                    _meta,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: QiaoyueTypography.mono(
                                      fontSize: 12,
                                      height: 20,
                                      color: qy.ink2,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        AnimatedRotation(
                          turns: expanded ? 0.5 : 0.0,
                          duration: reduced
                              ? Duration.zero
                              : AppMotion.chevronBounce,
                          curve: AppMotion.rollingCurve,
                          child: Icon(
                            LucideIcons.chevronDown,
                            size: 16,
                            color: qy.ink2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  ExcludeSemantics(
                    child: Opacity(
                      opacity: hideStitches ? 0.0 : 1.0,
                      child: ConstrainedBox(
                        key: stripKey,
                        constraints: const BoxConstraints(minHeight: 10),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: useStaticStrip
                              ? _StaticStitchStrip(
                                  stitches: foldedStitches,
                                  qy: qy,
                                )
                              : Wrap(
                                  spacing: 0,
                                  runSpacing: 7,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    for (final stitch in foldedStitches)
                                      if (animateEntrance &&
                                          !reduced &&
                                          stitchLandDelaysMs.containsKey(
                                            stitch.id,
                                          ))
                                        _AnimatedStitchMark(
                                          key: ValueKey('stitch-${stitch.id}'),
                                          slotKey: stitchKeyFor?.call(
                                            stitch.id,
                                          ),
                                          stitch: stitch,
                                          landDelayMs:
                                              stitchLandDelaysMs[stitch.id],
                                          animate: true,
                                          onSettled: onStitchSettled == null
                                              ? null
                                              : () =>
                                                    onStitchSettled!(stitch.id),
                                        )
                                      else
                                        _StaticStitchMark(
                                          key: ValueKey('stitch-${stitch.id}'),
                                          stitch: stitch,
                                          qy: qy,
                                        ),
                                    if (effectiveShowCursor)
                                      _StitchLiveCursor(
                                        key: const ValueKey('stitch-cur'),
                                        anchorKey: cursorKey,
                                        nudge: cursorNudge,
                                        fadingOut: cursorFadingOut,
                                        fadeDelayMs: cursorFadeDelayMs,
                                        onFadeComplete: onCursorFadeComplete,
                                      ),
                                  ],
                                ),
                        ),
                      ),
                    ),
                  ),
                  QiaoyueCollapsible.rollingPanel(
                    expanded: showSummary,
                    maintainState: false,
                    builder: (context) => Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (summaryText.isNotEmpty)
                            Text(
                              summaryText,
                              style: TextStyle(
                                fontSize: 12,
                                height: 18 / 12,
                                color: qy.ink2,
                              ),
                            ),
                          if (failureNote != null)
                            Text(
                              failureNote!,
                              style: TextStyle(
                                fontSize: 12,
                                height: 18 / 12,
                                color: qy.ink2,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 按与静态/动态针脚条一致的折行排版规则，计算每颗非间隔针脚在针脚条容器内的局部中心坐标。
///
/// 供大轮完全结束触发针脚迁移时，零 GlobalKey 精确读取各历史分段针脚条中每一针的屏幕起点。
Map<String, Offset> computeStitchLocalCenters(
  List<TurnStitch> stitches,
  double maxWidth,
) {
  final centers = <String, Offset>{};
  if (stitches.isEmpty) return centers;
  final effectiveMaxW = maxWidth.isFinite && maxWidth > 0
      ? maxWidth
      : double.infinity;
  const marginRight = 3.0;
  const runSpacing = 7.0;
  const rowHeight = 6.0;

  var x = 0.0;
  var y = 0.0;
  for (final s in stitches) {
    final w = _stitchWidth(s.kind);
    final itemW = w + marginRight;
    if (x > 0 && x + itemW > effectiveMaxW + 0.5) {
      x = 0;
      y += rowHeight + runSpacing;
    }
    if (!s.isGap) {
      centers[s.id] = Offset(x + w / 2, y + rowHeight / 2);
    }
    x += itemW;
  }
  return centers;
}

double _stitchWidth(StitchKind kind) => switch (kind) {
  StitchKind.think => 6.0,
  StitchKind.read => 6.0,
  StitchKind.gap => 4.0,
  _ => 12.0,
};

double _stitchHeight(StitchKind kind) => switch (kind) {
  StitchKind.think => 6.0,
  StitchKind.gap => 1.0,
  _ => 3.0,
};

/// 历史已完成回合的静态针脚条：整行 50–200 针合并为单个 [CustomPaint]，零子 Widget 与零控制器。
class _StaticStitchStrip extends StatelessWidget {
  const _StaticStitchStrip({required this.stitches, required this.qy});

  final List<TurnStitch> stitches;
  final QiaoyueColors qy;

  static const double _marginRight = 3.0;
  static const double _runSpacing = 7.0;
  static const double _rowHeight = 6.0;

  @override
  Widget build(BuildContext context) {
    if (stitches.isEmpty) return const SizedBox(height: 10);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth.isFinite && constraints.maxWidth > 0
            ? constraints.maxWidth
            : double.infinity;
        var x = 0.0;
        var rows = 1;
        for (final s in stitches) {
          final itemW = _stitchWidth(s.kind) + _marginRight;
          if (x > 0 && x + itemW > maxW) {
            rows++;
            x = itemW;
          } else {
            x += itemW;
          }
        }
        final totalHeight = math.max(
          10.0,
          rows * _rowHeight + (rows - 1) * _runSpacing,
        );
        return CustomPaint(
          size: Size(maxW.isFinite ? maxW : x, totalHeight),
          painter: _StaticStitchStripPainter(stitches: stitches, qy: qy),
        );
      },
    );
  }
}

class _StaticStitchStripPainter extends CustomPainter {
  const _StaticStitchStripPainter({required this.stitches, required this.qy});

  final List<TurnStitch> stitches;
  final QiaoyueColors qy;

  static const double _marginRight = 3.0;
  static const double _runSpacing = 7.0;
  static const double _rowHeight = 6.0;

  @override
  void paint(Canvas canvas, Size size) {
    final maxW = size.width;
    var x = 0.0;
    var y = 0.0;
    final fillPaint = Paint()..style = PaintingStyle.fill;
    final strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = qy.stitchCircle;

    for (final s in stitches) {
      final w = _stitchWidth(s.kind);
      final h = _stitchHeight(s.kind);
      final itemW = w + _marginRight;
      if (x > 0 && x + itemW > maxW + 0.5) {
        x = 0;
        y += _rowHeight + _runSpacing;
      }
      final cy = y + _rowHeight / 2;
      if (s.kind == StitchKind.think) {
        canvas.drawCircle(Offset(x + w / 2, cy), (w - 1.5) / 2, strokePaint);
      } else if (s.kind != StitchKind.gap) {
        fillPaint.color = switch (s.kind) {
          StitchKind.read => qy.stitch,
          StitchKind.act => qy.ink2,
          StitchKind.edit => qy.ink,
          StitchKind.fail => qy.err,
          StitchKind.mute => qy.dashed,
          _ => qy.stitch,
        };
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x, cy - h / 2, w, h),
            const Radius.circular(2),
          ),
          fillPaint,
        );
      }
      x += itemW;
    }
  }

  @override
  bool shouldRepaint(_StaticStitchStripPainter old) =>
      old.qy != qy ||
      old.stitches.length != stitches.length ||
      !identical(old.stitches, stitches);
}

/// 活跃回合中已落定的静态单针：无 Ticker、无 GlobalKey、无状态，保证百针长轮 O(1) 动画开销。
/// 统一固定行高 6dp，与 [_StaticStitchStrip] 的 `_rowHeight` 对齐，避免淡出切换静态条时跳高。
class _StaticStitchMark extends StatelessWidget {
  const _StaticStitchMark({required this.stitch, required this.qy, super.key});

  final TurnStitch stitch;
  final QiaoyueColors qy;

  @override
  Widget build(BuildContext context) {
    final kind = stitch.kind;
    final w = _stitchWidth(kind);
    final h = _stitchHeight(kind);
    if (kind == StitchKind.gap) {
      return SizedBox(width: w + 3.0, height: 6.0);
    }
    final Widget shape;
    if (kind == StitchKind.think) {
      shape = Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: qy.stitchCircle, width: 1.5),
        ),
      );
    } else {
      final color = switch (kind) {
        StitchKind.read => qy.stitch,
        StitchKind.act => qy.ink2,
        StitchKind.edit => qy.ink,
        StitchKind.fail => qy.err,
        StitchKind.mute => qy.dashed,
        _ => qy.stitch,
      };
      shape = Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(2),
        ),
      );
    }
    return SizedBox(
      height: 6.0,
      child: Padding(
        padding: const EdgeInsets.only(right: 3.0),
        child: Center(widthFactor: 1.0, child: shape),
      ),
    );
  }
}

/// 活跃回合的单针占位与着陆弹入（对应原型 `.st .late` 的 `@keyframes slot` + `@keyframes pop`）。
class _AnimatedStitchMark extends StatefulWidget {
  const _AnimatedStitchMark({
    required this.stitch,
    required this.animate,
    this.slotKey,
    this.landDelayMs,
    this.onSettled,
    super.key,
  });

  final TurnStitch stitch;
  final bool animate;
  final GlobalKey? slotKey;
  final int? landDelayMs;
  final VoidCallback? onSettled;

  @override
  State<_AnimatedStitchMark> createState() => _AnimatedStitchMarkState();
}

class _AnimatedStitchMarkState extends State<_AnimatedStitchMark>
    with TickerProviderStateMixin {
  AnimationController? _slot;
  AnimationController? _pop;
  Timer? _slotTimer;
  Timer? _popTimer;
  bool _started = false;
  bool _reduced = false;
  bool _settledNotified = false;

  bool get _needsLateAnim => widget.animate && widget.landDelayMs != null;

  @override
  void initState() {
    super.initState();
    if (_needsLateAnim) {
      _slot = AnimationController(vsync: this, duration: AppMotion.stitchSlot)
        ..addStatusListener(_checkSettled);
      if (!widget.stitch.isGap) {
        _pop = AnimationController(vsync: this, duration: AppMotion.stitchPop)
          ..addStatusListener(_checkSettled);
      }
    }
  }

  void _checkSettled(AnimationStatus status) {
    if (status != AnimationStatus.completed || _settledNotified || !mounted) {
      return;
    }
    final slotDone = _slot == null || _slot!.isCompleted;
    final popDone = _pop == null || _pop!.isCompleted;
    if (slotDone && popDone) {
      _settledNotified = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onSettled?.call();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced || !TickerMode.valuesOf(context).enabled) {
      _cancelTimers();
      _slot?.value = 1;
      _pop?.value = 1;
      _started = true;
      return;
    }
    if (!_started && _slot != null) {
      _started = true;
      final landMs = widget.landDelayMs ?? 0;
      final slotDelayMs = math.max(
        0,
        landMs - AppMotion.stitchSlotLead.inMilliseconds,
      );
      if (slotDelayMs <= 0) {
        _slot!.forward();
      } else {
        _slotTimer = Timer(Duration(milliseconds: slotDelayMs), () {
          if (mounted) _slot?.forward();
        });
      }
      if (_pop != null) {
        if (landMs <= 0) {
          _pop!.forward();
        } else {
          _popTimer = Timer(Duration(milliseconds: landMs), () {
            if (mounted) _pop?.forward();
          });
        }
      }
    }
  }

  void _cancelTimers() {
    _slotTimer?.cancel();
    _slotTimer = null;
    _popTimer?.cancel();
    _popTimer = null;
  }

  @override
  void dispose() {
    _cancelTimers();
    _slot
      ?..removeStatusListener(_checkSettled)
      ..dispose();
    _pop
      ?..removeStatusListener(_checkSettled)
      ..dispose();
    super.dispose();
  }

  Widget _buildMarkVisual(
    QiaoyueColors qy,
    double slotT, {
    double opacity = 1.0,
    double scale = 1.0,
  }) {
    final kind = widget.stitch.kind;
    final targetW = _stitchWidth(kind);
    final targetH = _stitchHeight(kind);
    final w = targetW * slotT;
    final mr = 3.0 * slotT;

    if (kind == StitchKind.gap) {
      return SizedBox(width: w + mr, height: 6.0);
    }

    Widget shape;
    if (kind == StitchKind.think) {
      shape = Container(
        width: w,
        height: targetH,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: qy.stitchCircle, width: 1.5 * slotT),
        ),
      );
    } else {
      final color = switch (kind) {
        StitchKind.read => qy.stitch,
        StitchKind.act => qy.ink2,
        StitchKind.edit => qy.ink,
        StitchKind.fail => qy.err,
        StitchKind.mute => qy.dashed,
        _ => qy.stitch,
      };
      shape = Container(
        width: w,
        height: targetH,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(2),
        ),
      );
    }

    if (scale != 1.0) {
      shape = Transform.scale(scale: scale, child: shape);
    }
    if (opacity < 1.0) {
      shape = Opacity(opacity: opacity, child: shape);
    }

    // 将 slotKey 挂在未缩放的占位盒上，避免着陆弹入缩放（2 → 1）偏移锚点坐标。
    return SizedBox(
      height: 6.0,
      child: Padding(
        padding: EdgeInsets.only(right: mr),
        child: Center(
          widthFactor: 1.0,
          child: SizedBox(
            key: widget.slotKey,
            width: w,
            height: targetH,
            child: shape,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    if (_slot == null || _reduced) {
      return _buildMarkVisual(qy, 1.0);
    }

    final listenable = _pop == null
        ? _slot! as Listenable
        : Listenable.merge([_slot!, _pop!]);

    return AnimatedBuilder(
      animation: listenable,
      builder: (context, _) {
        final slotT = AppMotion.rollingCurve.transform(_slot!.value);
        final pop = _pop;
        if (pop == null) return _buildMarkVisual(qy, slotT);

        final popRaw = pop.value;
        if (popRaw <= 0.001) {
          return _buildMarkVisual(qy, slotT, opacity: 0.0);
        }
        // @keyframes pop: 0% { opacity:0; scale(2) } 30% { opacity:1 } 100% { opacity:1; scale(1) }
        final opacity = (popRaw / 0.30).clamp(0.0, 1.0);
        final scale = 2.0 - AppMotion.rollingCurve.transform(popRaw);
        return _buildMarkVisual(qy, slotT, opacity: opacity, scale: scale);
      },
    );
  }
}

/// 针脚条末端的运行中呼吸指示针脚（`.st .c`）：
/// 10×10 茜环呼吸（1.6s）+ 着陆挤压回弹（380ms）+ 回复完成延迟淡出（lastLand + 200ms 后 300ms）。
class _StitchLiveCursor extends StatefulWidget {
  const _StitchLiveCursor({
    this.anchorKey,
    this.nudge,
    this.fadingOut = false,
    this.fadeDelayMs = 0,
    this.onFadeComplete,
    super.key,
  });

  final GlobalKey? anchorKey;
  final Listenable? nudge;
  final bool fadingOut;
  final int fadeDelayMs;
  final VoidCallback? onFadeComplete;

  @override
  State<_StitchLiveCursor> createState() => _StitchLiveCursorState();
}

class _StitchLiveCursorState extends State<_StitchLiveCursor>
    with TickerProviderStateMixin {
  AnimationController? _breathe;
  AnimationController? _nudgeCtrl;
  AnimationController? _fadeCtrl;
  Timer? _fadeTimer;
  bool _reduced = false;
  bool _fadeScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.nudge?.addListener(_onNudge);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    _syncAnimations();
  }

  @override
  void didUpdateWidget(covariant _StitchLiveCursor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nudge != widget.nudge) {
      oldWidget.nudge?.removeListener(_onNudge);
      widget.nudge?.addListener(_onNudge);
    }
    if (widget.fadingOut != oldWidget.fadingOut ||
        widget.fadeDelayMs != oldWidget.fadeDelayMs) {
      _fadeScheduled = false;
    }
    _syncAnimations();
  }

  void _onNudge() {
    if (!mounted || _reduced || !TickerMode.valuesOf(context).enabled) return;
    _nudgeCtrl ??= AnimationController(
      vsync: this,
      duration: AppMotion.cursorNudge,
    );
    _nudgeCtrl!.forward(from: 0);
  }

  void _syncAnimations() {
    final tickersOn = !_reduced && TickerMode.valuesOf(context).enabled;
    if (tickersOn) {
      _breathe ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1600),
      );
      if (!_breathe!.isAnimating) _breathe!.repeat(reverse: true);
    } else {
      _breathe?.stop();
    }

    if (widget.fadingOut && !_fadeScheduled) {
      _fadeScheduled = true;
      _fadeTimer?.cancel();
      if (_reduced) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onFadeComplete?.call();
        });
        return;
      }
      _fadeCtrl ??= AnimationController(
        vsync: this,
        duration: AppMotion.cursorFadeOut,
        value: 1.0,
      );
      final delay = math.max(0, widget.fadeDelayMs);
      void startFade() {
        if (!mounted) return;
        _fadeCtrl!.animateBack(0.0, curve: Curves.easeOut).whenComplete(() {
          if (mounted) widget.onFadeComplete?.call();
        });
      }

      if (delay <= 0) {
        startFade();
      } else {
        _fadeTimer = Timer(Duration(milliseconds: delay), startFade);
      }
    } else if (!widget.fadingOut) {
      _fadeTimer?.cancel();
      _fadeTimer = null;
      _fadeScheduled = false;
      _fadeCtrl?.value = 1.0;
    }
  }

  @override
  void dispose() {
    widget.nudge?.removeListener(_onNudge);
    _fadeTimer?.cancel();
    _breathe?.dispose();
    _nudgeCtrl?.dispose();
    _fadeCtrl?.dispose();
    super.dispose();
  }

  /// 对齐原型 `nudgeCursor` 三段挤压回弹关键帧：
  /// 0% (0, 1, 1) -> 28% (+2, .68, 1.16) -> 62% (-1, 1.08, .95) -> 100% (0, 1, 1)。
  static ({double dx, double sx, double sy}) _sampleNudge(double raw) {
    final t = AppMotion.rollingCurve.transform(raw.clamp(0.0, 1.0));
    if (t <= 0.28) {
      final k = t / 0.28;
      return (dx: 2.0 * k, sx: 1.0 - 0.32 * k, sy: 1.0 + 0.16 * k);
    }
    if (t <= 0.62) {
      final k = (t - 0.28) / 0.34;
      return (dx: 2.0 - 3.0 * k, sx: 0.68 + 0.40 * k, sy: 1.16 - 0.21 * k);
    }
    final k = (t - 0.62) / 0.38;
    return (dx: -1.0 + 1.0 * k, sx: 1.08 - 0.08 * k, sy: 0.95 + 0.05 * k);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final listenable = Listenable.merge([?_breathe, ?_nudgeCtrl, ?_fadeCtrl]);

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: listenable,
        builder: (context, _) {
          final opacity = _fadeCtrl?.value ?? 1.0;
          if (opacity <= 0.005) return const SizedBox.shrink();
          final pulse = _breathe == null
              ? 0.5
              : Curves.easeInOut.transform(_breathe!.value);
          final spread = 2.0 + pulse * 2.0;

          final nudgeVal = _nudgeCtrl?.value ?? 0.0;
          final isNudging =
              _nudgeCtrl != null && _nudgeCtrl!.isAnimating && nudgeVal > 0;
          final n = isNudging
              ? _sampleNudge(nudgeVal)
              : (dx: 0.0, sx: 1.0, sy: 1.0);

          Widget dot = Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: qy.bg,
              border: Border.all(color: qy.accent, width: 2.0),
              boxShadow: [BoxShadow(color: qy.halo, spreadRadius: spread)],
            ),
          );
          if (isNudging) {
            dot = Transform(
              alignment: Alignment.center,
              transform: Matrix4.translationValues(n.dx, 0, 0)
                ..scaleByDouble(n.sx, n.sy, 1, 1),
              child: dot,
            );
          }
          // 布局行高锁定为 6dp（与针脚行静态条 `_rowHeight` 一致），视觉上仍完整绘制 10×10 茜环与呼吸晕，
          // 避免指示针脚淡出切换静态条时产生 4dp 延迟跳动。
          return SizedBox(
            key: widget.anchorKey,
            width: 10,
            height: 6,
            child: OverflowBox(
              minWidth: 10,
              maxWidth: 10,
              minHeight: 10,
              maxHeight: 10,
              child: Opacity(opacity: opacity, child: dot),
            ),
          );
        },
      ),
    );
  }
}
