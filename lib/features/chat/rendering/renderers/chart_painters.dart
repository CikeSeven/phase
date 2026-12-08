import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/theme/qiaoyue_colors.dart';
import '../../../../core/theme/qiaoyue_syntax.dart';
import '../block_ir.dart';

/// Resolves the 6-color Qiaoyue mineral palette used across all native charts.
List<Color> qiaoyueChartPalette(QiaoyueSyntaxPalette syntax) => [
  syntax.keyword, // 黛蓝
  syntax.type, // 青碧
  syntax.string, // 竹青
  syntax.number, // 琥珀
  syntax.function, // 藤紫
  syntax.meta, // 檀褐
];

/// Pure Flutter 120Hz CustomPainter rendering Line, Bar, Area, Pie, Donut, Scatter, and Radar charts.
class QiaoyueChartPainter extends CustomPainter {
  const QiaoyueChartPainter({
    required this.payload,
    required this.colors,
    required this.palette,
    this.activeIndex,
  });

  final ChartBlockPayload payload;
  final QiaoyueColors colors;
  final List<Color> palette;
  final int? activeIndex;

  static const EdgeInsets _plotPad = EdgeInsets.fromLTRB(44, 16, 16, 30);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 40 || size.height <= 40 || payload.series.isEmpty) return;
    switch (payload.chartType) {
      case ChartTypeIR.line:
      case ChartTypeIR.area:
        _paintCartesianLineOrArea(
          canvas,
          size,
          fillArea: payload.chartType == ChartTypeIR.area,
        );
      case ChartTypeIR.bar:
        _paintBar(canvas, size);
      case ChartTypeIR.pie:
      case ChartTypeIR.donut:
        _paintPieOrDonut(
          canvas,
          size,
          donut: payload.chartType == ChartTypeIR.donut,
        );
      case ChartTypeIR.scatter:
        _paintScatter(canvas, size);
      case ChartTypeIR.radar:
        _paintRadar(canvas, size);
    }
  }

  Rect _plotRect(Size size) => Rect.fromLTRB(
    _plotPad.left,
    _plotPad.top,
    size.width - _plotPad.right,
    size.height - _plotPad.bottom,
  );

  (double minV, double maxV) _valueBounds({bool includeZero = false}) {
    var minV = double.infinity;
    var maxV = double.negativeInfinity;
    for (final s in payload.series) {
      for (final v in s.values) {
        if (v < minV) minV = v;
        if (v > maxV) maxV = v;
      }
      for (final pt in s.points) {
        if (pt.y < minV) minV = pt.y;
        if (pt.y > maxV) maxV = pt.y;
      }
    }
    if (!minV.isFinite || !maxV.isFinite) return (0, 1);
    if (includeZero) {
      minV = math.min(0, minV);
      maxV = math.max(0, maxV);
    }
    if ((maxV - minV).abs() < 1e-9) {
      maxV = minV + 1.0;
    } else {
      final pad = (maxV - minV) * 0.08;
      maxV += pad;
      if (!includeZero || minV < 0) minV -= pad;
    }
    return (minV, maxV);
  }

  void _paintGridAndAxes(
    Canvas canvas,
    Rect plot,
    double minY,
    double maxY,
    List<String> labels,
  ) {
    final gridPaint = Paint()
      ..color = colors.dashed
      ..strokeWidth = 0.8;
    final axisPaint = Paint()
      ..color = colors.line
      ..strokeWidth = 1.0;

    const steps = 4;
    for (var i = 0; i <= steps; i++) {
      final t = i / steps;
      final y = plot.bottom - t * plot.height;
      canvas.drawLine(
        Offset(plot.left, y),
        Offset(plot.right, y),
        i == 0 ? axisPaint : gridPaint,
      );
      final val = minY + (maxY - minY) * t;
      _drawLabel(
        canvas,
        _formatNumber(val),
        Offset(plot.left - 6, y),
        alignRight: true,
        centerY: true,
      );
    }
    canvas.drawLine(plot.topLeft, plot.bottomLeft, axisPaint);

    if (labels.isNotEmpty) {
      final maxTicks = math.max(2, (plot.width / 54).floor());
      final stride = math.max(1, (labels.length / maxTicks).ceil());
      for (var i = 0; i < labels.length; i += stride) {
        final x = labels.length == 1
            ? plot.center.dx
            : plot.left + (i / (labels.length - 1)) * plot.width;
        _drawLabel(
          canvas,
          labels[i],
          Offset(x, plot.bottom + 6),
          centerX: true,
          maxWidth: 64,
        );
      }
    }
  }

  void _paintCartesianLineOrArea(
    Canvas canvas,
    Size size, {
    required bool fillArea,
  }) {
    final plot = _plotRect(size);
    final (minY, maxY) = _valueBounds(includeZero: fillArea);
    final n = math.max(
      payload.categories.length,
      payload.series.fold<int>(0, (m, s) => math.max(m, s.values.length)),
    );
    if (n == 0) return;

    _paintGridAndAxes(canvas, plot, minY, maxY, payload.categories);

    // Crosshair for active touch point
    if (activeIndex != null && activeIndex! >= 0 && activeIndex! < n) {
      final ax = n == 1
          ? plot.center.dx
          : plot.left + (activeIndex! / (n - 1)) * plot.width;
      canvas.drawLine(
        Offset(ax, plot.top),
        Offset(ax, plot.bottom),
        Paint()
          ..color = colors.accent.withValues(alpha: 0.45)
          ..strokeWidth = 1.2,
      );
    }

    for (var si = 0; si < payload.series.length; si++) {
      final series = payload.series[si];
      if (series.values.isEmpty) continue;
      final color = palette[series.colorSlot % palette.length];
      final pts = <Offset>[];
      for (var i = 0; i < series.values.length; i++) {
        final x = n == 1
            ? plot.center.dx
            : plot.left + (i / (n - 1)) * plot.width;
        final y =
            plot.bottom -
            ((series.values[i] - minY) / (maxY - minY)) * plot.height;
        pts.add(Offset(x, y));
      }

      if (fillArea && pts.length >= 2) {
        final areaPath = Path()
          ..moveTo(pts.first.dx, plot.bottom)
          ..lineTo(pts.first.dx, pts.first.dy);
        for (var i = 1; i < pts.length; i++) {
          areaPath.lineTo(pts[i].dx, pts[i].dy);
        }
        areaPath
          ..lineTo(pts.last.dx, plot.bottom)
          ..close();
        // Solid low-opacity fill (no gradients per DESIGN.md §1).
        canvas.drawPath(
          areaPath,
          Paint()..color = color.withValues(alpha: 0.16),
        );
      }

      final linePath = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (var i = 1; i < pts.length; i++) {
        linePath.lineTo(pts[i].dx, pts[i].dy);
      }
      canvas.drawPath(
        linePath,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );

      final dotPaint = Paint()..color = color;
      final dotBg = Paint()..color = colors.surface;
      for (var i = 0; i < pts.length; i++) {
        final isActive = activeIndex == i;
        if (pts.length <= 28 || isActive) {
          canvas.drawCircle(pts[i], isActive ? 5.0 : 3.2, dotBg);
          canvas.drawCircle(pts[i], isActive ? 3.8 : 2.2, dotPaint);
        }
      }
    }
  }

  void _paintBar(Canvas canvas, Size size) {
    final plot = _plotRect(size);
    final (minY, maxY) = _valueBounds(includeZero: true);
    final catCount = math.max(
      payload.categories.length,
      payload.series.fold<int>(0, (m, s) => math.max(m, s.values.length)),
    );
    if (catCount == 0) return;

    _paintGridAndAxes(canvas, plot, minY, maxY, const []);
    final groupW = plot.width / catCount;
    final seriesCount = payload.series.length;
    final barW = math.max(4.0, (groupW * 0.72) / math.max(1, seriesCount));
    final zeroY =
        plot.bottom -
        ((0 - minY) / (maxY - minY)).clamp(0.0, 1.0) * plot.height;

    final maxTicks = math.max(2, (plot.width / 52).floor());
    final stride = math.max(1, (catCount / maxTicks).ceil());

    for (var ci = 0; ci < catCount; ci++) {
      final groupCenter = plot.left + (ci + 0.5) * groupW;
      if (activeIndex == ci) {
        canvas.drawRect(
          Rect.fromLTWH(plot.left + ci * groupW, plot.top, groupW, plot.height),
          Paint()..color = colors.halo.withValues(alpha: 0.45),
        );
      }
      final startX = groupCenter - (seriesCount * barW) / 2;
      for (var si = 0; si < seriesCount; si++) {
        final series = payload.series[si];
        if (ci >= series.values.length) continue;
        final val = series.values[ci];
        final y = plot.bottom - ((val - minY) / (maxY - minY)) * plot.height;
        final top = math.min(y, zeroY);
        final height = math.max(1.5, (y - zeroY).abs());
        final rect = RRect.fromRectAndCorners(
          Rect.fromLTWH(
            startX + si * barW + 1,
            top,
            math.max(2, barW - 2),
            height,
          ),
          topLeft: const Radius.circular(3),
          topRight: const Radius.circular(3),
        );
        final color = palette[series.colorSlot % palette.length];
        canvas.drawRRect(rect, Paint()..color = color);
      }
      if (ci % stride == 0 && ci < payload.categories.length) {
        _drawLabel(
          canvas,
          payload.categories[ci],
          Offset(groupCenter, plot.bottom + 6),
          centerX: true,
          maxWidth: math.max(36, groupW),
        );
      }
    }
  }

  void _paintPieOrDonut(Canvas canvas, Size size, {required bool donut}) {
    final values = payload.series.first.values;
    if (values.isEmpty) return;
    final total = values.fold<double>(0, (acc, v) => acc + math.max(0, v));
    if (total <= 0) return;

    final radius = math.min(size.width, size.height) * 0.38;
    final center = Offset(size.width / 2, size.height / 2);
    final rect = Rect.fromCircle(center: center, radius: radius);
    var startAngle = -math.pi / 2;

    for (var i = 0; i < values.length; i++) {
      final v = math.max(0.0, values[i]);
      final sweep = (v / total) * math.pi * 2;
      final isActive = activeIndex == i;
      final sliceRect = isActive
          ? Rect.fromCircle(center: center, radius: radius + 4)
          : rect;
      final color = palette[i % palette.length];
      canvas.drawArc(
        sliceRect,
        startAngle,
        sweep,
        true,
        Paint()..color = color,
      );
      canvas.drawArc(
        sliceRect,
        startAngle,
        sweep,
        true,
        Paint()
          ..color = colors.surface
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
      startAngle += sweep;
    }

    if (donut) {
      canvas.drawCircle(center, radius * 0.54, Paint()..color = colors.surface);
      final label = activeIndex != null && activeIndex! < values.length
          ? '${(values[activeIndex!] / total * 100).toStringAsFixed(1)}%'
          : _formatNumber(total);
      _drawLabel(
        canvas,
        label,
        center,
        centerX: true,
        centerY: true,
        bold: true,
        color: colors.ink,
      );
    }
  }

  void _paintScatter(Canvas canvas, Size size) {
    final plot = _plotRect(size);
    var minX = double.infinity;
    var maxX = double.negativeInfinity;
    var minY = double.infinity;
    var maxY = double.negativeInfinity;
    for (final s in payload.series) {
      for (final pt in s.points) {
        if (pt.x < minX) minX = pt.x;
        if (pt.x > maxX) maxX = pt.x;
        if (pt.y < minY) minY = pt.y;
        if (pt.y > maxY) maxY = pt.y;
      }
    }
    if (!minX.isFinite || !minY.isFinite) return;
    if ((maxX - minX).abs() < 1e-9) maxX = minX + 1;
    if ((maxY - minY).abs() < 1e-9) maxY = minY + 1;

    _paintGridAndAxes(canvas, plot, minY, maxY, [
      _formatNumber(minX),
      _formatNumber((minX + maxX) / 2),
      _formatNumber(maxX),
    ]);

    for (final s in payload.series) {
      final color = palette[s.colorSlot % palette.length];
      for (var i = 0; i < s.points.length; i++) {
        final pt = s.points[i];
        final px = plot.left + ((pt.x - minX) / (maxX - minX)) * plot.width;
        final py = plot.bottom - ((pt.y - minY) / (maxY - minY)) * plot.height;
        final isActive = activeIndex == i;
        canvas.drawCircle(
          Offset(px, py),
          isActive ? 5.5 : 3.8,
          Paint()..color = color.withValues(alpha: isActive ? 1.0 : 0.85),
        );
      }
    }
  }

  void _paintRadar(Canvas canvas, Size size) {
    final axesCount = math.max(
      payload.categories.length,
      payload.series.fold<int>(0, (m, s) => math.max(m, s.values.length)),
    );
    if (axesCount < 3) return;
    final (_, maxY) = _valueBounds(includeZero: true);
    final radius = math.min(size.width, size.height) * 0.34;
    final center = Offset(size.width / 2, size.height / 2);
    final gridPaint = Paint()
      ..color = colors.dashed
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;

    for (var ring = 1; ring <= 4; ring++) {
      final r = radius * (ring / 4);
      final path = Path();
      for (var i = 0; i < axesCount; i++) {
        final a = -math.pi / 2 + (2 * math.pi * i) / axesCount;
        final pt = Offset(
          center.dx + r * math.cos(a),
          center.dy + r * math.sin(a),
        );
        if (i == 0) {
          path.moveTo(pt.dx, pt.dy);
        } else {
          path.lineTo(pt.dx, pt.dy);
        }
      }
      path.close();
      canvas.drawPath(path, gridPaint);
    }

    for (var i = 0; i < axesCount; i++) {
      final a = -math.pi / 2 + (2 * math.pi * i) / axesCount;
      final edge = Offset(
        center.dx + radius * math.cos(a),
        center.dy + radius * math.sin(a),
      );
      canvas.drawLine(center, edge, gridPaint);
      if (i < payload.categories.length) {
        final labelPos = Offset(
          center.dx + (radius + 16) * math.cos(a),
          center.dy + (radius + 16) * math.sin(a),
        );
        _drawLabel(
          canvas,
          payload.categories[i],
          labelPos,
          centerX: true,
          centerY: true,
          maxWidth: 64,
        );
      }
    }

    for (final s in payload.series) {
      if (s.values.isEmpty) continue;
      final color = palette[s.colorSlot % palette.length];
      final path = Path();
      for (var i = 0; i < axesCount; i++) {
        final v = i < s.values.length ? math.max(0.0, s.values[i]) : 0.0;
        final r = radius * (v / maxY).clamp(0.0, 1.0);
        final a = -math.pi / 2 + (2 * math.pi * i) / axesCount;
        final pt = Offset(
          center.dx + r * math.cos(a),
          center.dy + r * math.sin(a),
        );
        if (i == 0) {
          path.moveTo(pt.dx, pt.dy);
        } else {
          path.lineTo(pt.dx, pt.dy);
        }
      }
      path.close();
      canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.16));
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
    }
  }

  void _drawLabel(
    Canvas canvas,
    String text,
    Offset anchor, {
    bool alignRight = false,
    bool centerX = false,
    bool centerY = false,
    bool bold = false,
    Color? color,
    double maxWidth = 80,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: 10.5,
          height: 1.2,
          fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
          color: color ?? colors.ink2,
          fontFeatures: QiaoyueTypography.tabularFeatures,
        ),
      ),
      maxLines: 1,
      ellipsis: '…',
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: maxWidth);
    final dx = alignRight
        ? anchor.dx - tp.width
        : (centerX ? anchor.dx - tp.width / 2 : anchor.dx);
    final dy = centerY ? anchor.dy - tp.height / 2 : anchor.dy;
    tp.paint(canvas, Offset(dx, dy));
  }

  static String _formatNumber(double v) {
    if (v.abs() >= 1e6) return '${(v / 1e6).toStringAsFixed(1)}M';
    if (v.abs() >= 1e3) return '${(v / 1e3).toStringAsFixed(1)}K';
    if ((v - v.roundToDouble()).abs() < 1e-6) return v.round().toString();
    return v.toStringAsFixed(1);
  }

  @override
  bool shouldRepaint(covariant QiaoyueChartPainter oldDelegate) =>
      oldDelegate.payload != payload ||
      oldDelegate.colors != colors ||
      oldDelegate.activeIndex != activeIndex;
}
