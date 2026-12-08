import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/tool_call_record.dart';
import '../content/content_toolbox.dart';
import '../tools/tool_call_display.dart';
import '../tools/tool_diff.dart';
import '../tools/tool_diff_view.dart';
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
  const TurnStitchRow({
    required this.choreography,
    required this.running,
    required this.stopped,
    required this.failed,
    required this.expanded,
    required this.onToggle,
    required this.animateEntrance,
    this.stitchLandDelaysMs = const {},
    this.stitchKeyFor,
    this.stripKey,
    this.cursorNudge,
    this.showCursor = false,
    this.cursorFadingOut = false,
    this.cursorFadeDelayMs = 0,
    this.onCursorFadeComplete,
    this.onStitchSettled,
    super.key,
  });

  final TurnChoreography choreography;
  final bool running;
  final bool stopped;
  final bool failed;
  final bool expanded;
  final VoidCallback onToggle;
  final bool animateEntrance;

  /// 各针脚 ID 对应的着陆时刻（相对入场排程，毫秒）；未命中表示已落定无需动画。
  final Map<String, int> stitchLandDelaysMs;

  /// 为活跃针脚分配稳定 [GlobalKey]，供飞行珠子逐帧读取目标坐标。
  final GlobalKey Function(String stitchId)? stitchKeyFor;

  /// 针脚条容器 [GlobalKey]，单针尚未布局时的飞行兜底落点。
  final GlobalKey? stripKey;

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
    if (running) return '已收起 ${choreography.foldedItemCount} 条';
    if (stopped) return '已停止';
    if (failed) return '已中断';
    final dur = choreography.totalDuration;
    if (dur != null) return '工作了 ${formatChoreographyDuration(dur)}';
    return '已完成 ${choreography.totalStepCount} 步';
  }

  String get _meta {
    if (running) {
      return choreography.foldedStepCount > 0
          ? '· ${choreography.foldedStepCount} 步'
          : '';
    }
    return '· ${choreography.totalStepCount} 步';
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
        !running &&
        !stopped &&
        (choreography.summaryText.isNotEmpty ||
            choreography.failureNote != null);
    final effectiveShowCursor =
        choreography.foldedStitches.isNotEmpty &&
        (showCursor || running) &&
        !(reduced && !running);
    // 历史已完成且无需珠子追踪/指示针脚淡出时，整条针脚走单 CustomPaint 零开销快速绘制。
    final useStaticStrip =
        !animateEntrance &&
        !running &&
        !effectiveShowCursor &&
        stitchLandDelaysMs.isEmpty;

    return QiaoyueThreadRow(
      topLine: choreography.stitchTopLine,
      bottomLine: expanded
          ? QiaoyueLineTone.thread
          : choreography.stitchBottomLine,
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
            key: const ValueKey('turn-stitch-toggle'),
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
                    child: ConstrainedBox(
                      key: stripKey,
                      constraints: const BoxConstraints(minHeight: 10),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: useStaticStrip
                            ? _StaticStitchStrip(
                                stitches: choreography.foldedStitches,
                                qy: qy,
                              )
                            : Wrap(
                                spacing: 0,
                                runSpacing: 7,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  for (final stitch
                                      in choreography.foldedStitches)
                                    if (animateEntrance &&
                                        !reduced &&
                                        stitchLandDelaysMs.containsKey(
                                          stitch.id,
                                        ))
                                      _AnimatedStitchMark(
                                        key: ValueKey('stitch-${stitch.id}'),
                                        slotKey: stitchKeyFor?.call(stitch.id),
                                        stitch: stitch,
                                        landDelayMs:
                                            stitchLandDelaysMs[stitch.id],
                                        animate: true,
                                        onSettled: onStitchSettled == null
                                            ? null
                                            : () => onStitchSettled!(stitch.id),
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
                  QiaoyueCollapsible.rollingPanel(
                    expanded: showSummary,
                    maintainState: false,
                    builder: (context) => Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (choreography.summaryText.isNotEmpty)
                            Text(
                              choreography.summaryText,
                              style: TextStyle(
                                fontSize: 12,
                                height: 18 / 12,
                                color: qy.ink2,
                              ),
                            ),
                          if (choreography.failureNote != null)
                            Text(
                              choreography.failureNote!,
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
      return SizedBox(width: w + 3.0, height: 1);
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
    return Padding(padding: const EdgeInsets.only(right: 3.0), child: shape);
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

  Widget _buildMarkVisual(QiaoyueColors qy, double slotT) {
    final kind = widget.stitch.kind;
    final targetW = _stitchWidth(kind);
    final targetH = _stitchHeight(kind);
    final w = targetW * slotT;
    final mr = 3.0 * slotT;

    if (kind == StitchKind.gap) {
      return SizedBox(width: w + mr, height: 1);
    }

    Widget shape;
    if (kind == StitchKind.think) {
      shape = Container(
        key: widget.slotKey,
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
        key: widget.slotKey,
        width: w,
        height: targetH,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(2),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.only(right: mr),
      child: shape,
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
        final visual = _buildMarkVisual(qy, slotT);
        final pop = _pop;
        if (pop == null) return visual;

        final popRaw = pop.value;
        if (popRaw <= 0.001) {
          return Opacity(opacity: 0, child: visual);
        }
        // @keyframes pop: 0% { opacity:0; scale(2) } 30% { opacity:1 } 100% { opacity:1; scale(1) }
        final opacity = (popRaw / 0.30).clamp(0.0, 1.0);
        final scale = 2.0 - AppMotion.rollingCurve.transform(popRaw);
        return Opacity(
          opacity: opacity,
          child: Transform.scale(scale: scale, child: visual),
        );
      },
    );
  }
}

/// 针脚条末端的运行中呼吸指示针脚（`.st .c`）：
/// 10×10 茜环呼吸（1.6s）+ 着陆挤压回弹（380ms）+ 回复完成延迟淡出（lastLand + 200ms 后 300ms）。
class _StitchLiveCursor extends StatefulWidget {
  const _StitchLiveCursor({
    this.nudge,
    this.fadingOut = false,
    this.fadeDelayMs = 0,
    this.onFadeComplete,
    super.key,
  });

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
          return Opacity(opacity: opacity, child: dot);
        },
      ),
    );
  }
}

/// 巧月文件改动产出条与横向文件芯片（对标交互原型 `.oc` + `.chips`）。
///
/// 输入：本轮已汇总的 [TurnOutcomeFile] 列表、原始 [records] 与运行态标志。
/// 输出：无结延续丝线 + `已改动/改动 N 个文件  +A −D ›` 标题行 + 横向可滚圆角 `8` 文件芯片；
/// 点击标题或任意芯片可拉起巧月 Diff 底板查看完整语法高亮变更。
class TurnOutcomeBar extends StatelessWidget {
  const TurnOutcomeBar({
    required this.choreography,
    required this.running,
    required this.records,
    required this.animateEntrance,
    required this.hasBelow,
    super.key,
  });

  final TurnChoreography choreography;
  final bool running;
  final Map<String, ToolCallRecord> records;
  final bool animateEntrance;
  final bool hasBelow;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final files = choreography.outcomeFiles;
    if (files.isEmpty) return const SizedBox.shrink();
    final title = '${running ? '已改动' : '改动'} ${files.length} 个文件';

    return QiaoyueThreadRow(
      topLine: QiaoyueLineTone.thread,
      bottomLine: !hasBelow
          ? QiaoyueLineTone.none
          : choreography.outcomeBottomLine == QiaoyueLineTone.accent
          ? QiaoyueLineTone.accent
          : QiaoyueLineTone.thread,
      knot: QiaoyueKnotKind.none,
      animateEntrance: animateEntrance,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            label:
                '$title +${choreography.outcomeAddedTotal} -${choreography.outcomeRemovedTotal}',
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: const ValueKey('turn-outcome-header'),
                borderRadius: AppRadius.innerAll,
                onTap: () => _showDiffSheet(context, initialIndex: 0),
                child: SizedBox(
                  height: 36,
                  child: Row(
                    children: [
                      Icon(LucideIcons.filePen, size: 16, color: qy.ink),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            height: 20 / 13,
                            fontWeight: FontWeight.w500,
                            color: qy.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '+${choreography.outcomeAddedTotal}',
                        style: QiaoyueTypography.mono(
                          fontSize: 12,
                          height: 16,
                          color: qy.addInk,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '−${choreography.outcomeRemovedTotal}',
                        style: QiaoyueTypography.mono(
                          fontSize: 12,
                          height: 16,
                          color: qy.delInk,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(LucideIcons.chevronRight, size: 16, color: qy.ink2),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              primary: false,
              child: Row(
                children: [
                  for (var i = 0; i < files.length; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    _AnimatedOutcomeChip(
                      key: ValueKey('outcome-chip-${files[i].path}'),
                      file: files[i],
                      animate: animateEntrance,
                      onTap: () => _showDiffSheet(context, initialIndex: i),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showDiffSheet(BuildContext context, {required int initialIndex}) {
    showAppOptionSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => _TurnOutcomeDiffSheet(
        files: choreography.outcomeFiles,
        records: records,
        initialIndex: initialIndex,
      ),
    );
  }
}

class _AnimatedOutcomeChip extends StatefulWidget {
  const _AnimatedOutcomeChip({
    required this.file,
    required this.animate,
    required this.onTap,
    super.key,
  });

  final TurnOutcomeFile file;
  final bool animate;
  final VoidCallback onTap;

  @override
  State<_AnimatedOutcomeChip> createState() => _AnimatedOutcomeChipState();
}

class _AnimatedOutcomeChipState extends State<_AnimatedOutcomeChip>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.chipIn,
    value: widget.animate ? 0 : 1,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!widget.animate || AppMotion.reduce(context)) {
      _controller.value = 1;
      _started = true;
    } else if (!_started) {
      _started = true;
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final chip = Material(
      color: qy.code,
      borderRadius: AppRadius.tagAll,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onTap,
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.file.fileName,
                style: QiaoyueTypography.mono(
                  fontSize: 12,
                  height: 16,
                  color: qy.ink,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '+${widget.file.added}',
                style: QiaoyueTypography.mono(
                  fontSize: 12,
                  height: 16,
                  color: qy.addInk,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                '−${widget.file.removed}',
                style: QiaoyueTypography.mono(
                  fontSize: 12,
                  height: 16,
                  color: qy.delInk,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (!widget.animate || AppMotion.reduce(context)) return chip;
    return AnimatedBuilder(
      animation: _controller,
      child: chip,
      builder: (context, child) {
        final raw = _controller.value;
        final opacity = Curves.easeOut.transform((raw * 2.0).clamp(0.0, 1.0));
        final t = AppMotion.bounceCurve.transform(raw);
        return Opacity(
          opacity: opacity,
          child: Transform.translate(
            offset: Offset(10 * (1 - t), 0),
            child: child,
          ),
        );
      },
    );
  }
}

class _TurnOutcomeDiffSheet extends StatefulWidget {
  const _TurnOutcomeDiffSheet({
    required this.files,
    required this.records,
    required this.initialIndex,
  });

  final List<TurnOutcomeFile> files;
  final Map<String, ToolCallRecord> records;
  final int initialIndex;

  @override
  State<_TurnOutcomeDiffSheet> createState() => _TurnOutcomeDiffSheetState();
}

class _TurnOutcomeDiffSheetState extends State<_TurnOutcomeDiffSheet> {
  late int _selected = widget.initialIndex.clamp(0, widget.files.length - 1);

  List<ToolDiffLine> _linesFor(TurnOutcomeFile file) {
    final lines = <ToolDiffLine>[];
    for (var i = 0; i < file.toolCallIds.length; i++) {
      final rec = widget.records[file.toolCallIds[i]];
      if (rec == null) continue;
      final diff = ToolCallDisplay.fromRecord(rec).diff;
      if (diff == null || diff.isEmpty) continue;
      if (lines.isNotEmpty) {
        lines.add(const ToolDiffLine(ToolDiffKind.separator, '⋯'));
      }
      lines.addAll(diff);
    }
    return lines;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final file = widget.files[_selected];
    final lines = _linesFor(file);
    final diffText = lines.map((l) => l.display).join('\n');

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.78,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.page,
            0,
            AppSpacing.page,
            AppSpacing.l,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '改动 ${widget.files.length} 个文件',
                      style: QiaoyueTypography.serif(
                        fontSize: 18,
                        height: 26,
                        color: qy.ink,
                      ),
                    ),
                  ),
                  if (diffText.isNotEmpty)
                    IconButton(
                      tooltip: '复制差异',
                      onPressed: () {
                        copyContentText(context, diffText);
                      },
                      icon: Icon(LucideIcons.copy, size: 18, color: qy.ink2),
                    ),
                ],
              ),
              if (widget.files.length > 1) ...[
                const SizedBox(height: AppSpacing.s),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < widget.files.length; i++) ...[
                        if (i > 0) const SizedBox(width: 6),
                        Material(
                          color: i == _selected ? qy.track : qy.code,
                          shape: RoundedRectangleBorder(
                            borderRadius: AppRadius.tagAll,
                            side: BorderSide(
                              color: i == _selected
                                  ? qy.ink
                                  : Colors.transparent,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => setState(() => _selected = i),
                            child: Container(
                              height: 32,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              alignment: Alignment.center,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    widget.files[i].fileName,
                                    style: QiaoyueTypography.mono(
                                      fontSize: 12,
                                      height: 16,
                                      color: qy.ink,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    '+${widget.files[i].added}',
                                    style: QiaoyueTypography.mono(
                                      fontSize: 12,
                                      height: 16,
                                      color: qy.addInk,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    '−${widget.files[i].removed}',
                                    style: QiaoyueTypography.mono(
                                      fontSize: 12,
                                      height: 16,
                                      color: qy.delInk,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.m),
              Flexible(
                child: Container(
                  decoration: BoxDecoration(
                    color: qy.code,
                    borderRadius: AppRadius.innerAll,
                    border: Border.all(color: qy.line),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        height: 32,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        alignment: Alignment.centerLeft,
                        child: Row(
                          children: [
                            Text(
                              file.fileName,
                              style: QiaoyueTypography.mono(
                                fontSize: 12,
                                height: 18,
                                fontWeight: FontWeight.w600,
                                color: qy.ink,
                              ),
                            ),
                            if (file.directory.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  file.directory,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: QiaoyueTypography.mono(
                                    fontSize: 12,
                                    height: 18,
                                    color: qy.ink2,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const QiaoyueDashedDivider(),
                      if (lines.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(AppSpacing.m),
                          child: Text(
                            '无差异明细',
                            style: TextStyle(fontSize: 13, color: qy.ink2),
                          ),
                        )
                      else
                        Flexible(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: ToolDiffView(
                              lines: lines,
                              language: _detectLang(file.path),
                            ),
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
    );
  }

  static String? _detectLang(String path) {
    final dot = path.lastIndexOf('.');
    if (dot < 0 || dot == path.length - 1) return null;
    return switch (path.substring(dot + 1).toLowerCase()) {
      'py' => 'python',
      'dart' => 'dart',
      'js' || 'jsx' => 'javascript',
      'ts' || 'tsx' => 'typescript',
      'yaml' || 'yml' => 'yaml',
      'json' => 'json',
      'kt' => 'kotlin',
      'sh' || 'bash' => 'bash',
      _ => null,
    };
  }
}
