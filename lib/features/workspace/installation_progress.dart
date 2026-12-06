import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';

/// 巧月纵向丝线步骤进度（严格对应 Set-Workspace-Install.dc.html）：
/// 已完成用柔茜小菱形，进行中用茜红菱形配光晕，待进行用空心圆。
class InstallationProgress extends StatefulWidget {
  const InstallationProgress({
    super.key,
    required this.title,
    required this.steps,
    required this.current,
    required this.description,
    this.detail,
    this.lines = const [],
    this.startedAt,
    this.updatedAt,
    this.running = true,
  });

  final String title;
  final List<String> steps;
  final int current;
  final String description;
  final String? detail;
  final List<String> lines;
  final DateTime? startedAt;
  final DateTime? updatedAt;
  final bool running;

  @override
  State<InstallationProgress> createState() => _InstallationProgressState();
}

class _InstallationProgressState extends State<InstallationProgress> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _updateTimer();
  }

  @override
  void didUpdateWidget(InstallationProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.running != widget.running ||
        oldWidget.startedAt != widget.startedAt) {
      _updateTimer();
    }
  }

  void _updateTimer() {
    _timer?.cancel();
    if (widget.running && widget.startedAt != null) {
      _timer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => setState(() {}),
      );
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final now = DateTime.now();
    final silence = now.difference(widget.updatedAt ?? widget.startedAt ?? now);
    final safeCurrent = widget.steps.isEmpty
        ? 0
        : widget.current.clamp(0, widget.steps.length - 1);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            '${widget.title} · 第 ${safeCurrent + 1} 步，共 ${widget.steps.length} 步'
            '${widget.running ? '' : ' · 已停止'}',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: qy.ink2,
              fontFeatures: QiaoyueTypography.tabularFeatures,
            ),
          ),
        ),
        for (var i = 0; i < widget.steps.length; i++)
          _InstallThreadStep(
            label: widget.steps[i],
            subtitle: i == safeCurrent
                ? [
                    widget.description,
                    if (widget.detail != null) widget.detail!,
                  ].join(' · ')
                : null,
            state: i < safeCurrent
                ? _StepState.done
                : i == safeCurrent
                ? (widget.running ? _StepState.active : _StepState.stopped)
                : _StepState.pending,
            isFirst: i == 0,
            isLast: i == widget.steps.length - 1,
            topLineColor: i == 0
                ? Colors.transparent
                : i <= safeCurrent
                ? (i == safeCurrent && widget.running ? qy.accent : qy.thread)
                : qy.line,
            bottomLineColor: i == widget.steps.length - 1
                ? Colors.transparent
                : i < safeCurrent
                ? (i == safeCurrent - 1 && widget.running
                      ? qy.accent
                      : qy.thread)
                : qy.line,
          ),
        if (widget.running && widget.startedAt != null) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Text(
              '本步骤已用 ${_duration(now.difference(widget.startedAt!))}'
              ' · ${widget.updatedAt == null ? '等待进度' : '${silence.inSeconds} 秒前更新'}',
              style: TextStyle(
                fontSize: 12,
                color: qy.ink2,
                fontFeatures: QiaoyueTypography.tabularFeatures,
              ),
            ),
          ),
          if (silence.inSeconds >= 20)
            Padding(
              padding: const EdgeInsets.only(left: 4, top: 4),
              child: Text(
                '暂时没有新进度，可能在等待网络或处理文件；这不代表已经完成，可取消后重试。',
                style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
              ),
            ),
        ],
        if (widget.lines.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: qy.code,
              borderRadius: AppRadius.innerAll,
              border: Border.all(color: qy.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '最近输出',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: qy.ink2,
                  ),
                ),
                const SizedBox(height: 4),
                for (final line in widget.lines)
                  Text(
                    line,
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 17,
                      color: qy.ink3,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  String _duration(Duration value) =>
      '${value.inMinutes}:${(value.inSeconds % 60).toString().padLeft(2, '0')}';
}

enum _StepState { done, active, stopped, pending }

class _InstallThreadStep extends StatefulWidget {
  const _InstallThreadStep({
    required this.label,
    required this.subtitle,
    required this.state,
    required this.isFirst,
    required this.isLast,
    required this.topLineColor,
    required this.bottomLineColor,
  });

  final String label;
  final String? subtitle;
  final _StepState state;
  final bool isFirst;
  final bool isLast;
  final Color topLineColor;
  final Color bottomLineColor;

  @override
  State<_InstallThreadStep> createState() => _InstallThreadStepState();
}

class _InstallThreadStepState extends State<_InstallThreadStep>
    with SingleTickerProviderStateMixin {
  AnimationController? _breathe;

  void _sync() {
    final animate =
        widget.state == _StepState.active &&
        !AppMotion.reduce(context) &&
        TickerMode.valuesOf(context).enabled;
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
  void didUpdateWidget(covariant _InstallThreadStep oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) _sync();
  }

  @override
  void dispose() {
    _breathe?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return CustomPaint(
      painter: _InstallStepPainter(
        state: widget.state,
        topLineColor: widget.topLineColor,
        bottomLineColor: widget.bottomLineColor,
        threadColor: qy.thread,
        accentColor: qy.accent,
        haloColor: qy.halo,
        errColor: qy.err,
        line2Color: qy.outline,
        surfaceColor: qy.surface,
        breathe: _breathe,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(30, 7, 0, 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.label,
              style: TextStyle(
                fontSize: 14,
                height: 22 / 14,
                fontWeight: widget.state == _StepState.active
                    ? FontWeight.w600
                    : FontWeight.w500,
                color: widget.state == _StepState.pending
                    ? qy.ink2
                    : widget.state == _StepState.stopped
                    ? qy.err
                    : qy.ink,
              ),
            ),
            if (widget.subtitle != null && widget.subtitle!.isNotEmpty)
              Text(
                widget.subtitle!,
                style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
              ),
          ],
        ),
      ),
    );
  }
}

class _InstallStepPainter extends CustomPainter {
  const _InstallStepPainter({
    required this.state,
    required this.topLineColor,
    required this.bottomLineColor,
    required this.threadColor,
    required this.accentColor,
    required this.haloColor,
    required this.errColor,
    required this.line2Color,
    required this.surfaceColor,
    required this.breathe,
  }) : super(repaint: breathe);

  final _StepState state;
  final Color topLineColor;
  final Color bottomLineColor;
  final Color threadColor;
  final Color accentColor;
  final Color haloColor;
  final Color errColor;
  final Color line2Color;
  final Color surfaceColor;
  final Animation<double>? breathe;

  @override
  void paint(Canvas canvas, Size size) {
    const cx = 10.0;
    const cy = 18.0;

    if (topLineColor != Colors.transparent) {
      canvas.drawLine(
        const Offset(cx, 0),
        const Offset(cx, cy),
        Paint()
          ..color = topLineColor
          ..strokeWidth = 2,
      );
    }
    if (bottomLineColor != Colors.transparent) {
      canvas.drawLine(
        const Offset(cx, cy),
        Offset(cx, size.height),
        Paint()
          ..color = bottomLineColor
          ..strokeWidth = 2,
      );
    }

    switch (state) {
      case _StepState.done:
        canvas.save();
        canvas.translate(cx, cy);
        canvas.rotate(0.78539816339);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            const Rect.fromLTWH(-4, -4, 8, 8),
            const Radius.circular(2),
          ),
          Paint()..color = threadColor,
        );
        canvas.restore();
      case _StepState.active:
        final pulse = breathe == null
            ? 0.5
            : Curves.easeInOut.transform(breathe!.value);
        final haloHalf = 9.0 + pulse * 2.5;
        canvas.save();
        canvas.translate(cx, cy);
        canvas.rotate(0.78539816339);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(-haloHalf, -haloHalf, haloHalf * 2, haloHalf * 2),
            const Radius.circular(5),
          ),
          Paint()..color = haloColor.withValues(alpha: 0.72 + pulse * 0.28),
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            const Rect.fromLTWH(-5.5, -5.5, 11, 11),
            const Radius.circular(3),
          ),
          Paint()..color = accentColor,
        );
        canvas.restore();
      case _StepState.stopped:
        canvas.drawCircle(const Offset(cx, cy), 5.5, Paint()..color = errColor);
      case _StepState.pending:
        canvas.drawCircle(
          const Offset(cx, cy),
          5,
          Paint()..color = surfaceColor,
        );
        canvas.drawCircle(
          const Offset(cx, cy),
          5,
          Paint()
            ..color = line2Color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
    }
  }

  @override
  bool shouldRepaint(_InstallStepPainter oldDelegate) =>
      state != oldDelegate.state ||
      topLineColor != oldDelegate.topLineColor ||
      bottomLineColor != oldDelegate.bottomLineColor ||
      haloColor != oldDelegate.haloColor ||
      breathe != oldDelegate.breathe;
}
