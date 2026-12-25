import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../models/ui_node.dart';
import '../state/ui_block_controller.dart';
import 'ui_chart_data.dart';
import 'ui_color_resolver.dart';
import 'ui_node_renderer.dart';

/// 柱状图（支持纵/横排、分组/堆叠、负值基线、图例筛选与点击悬停数值条）。
class UiBarChartWidget extends StatefulWidget {
  const UiBarChartWidget({
    required this.node,
    required this.controller,
    this.extraScope = const {},
    super.key,
  });

  final UiNode node;
  final UiBlockController controller;
  final Map<String, Object?> extraScope;

  @override
  State<UiBarChartWidget> createState() => _UiBarChartWidgetState();
}

class _UiBarChartWidgetState extends State<UiBarChartWidget> {
  int? _selectedIndex;
  final Set<String> _hiddenSeries = {};

  @override
  Widget build(BuildContext context) {
    return uiGuardBuild(
      context,
      () => _buildBarChart(context),
      controller: widget.controller,
      node: widget.node,
    );
  }

  Widget _buildBarChart(BuildContext context) {
    final qy = context.qy;
    final data = extractChartData(
      widget.node,
      widget.controller,
      widget.extraScope,
      qy,
    );
    if (data.labels.isEmpty || data.series.isEmpty) {
      return const _EmptyChartPlaceholder(label: '暂无图表数据');
    }

    final title = widget.controller
        .evalString(widget.node.attr('title'), extra: widget.extraScope)
        .trim();
    final unit = widget.controller
        .evalString(widget.node.attr('unit'), extra: widget.extraScope)
        .trim();
    final horizontal = widget.controller.evalBool(
      widget.node.attr('horizontal'),
      extra: widget.extraScope,
    );
    final stacked = widget.controller.evalBool(
      widget.node.attr('stacked'),
      extra: widget.extraScope,
    );
    final showLegend = widget.controller.evalBool(
      widget.node.attr('showLegend'),
      fallback: data.series.length > 1,
      extra: widget.extraScope,
    );
    final explicitHeight = widget.controller.evalNum(
      widget.node.attr('height'),
      extra: widget.extraScope,
    );

    final activeSeries = [
      for (final s in data.series)
        if (!_hiddenSeries.contains(s.key)) s,
    ];
    final effectiveSeries = activeSeries.isEmpty
        ? [data.series.first]
        : activeSeries;

    final (minVal, maxVal) = _computeBarRange(
      effectiveSeries,
      data.labels.length,
      stacked: stacked,
    );

    final n = data.labels.length;
    final height = horizontal
        ? (explicitHeight ??
                  (n *
                          (stacked
                              ? 30.0
                              : math.max(
                                  28.0,
                                  effectiveSeries.length * 14.0 + 12.0,
                                )) +
                      34.0))
              .clamp(130.0, 480.0)
        : (explicitHeight ?? 196.0).clamp(130.0, 360.0);

    final selectedIdx =
        _selectedIndex != null && _selectedIndex! < data.labels.length
        ? _selectedIndex
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title.isNotEmpty) _ChartTitleHeader(title: title),
        if (showLegend && data.series.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _SeriesLegendBar(
              series: data.series,
              hiddenKeys: _hiddenSeries,
              onToggle: (key) => setState(() {
                if (!_hiddenSeries.remove(key) &&
                    _hiddenSeries.length + 1 < data.series.length) {
                  _hiddenSeries.add(key);
                }
              }),
            ),
          ),
        if (selectedIdx != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _ChartTooltipStrip(
              label: data.labels[selectedIdx],
              entries: [
                for (final s in effectiveSeries)
                  (
                    name: s.label,
                    color: s.color,
                    value: _formatValueWithUnit(s.values[selectedIdx], unit),
                  ),
                if (stacked && effectiveSeries.length > 1)
                  (
                    name: '合计',
                    color: qy.ink,
                    value: _formatValueWithUnit(
                      effectiveSeries.fold<double>(
                        0,
                        (acc, s) => acc + s.values[selectedIdx],
                      ),
                      unit,
                    ),
                  ),
              ],
            ),
          ),
        SizedBox(
          height: height,
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (horizontal) {
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) {
                    const topPad = 6.0;
                    const bottomPad = 24.0;
                    final plotH = math.max(1.0, height - topPad - bottomPad);
                    final relY = d.localPosition.dy - topPad;
                    if (relY < 0 || relY > plotH) return;
                    final idx = (relY / plotH * n).floor().clamp(0, n - 1);
                    setState(() {
                      _selectedIndex = _selectedIndex == idx ? null : idx;
                    });
                  },
                  child: CustomPaint(
                    size: Size(constraints.maxWidth, height),
                    painter: _HorizontalBarChartPainter(
                      labels: data.labels,
                      series: effectiveSeries,
                      minVal: minVal,
                      maxVal: maxVal,
                      stacked: stacked,
                      selectedIndex: selectedIdx,
                      qy: qy,
                    ),
                  ),
                );
              }
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) {
                  const leftPad = 46.0;
                  const rightPad = 8.0;
                  final plotW = math.max(
                    1.0,
                    constraints.maxWidth - leftPad - rightPad,
                  );
                  final relX = d.localPosition.dx - leftPad;
                  if (relX < 0 || relX > plotW) return;
                  final idx = (relX / plotW * n).floor().clamp(0, n - 1);
                  setState(() {
                    _selectedIndex = _selectedIndex == idx ? null : idx;
                  });
                },
                child: CustomPaint(
                  size: Size(constraints.maxWidth, height),
                  painter: _BarChartPainter(
                    labels: data.labels,
                    series: effectiveSeries,
                    minVal: minVal,
                    maxVal: maxVal,
                    stacked: stacked,
                    selectedIndex: selectedIdx,
                    qy: qy,
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  static (double minVal, double maxVal) _computeBarRange(
    List<ChartSeries> series,
    int n, {
    required bool stacked,
  }) {
    var minV = 0.0;
    var maxV = 0.0;
    if (stacked) {
      for (var i = 0; i < n; i++) {
        var posSum = 0.0;
        var negSum = 0.0;
        for (final s in series) {
          final v = s.values[i];
          if (v >= 0) {
            posSum += v;
          } else {
            negSum += v;
          }
        }
        if (posSum > maxV) maxV = posSum;
        if (negSum < minV) minV = negSum;
      }
    } else {
      for (final s in series) {
        for (final v in s.values) {
          if (v > maxV) maxV = v;
          if (v < minV) minV = v;
        }
      }
    }
    if (maxV <= minV) {
      maxV = minV + 1.0;
    }
    return (minV, maxV);
  }
}

class _BarChartPainter extends CustomPainter {
  const _BarChartPainter({
    required this.labels,
    required this.series,
    required this.minVal,
    required this.maxVal,
    required this.stacked,
    required this.selectedIndex,
    required this.qy,
  });

  final List<String> labels;
  final List<ChartSeries> series;
  final double minVal;
  final double maxVal;
  final bool stacked;
  final int? selectedIndex;
  final QiaoyueColors qy;

  @override
  void paint(Canvas canvas, Size size) {
    const leftPad = 46.0;
    const rightPad = 8.0;
    const topPad = 10.0;
    const bottomPad = 24.0;
    final plotW = math.max(1.0, size.width - leftPad - rightPad);
    final plotH = math.max(1.0, size.height - topPad - bottomPad);
    final span = math.max(1e-9, maxVal - minVal);
    double yAt(double v) => topPad + plotH * (1 - ((v - minVal) / span));
    final zeroY = yAt(0.0).clamp(topPad, topPad + plotH);

    final gridPaint = Paint()
      ..color = qy.dashed
      ..strokeWidth = 1;
    final axisStyle = QiaoyueTypography.mono(
      fontSize: 10,
      height: 14,
      color: qy.ink2,
    );

    // 4 条水平虚线网格 + 左侧 Y 轴刻度
    for (var i = 0; i <= 3; i++) {
      final frac = i / 3;
      final val = minVal + span * frac;
      final y = topPad + plotH * (1 - frac);
      _drawDashedHLine(canvas, leftPad, leftPad + plotW, y, gridPaint);
      final tp = TextPainter(
        text: TextSpan(text: formatAxisNumber(val), style: axisStyle),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: leftPad - 6);
      tp.paint(canvas, Offset(leftPad - tp.width - 6, y - tp.height / 2));
    }

    if (minVal < 0) {
      canvas.drawLine(
        Offset(leftPad, zeroY),
        Offset(leftPad + plotW, zeroY),
        Paint()
          ..color = qy.outline
          ..strokeWidth = 1,
      );
    }

    final n = labels.length;
    final groupW = plotW / n;
    final groupPad = math.min(10.0, groupW * 0.18);
    final innerW = math.max(4.0, groupW - groupPad * 2);
    const barGap = 2.0;
    final barW = stacked
        ? math.min(innerW, 34.0)
        : math.max(
            2.0,
            (innerW - barGap * (series.length - 1)) / series.length,
          );

    final labelStep = math.max(
      1,
      (n / math.max(2, (plotW / 54).floor())).ceil(),
    );

    for (var i = 0; i < n; i++) {
      final gx = leftPad + i * groupW + groupPad;
      final isSelected = selectedIndex == i;
      final dimmed = selectedIndex != null && !isSelected;
      if (isSelected) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(leftPad + i * groupW + 1, topPad, groupW - 2, plotH),
            const Radius.circular(6),
          ),
          Paint()..color = qy.sel,
        );
      }

      if (stacked) {
        final bx = leftPad + i * groupW + (groupW - barW) / 2;
        var posAcc = 0.0;
        var negAcc = 0.0;
        final lastPosIdx = series.lastIndexWhere((s) => s.values[i] > 0);
        final lastNegIdx = series.lastIndexWhere((s) => s.values[i] < 0);
        for (var sIdx = 0; sIdx < series.length; sIdx++) {
          final v = series[sIdx].values[i];
          if (v == 0) continue;
          final color = series[sIdx].color;
          final paint = Paint()
            ..color = dimmed ? color.withValues(alpha: 0.42) : color;
          if (v > 0) {
            final yBottom = yAt(posAcc);
            final yTop = yAt(posAcc + v);
            posAcc += v;
            final segH = math.max(
              0.0,
              yBottom - yTop - (sIdx == lastPosIdx ? 0 : 1),
            );
            final rect = sIdx == lastPosIdx
                ? RRect.fromRectAndCorners(
                    Rect.fromLTWH(bx, yTop, barW, segH),
                    topLeft: const Radius.circular(4),
                    topRight: const Radius.circular(4),
                  )
                : RRect.fromRectAndRadius(
                    Rect.fromLTWH(bx, yTop + 1, barW, segH),
                    Radius.zero,
                  );
            canvas.drawRRect(rect, paint);
          } else {
            final yTop = yAt(negAcc);
            final yBottom = yAt(negAcc + v);
            negAcc += v;
            final segH = math.max(
              0.0,
              yBottom - yTop - (sIdx == lastNegIdx ? 0 : 1),
            );
            final rect = sIdx == lastNegIdx
                ? RRect.fromRectAndCorners(
                    Rect.fromLTWH(bx, yTop, barW, segH),
                    bottomLeft: const Radius.circular(4),
                    bottomRight: const Radius.circular(4),
                  )
                : RRect.fromRectAndRadius(
                    Rect.fromLTWH(bx, yTop, barW, segH),
                    Radius.zero,
                  );
            canvas.drawRRect(rect, paint);
          }
        }
      } else {
        for (var sIdx = 0; sIdx < series.length; sIdx++) {
          final val = series[sIdx].values[i].clamp(minVal, maxVal);
          final x = gx + sIdx * (barW + barGap);
          final color = series[sIdx].color;
          final paint = Paint()
            ..color = dimmed ? color.withValues(alpha: 0.42) : color;
          if (val >= 0) {
            final top = yAt(val);
            final h = math.max(0.0, zeroY - top);
            canvas.drawRRect(
              RRect.fromRectAndCorners(
                Rect.fromLTWH(x, top, barW, h),
                topLeft: const Radius.circular(4),
                topRight: const Radius.circular(4),
              ),
              paint,
            );
          } else {
            final bottom = yAt(val);
            final h = math.max(0.0, bottom - zeroY);
            canvas.drawRRect(
              RRect.fromRectAndCorners(
                Rect.fromLTWH(x, zeroY, barW, h),
                bottomLeft: const Radius.circular(4),
                bottomRight: const Radius.circular(4),
              ),
              paint,
            );
          }
        }
      }

      if (i % labelStep == 0 || i == n - 1) {
        final tp = TextPainter(
          text: TextSpan(
            text: labels[i],
            style: TextStyle(
              fontSize: 10,
              height: 14 / 10,
              color: isSelected ? qy.ink : qy.ink2,
              fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
          maxLines: 1,
          ellipsis: '…',
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: math.max(28, groupW * labelStep - 4));
        final lx = (leftPad + i * groupW + groupW / 2 - tp.width / 2)
            .clamp(leftPad, math.max(leftPad, size.width - tp.width))
            .toDouble();
        tp.paint(canvas, Offset(lx, topPad + plotH + 6));
      }
    }
  }

  @override
  bool shouldRepaint(_BarChartPainter old) => true;
}

class _HorizontalBarChartPainter extends CustomPainter {
  const _HorizontalBarChartPainter({
    required this.labels,
    required this.series,
    required this.minVal,
    required this.maxVal,
    required this.stacked,
    required this.selectedIndex,
    required this.qy,
  });

  final List<String> labels;
  final List<ChartSeries> series;
  final double minVal;
  final double maxVal;
  final bool stacked;
  final int? selectedIndex;
  final QiaoyueColors qy;

  @override
  void paint(Canvas canvas, Size size) {
    const topPad = 6.0;
    const bottomPad = 24.0;
    final showInlineVal = (series.length == 1 || stacked) && minVal >= 0;
    final rightPad = showInlineVal ? 48.0 : 12.0;

    // 根据最长分类标签动态留白（受限在 48..88dp 避免挤压条形区）
    var measuredLabelW = 48.0;
    for (final l in labels) {
      final tp = TextPainter(
        text: TextSpan(
          text: l,
          style: TextStyle(fontSize: 11, height: 15 / 11, color: qy.ink2),
        ),
        maxLines: 1,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 84);
      if (tp.width + 10 > measuredLabelW) measuredLabelW = tp.width + 10;
    }
    final maxLabelPad = math.max(48.0, math.min(92.0, size.width * 0.32));
    final leftPad = measuredLabelW.clamp(48.0, maxLabelPad).toDouble();
    final plotW = math.max(1.0, size.width - leftPad - rightPad);
    final plotH = math.max(1.0, size.height - topPad - bottomPad);
    final span = math.max(1e-9, maxVal - minVal);
    double xAt(double v) => leftPad + plotW * ((v - minVal) / span);
    final zeroX = xAt(0.0).clamp(leftPad, leftPad + plotW).toDouble();

    final gridPaint = Paint()
      ..color = qy.dashed
      ..strokeWidth = 1;
    final axisStyle = QiaoyueTypography.mono(
      fontSize: 10,
      height: 14,
      color: qy.ink2,
    );

    // 4 条纵向虚线网格 + 底部 X 轴刻度
    for (var i = 0; i <= 3; i++) {
      final frac = i / 3;
      final val = minVal + span * frac;
      final x = leftPad + plotW * frac;
      _drawDashedVLine(canvas, x, topPad, topPad + plotH, gridPaint);
      final tp = TextPainter(
        text: TextSpan(text: formatAxisNumber(val), style: axisStyle),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 46);
      final lx = (x - tp.width / 2)
          .clamp(leftPad, math.max(leftPad, size.width - tp.width))
          .toDouble();
      tp.paint(canvas, Offset(lx, topPad + plotH + 6));
    }

    if (minVal < 0) {
      canvas.drawLine(
        Offset(zeroX, topPad),
        Offset(zeroX, topPad + plotH),
        Paint()
          ..color = qy.outline
          ..strokeWidth = 1,
      );
    }

    final n = labels.length;
    final rowH = plotH / n;
    final rowPad = math.min(6.0, rowH * 0.16);
    final innerH = math.max(4.0, rowH - rowPad * 2);
    const barGap = 2.0;
    final barH = stacked
        ? math.min(innerH, 20.0)
        : math.max(
            3.0,
            math.min(
              18.0,
              (innerH - barGap * (series.length - 1)) / series.length,
            ),
          );

    for (var i = 0; i < n; i++) {
      final ry = topPad + i * rowH;
      final isSelected = selectedIndex == i;
      final dimmed = selectedIndex != null && !isSelected;
      if (isSelected) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(2, ry + 1, size.width - 4, rowH - 2),
            const Radius.circular(6),
          ),
          Paint()..color = qy.sel,
        );
      }

      // 左侧分类标签
      final labelTp = TextPainter(
        text: TextSpan(
          text: labels[i],
          style: TextStyle(
            fontSize: 11,
            height: 15 / 11,
            color: isSelected ? qy.ink : qy.ink2,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
        maxLines: 1,
        ellipsis: '…',
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: leftPad - 10);
      labelTp.paint(
        canvas,
        Offset(leftPad - labelTp.width - 8, ry + (rowH - labelTp.height) / 2),
      );

      var barRightEdge = zeroX;
      var rowTotal = 0.0;

      if (stacked) {
        final by = ry + (rowH - barH) / 2;
        var posAcc = 0.0;
        var negAcc = 0.0;
        final lastPosIdx = series.lastIndexWhere((s) => s.values[i] > 0);
        final lastNegIdx = series.lastIndexWhere((s) => s.values[i] < 0);
        for (var sIdx = 0; sIdx < series.length; sIdx++) {
          final v = series[sIdx].values[i];
          rowTotal += v;
          if (v == 0) continue;
          final color = series[sIdx].color;
          final paint = Paint()
            ..color = dimmed ? color.withValues(alpha: 0.42) : color;
          if (v > 0) {
            final xLeft = xAt(posAcc);
            final xRight = xAt(posAcc + v);
            posAcc += v;
            barRightEdge = math.max(barRightEdge, xRight);
            final segW = math.max(
              0.0,
              xRight - xLeft - (sIdx == lastPosIdx ? 0 : 1),
            );
            final rect = sIdx == lastPosIdx
                ? RRect.fromRectAndCorners(
                    Rect.fromLTWH(xLeft, by, segW, barH),
                    topRight: const Radius.circular(4),
                    bottomRight: const Radius.circular(4),
                  )
                : RRect.fromRectAndRadius(
                    Rect.fromLTWH(xLeft, by, segW, barH),
                    Radius.zero,
                  );
            canvas.drawRRect(rect, paint);
          } else {
            final xRight = xAt(negAcc);
            final xLeft = xAt(negAcc + v);
            negAcc += v;
            final segW = math.max(
              0.0,
              xRight - xLeft - (sIdx == lastNegIdx ? 0 : 1),
            );
            final rect = sIdx == lastNegIdx
                ? RRect.fromRectAndCorners(
                    Rect.fromLTWH(xLeft, by, segW, barH),
                    topLeft: const Radius.circular(4),
                    bottomLeft: const Radius.circular(4),
                  )
                : RRect.fromRectAndRadius(
                    Rect.fromLTWH(xLeft + 1, by, segW, barH),
                    Radius.zero,
                  );
            canvas.drawRRect(rect, paint);
          }
        }
      } else {
        final totalGroupH = barH * series.length + barGap * (series.length - 1);
        final startY = ry + (rowH - totalGroupH) / 2;
        for (var sIdx = 0; sIdx < series.length; sIdx++) {
          final val = series[sIdx].values[i].clamp(minVal, maxVal);
          rowTotal = val;
          final y = startY + sIdx * (barH + barGap);
          final color = series[sIdx].color;
          final paint = Paint()
            ..color = dimmed ? color.withValues(alpha: 0.42) : color;
          if (val >= 0) {
            final right = xAt(val);
            barRightEdge = math.max(barRightEdge, right);
            final w = math.max(0.0, right - zeroX);
            canvas.drawRRect(
              RRect.fromRectAndCorners(
                Rect.fromLTWH(zeroX, y, w, barH),
                topRight: const Radius.circular(4),
                bottomRight: const Radius.circular(4),
              ),
              paint,
            );
          } else {
            final left = xAt(val);
            final w = math.max(0.0, zeroX - left);
            canvas.drawRRect(
              RRect.fromRectAndCorners(
                Rect.fromLTWH(left, y, w, barH),
                topLeft: const Radius.circular(4),
                bottomLeft: const Radius.circular(4),
              ),
              paint,
            );
          }
        }
      }

      if (showInlineVal) {
        final valTp = TextPainter(
          text: TextSpan(
            text: formatAxisNumber(rowTotal),
            style: QiaoyueTypography.mono(
              fontSize: 10,
              height: 14,
              fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
              color: isSelected ? qy.ink : qy.ink2,
            ),
          ),
          maxLines: 1,
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: rightPad - 6);
        final vx = math
            .min(barRightEdge + 6, size.width - valTp.width)
            .toDouble();
        valTp.paint(canvas, Offset(vx, ry + (rowH - valTp.height) / 2));
      }
    }
  }

  @override
  bool shouldRepaint(_HorizontalBarChartPainter old) => true;
}

/// 折线图（2dp 线宽、可选纯色面积底、单 Y 轴、防重叠末点标签、点击竖向准线与图例开关）。
class UiLineChartWidget extends StatefulWidget {
  const UiLineChartWidget({
    required this.node,
    required this.controller,
    this.extraScope = const {},
    super.key,
  });

  final UiNode node;
  final UiBlockController controller;
  final Map<String, Object?> extraScope;

  @override
  State<UiLineChartWidget> createState() => _UiLineChartWidgetState();
}

class _UiLineChartWidgetState extends State<UiLineChartWidget> {
  int? _activeIndex;
  final Set<String> _hiddenSeries = {};

  @override
  Widget build(BuildContext context) {
    return uiGuardBuild(
      context,
      () => _buildLineChart(context),
      controller: widget.controller,
      node: widget.node,
    );
  }

  Widget _buildLineChart(BuildContext context) {
    final qy = context.qy;
    final data = extractChartData(
      widget.node,
      widget.controller,
      widget.extraScope,
      qy,
    );
    if (data.labels.isEmpty || data.series.isEmpty) {
      return const _EmptyChartPlaceholder(label: '暂无趋势数据');
    }

    final title = widget.controller
        .evalString(widget.node.attr('title'), extra: widget.extraScope)
        .trim();
    final unit = widget.controller
        .evalString(widget.node.attr('unit'), extra: widget.extraScope)
        .trim();
    final area = widget.controller.evalBool(
      widget.node.attr('area'),
      extra: widget.extraScope,
    );
    final showLegend = widget.controller.evalBool(
      widget.node.attr('showLegend'),
      fallback: data.series.length > 1,
      extra: widget.extraScope,
    );
    final interactive = widget.controller.evalBool(
      widget.node.attr('interactive'),
      fallback: true,
      extra: widget.extraScope,
    );
    final height =
        (widget.controller.evalNum(
                  widget.node.attr('height'),
                  extra: widget.extraScope,
                ) ??
                196.0)
            .clamp(136.0, 360.0);

    final activeSeries = [
      for (final s in data.series)
        if (!_hiddenSeries.contains(s.key)) s,
    ];
    final effectiveSeries = activeSeries.isEmpty
        ? [data.series.first]
        : activeSeries;

    var minVal = double.infinity;
    var maxVal = double.negativeInfinity;
    for (final s in effectiveSeries) {
      for (final v in s.values) {
        if (v < minVal) minVal = v;
        if (v > maxVal) maxVal = v;
      }
    }
    if (!minVal.isFinite || !maxVal.isFinite) {
      minVal = 0;
      maxVal = 1;
    } else if ((maxVal - minVal).abs() < 1e-9) {
      minVal = math.min(0, minVal);
      maxVal = minVal == maxVal ? minVal + 1 : maxVal;
    }

    final activeIdx =
        interactive &&
            _activeIndex != null &&
            _activeIndex! < data.labels.length
        ? _activeIndex
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title.isNotEmpty) _ChartTitleHeader(title: title),
        if (showLegend && data.series.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _SeriesLegendBar(
              series: data.series,
              hiddenKeys: _hiddenSeries,
              onToggle: (key) => setState(() {
                if (!_hiddenSeries.remove(key) &&
                    _hiddenSeries.length + 1 < data.series.length) {
                  _hiddenSeries.add(key);
                }
              }),
            ),
          ),
        if (activeIdx != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _ChartTooltipStrip(
              label: data.labels[activeIdx],
              entries: [
                for (final s in effectiveSeries)
                  (
                    name: s.label,
                    color: s.color,
                    value: _formatValueWithUnit(s.values[activeIdx], unit),
                  ),
              ],
            ),
          ),
        SizedBox(
          height: height,
          child: LayoutBuilder(
            builder: (context, constraints) {
              void selectAt(double dx) {
                if (!interactive) return;
                const leftPad = 46.0;
                const rightPad = 54.0;
                final plotW = math.max(
                  1.0,
                  constraints.maxWidth - leftPad - rightPad,
                );
                final n = data.labels.length;
                if (n <= 1) {
                  setState(() => _activeIndex = 0);
                  return;
                }
                final frac = ((dx - leftPad) / plotW).clamp(0.0, 1.0);
                final idx = (frac * (n - 1)).round().clamp(0, n - 1);
                setState(() => _activeIndex = idx);
              }

              final chart = CustomPaint(
                size: Size(constraints.maxWidth, height),
                painter: _LineChartPainter(
                  labels: data.labels,
                  series: effectiveSeries,
                  minVal: minVal,
                  maxVal: maxVal,
                  area: area,
                  activeIndex: activeIdx,
                  qy: qy,
                ),
              );
              if (!interactive) return chart;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => selectAt(d.localPosition.dx),
                onHorizontalDragUpdate: (d) => selectAt(d.localPosition.dx),
                child: chart,
              );
            },
          ),
        ),
      ],
    );
  }
}

class _LineChartPainter extends CustomPainter {
  const _LineChartPainter({
    required this.labels,
    required this.series,
    required this.minVal,
    required this.maxVal,
    required this.area,
    required this.activeIndex,
    required this.qy,
  });

  final List<String> labels;
  final List<ChartSeries> series;
  final double minVal;
  final double maxVal;
  final bool area;
  final int? activeIndex;
  final QiaoyueColors qy;

  @override
  void paint(Canvas canvas, Size size) {
    const leftPad = 46.0;
    const rightPad = 54.0;
    const topPad = 12.0;
    const bottomPad = 24.0;
    final plotW = math.max(1.0, size.width - leftPad - rightPad);
    final plotH = math.max(1.0, size.height - topPad - bottomPad);

    final gridPaint = Paint()
      ..color = qy.dashed
      ..strokeWidth = 1;
    final axisStyle = QiaoyueTypography.mono(
      fontSize: 10,
      height: 14,
      color: qy.ink2,
    );

    for (var i = 0; i <= 3; i++) {
      final frac = i / 3;
      final y = topPad + plotH * (1 - frac);
      _drawDashedHLine(canvas, leftPad, leftPad + plotW, y, gridPaint);
      final val = minVal + (maxVal - minVal) * frac;
      final tp = TextPainter(
        text: TextSpan(text: formatAxisNumber(val), style: axisStyle),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: leftPad - 6);
      tp.paint(canvas, Offset(leftPad - tp.width - 6, y - tp.height / 2));
    }

    final n = labels.length;
    double xAt(int i) =>
        n <= 1 ? leftPad + plotW / 2 : leftPad + plotW * (i / (n - 1));
    double yAt(double v) =>
        topPad +
        plotH * (1 - ((v - minVal) / (maxVal - minVal)).clamp(0.0, 1.0));
    final baseY = topPad + plotH;

    // 点击竖向准线
    if (activeIndex != null && activeIndex! < n) {
      final cx = xAt(activeIndex!);
      _drawDashedVLine(
        canvas,
        cx,
        topPad,
        topPad + plotH,
        Paint()
          ..color = qy.outline
          ..strokeWidth = 1,
      );
    }

    // 绘制折线（与可选纯色低透明面积层，不做渐变）并收集右端末点标签做避让
    final endLabels = <({double y, String text, Color color})>[];
    for (final s in series) {
      final path = Path();
      for (var i = 0; i < s.values.length; i++) {
        final pt = Offset(xAt(i), yAt(s.values[i]));
        if (i == 0) {
          path.moveTo(pt.dx, pt.dy);
        } else {
          path.lineTo(pt.dx, pt.dy);
        }
      }
      if (area && s.values.length >= 2) {
        final areaPath = Path.from(path)
          ..lineTo(xAt(s.values.length - 1), baseY)
          ..lineTo(xAt(0), baseY)
          ..close();
        canvas.drawPath(
          areaPath,
          Paint()
            ..color = s.color.withValues(alpha: 0.12)
            ..style = PaintingStyle.fill,
        );
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = s.color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );

      final lastVal = s.values.last;
      final lastPt = Offset(xAt(s.values.length - 1), yAt(lastVal));
      canvas.drawCircle(lastPt, 3, Paint()..color = s.color);
      endLabels.add((
        y: lastPt.dy,
        text: formatAxisNumber(lastVal),
        color: s.color,
      ));

      if (activeIndex != null && activeIndex! < s.values.length) {
        final ap = Offset(xAt(activeIndex!), yAt(s.values[activeIndex!]));
        canvas.drawCircle(ap, 5, Paint()..color = qy.surface);
        canvas.drawCircle(ap, 3.5, Paint()..color = s.color);
      }
    }

    // 末点数值标签双向避让（最小间距 14dp，底部贴边时向上回推防止叠字）
    endLabels.sort((a, b) => a.y.compareTo(b.y));
    const minGap = 14.0;
    final minY = topPad + 6.0;
    final maxY = topPad + plotH - 4.0;
    final placedY = List<double>.generate(
      endLabels.length,
      (i) => endLabels[i].y.clamp(minY, maxY),
    );
    for (var i = 1; i < placedY.length; i++) {
      if (placedY[i] < placedY[i - 1] + minGap) {
        placedY[i] = placedY[i - 1] + minGap;
      }
    }
    if (placedY.isNotEmpty && placedY.last > maxY) {
      placedY[placedY.length - 1] = maxY;
      for (var i = placedY.length - 2; i >= 0; i--) {
        if (placedY[i] > placedY[i + 1] - minGap) {
          placedY[i] = math.max(minY, placedY[i + 1] - minGap);
        }
      }
    }
    for (var i = 0; i < endLabels.length; i++) {
      final item = endLabels[i];
      final tp = TextPainter(
        text: TextSpan(
          text: item.text,
          style: QiaoyueTypography.mono(
            fontSize: 10,
            height: 13,
            fontWeight: FontWeight.w600,
            color: item.color,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: rightPad - 6);
      tp.paint(canvas, Offset(leftPad + plotW + 6, placedY[i] - tp.height / 2));
    }

    // X 轴标签
    final labelStep = math.max(
      1,
      (n / math.max(2, (plotW / 54).floor())).ceil(),
    );
    for (var i = 0; i < n; i++) {
      if (i % labelStep != 0 && i != n - 1) continue;
      final tp = TextPainter(
        text: TextSpan(
          text: labels[i],
          style: TextStyle(
            fontSize: 10,
            height: 14 / 10,
            color: activeIndex == i ? qy.ink : qy.ink2,
            fontWeight: activeIndex == i ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
        maxLines: 1,
        ellipsis: '…',
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 64);
      final lx = (xAt(i) - tp.width / 2)
          .clamp(leftPad, math.max(leftPad, size.width - tp.width))
          .toDouble();
      tp.paint(canvas, Offset(lx, topPad + plotH + 6));
    }
  }

  @override
  bool shouldRepaint(_LineChartPainter old) => true;
}

/// 饼图 / 环图（最多 5 片 + 第 6 类起自动并入「其他」，2dp surface 分隔缝，支持切片与图例点选）。
class UiPieChartWidget extends StatefulWidget {
  const UiPieChartWidget({
    required this.node,
    required this.controller,
    this.extraScope = const {},
    super.key,
  });

  final UiNode node;
  final UiBlockController controller;
  final Map<String, Object?> extraScope;

  @override
  State<UiPieChartWidget> createState() => _UiPieChartWidgetState();
}

class _UiPieChartWidgetState extends State<UiPieChartWidget> {
  int? _selected;

  @override
  Widget build(BuildContext context) {
    return uiGuardBuild(
      context,
      () => _buildPieChart(context),
      controller: widget.controller,
      node: widget.node,
    );
  }

  Widget _buildPieChart(BuildContext context) {
    final qy = context.qy;
    final raw = widget.controller.evalAttr(
      widget.node.attr('data') ??
          widget.node.attr('items') ??
          widget.node.attr('slices'),
      extra: widget.extraScope,
    );
    final labelKey = widget.node.literalString('labelKey') ?? 'label';
    final valKey = widget.node.literalString('valueKey') ?? 'value';

    final rawSlices = <({String label, double value})>[];
    if (raw is List && raw.isNotEmpty) {
      for (final item in raw) {
        if (item is Map) {
          final label = (item[labelKey] ?? item['name'] ?? item['x'] ?? '')
              .toString();
          final v = parseChartNumber(
            item[valKey] ?? item['y'] ?? item['amount'],
          );
          if (v > 0) rawSlices.add((label: label, value: v));
        }
      }
    } else {
      // 兼容 labels + values 双数组形态
      final labels = parseChartStringList(
        widget.controller.evalAttr(
          widget.node.attr('labels'),
          extra: widget.extraScope,
        ),
      );
      final rawVals = widget.controller.evalAttr(
        widget.node.attr('values'),
        extra: widget.extraScope,
      );
      if (rawVals is List) {
        for (var i = 0; i < rawVals.length; i++) {
          final v = parseChartNumber(rawVals[i]);
          if (v > 0) {
            rawSlices.add((
              label: i < labels.length ? labels[i] : '类别 ${i + 1}',
              value: v,
            ));
          }
        }
      }
    }
    if (rawSlices.isEmpty) {
      return const _EmptyChartPlaceholder(label: '暂无占比数据');
    }

    final title = widget.controller
        .evalString(widget.node.attr('title'), extra: widget.extraScope)
        .trim();
    final donut = widget.controller.evalBool(
      widget.node.attr('donut'),
      fallback: true,
      extra: widget.extraScope,
    );
    final unit = widget.controller
        .evalString(widget.node.attr('unit'), extra: widget.extraScope)
        .trim();

    // 超过 5 类合并进「其他」(ink2)
    final slices = <({String label, double value, Color color})>[];
    var otherTotal = 0.0;
    for (var i = 0; i < rawSlices.length; i++) {
      if (i < 5) {
        slices.add((
          label: rawSlices[i].label,
          value: rawSlices[i].value,
          color: UiColorResolver.seriesColor(i, qy),
        ));
      } else {
        otherTotal += rawSlices[i].value;
      }
    }
    if (otherTotal > 0) {
      slices.add((label: '其他', value: otherTotal, color: qy.ink2));
    }

    final total = slices.fold<double>(0, (acc, s) => acc + s.value);
    final selected = _selected != null && _selected! < slices.length
        ? _selected
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (title.isNotEmpty) _ChartTitleHeader(title: title),
        LayoutBuilder(
          builder: (context, constraints) {
            final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
            final compact = constraints.maxWidth < 330 || textScale > 1.3;
            final chartSize = compact ? 136.0 : 152.0;

            void handlePieTap(Offset pos) {
              final center = Offset(chartSize / 2, chartSize / 2);
              final dx = pos.dx - center.dx;
              final dy = pos.dy - center.dy;
              final dist = math.sqrt(dx * dx + dy * dy);
              final outerR = chartSize / 2 - 4;
              if (dist > outerR) return;
              if (donut && dist < outerR * 0.50) {
                setState(() => _selected = null);
                return;
              }
              var angle = math.atan2(dy, dx) + math.pi / 2;
              if (angle < 0) angle += math.pi * 2;
              var acc = 0.0;
              for (var i = 0; i < slices.length; i++) {
                final sweep = (slices[i].value / total) * math.pi * 2;
                if (angle >= acc && angle <= acc + sweep) {
                  setState(() => _selected = _selected == i ? null : i);
                  return;
                }
                acc += sweep;
              }
            }

            final pie = GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) => handlePieTap(d.localPosition),
              child: SizedBox(
                width: chartSize,
                height: chartSize,
                child: CustomPaint(
                  painter: _PieChartPainter(
                    slices: slices,
                    total: total,
                    donut: donut,
                    selected: selected,
                    qy: qy,
                  ),
                ),
              ),
            );

            final legendWidth = compact
                ? constraints.maxWidth
                : math.max(80.0, constraints.maxWidth - chartSize - 16);
            final maxMetricW = math.max(48.0, (legendWidth - 36) * 0.56);

            final legend = Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < slices.length; i++)
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => setState(() {
                      _selected = _selected == i ? null : i;
                    }),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: selected == i ? qy.sel : Colors.transparent,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: slices[i].color,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              slices[i].label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                height: 17 / 12,
                                color: qy.ink,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: maxMetricW),
                            child: Text(
                              unit.isEmpty
                                  ? '${(slices[i].value / total * 100).toStringAsFixed(1)}%'
                                  : '${(slices[i].value / total * 100).toStringAsFixed(1)}% · ${formatAxisNumber(slices[i].value)}$unit',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: QiaoyueTypography.mono(
                                fontSize: 11,
                                height: 16,
                                fontWeight: FontWeight.w600,
                                color: qy.ink,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            );

            if (compact) {
              return Column(
                children: [
                  Center(child: pie),
                  const SizedBox(height: 12),
                  legend,
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                pie,
                const SizedBox(width: 16),
                Expanded(child: legend),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _PieChartPainter extends CustomPainter {
  const _PieChartPainter({
    required this.slices,
    required this.total,
    required this.donut,
    required this.selected,
    required this.qy,
  });

  final List<({String label, double value, Color color})> slices;
  final double total;
  final bool donut;
  final int? selected;
  final QiaoyueColors qy;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final baseR = math.min(size.width, size.height) / 2 - 4;
    var startAngle = -math.pi / 2;

    for (var i = 0; i < slices.length; i++) {
      final sweep = (slices[i].value / total) * math.pi * 2;
      final r = selected == i ? baseR + 3 : baseR;
      final dimmed = selected != null && selected != i;
      final rect = Rect.fromCircle(center: center, radius: r);
      canvas.drawArc(
        rect,
        startAngle,
        sweep,
        true,
        Paint()
          ..color = dimmed
              ? slices[i].color.withValues(alpha: 0.42)
              : slices[i].color,
      );
      // 2dp surface 分隔缝
      canvas.drawArc(
        rect,
        startAngle,
        sweep,
        true,
        Paint()
          ..color = qy.surface
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      startAngle += sweep;
    }

    if (donut) {
      final innerR = baseR * 0.56;
      canvas.drawCircle(center, innerR, Paint()..color = qy.surface);
      final primaryText = selected != null
          ? '${(slices[selected!].value / total * 100).toStringAsFixed(1)}%'
          : formatAxisNumber(total);
      final subText = selected != null ? slices[selected!].label : '合计';

      final maxW = innerR * 1.72;
      final primaryTp = TextPainter(
        text: TextSpan(
          text: primaryText,
          style: QiaoyueTypography.mono(
            fontSize: 13,
            height: 16,
            fontWeight: FontWeight.w600,
            color: qy.ink,
          ),
        ),
        maxLines: 1,
        ellipsis: '…',
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: maxW);
      final subTp = TextPainter(
        text: TextSpan(
          text: subText,
          style: TextStyle(fontSize: 10, height: 13 / 10, color: qy.ink2),
        ),
        maxLines: 1,
        ellipsis: '…',
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: maxW);

      final totalH = primaryTp.height + 2 + subTp.height;
      final topY = center.dy - totalH / 2;
      primaryTp.paint(canvas, Offset(center.dx - primaryTp.width / 2, topY));
      subTp.paint(
        canvas,
        Offset(center.dx - subTp.width / 2, topY + primaryTp.height + 2),
      );
    }
  }

  @override
  bool shouldRepaint(_PieChartPainter old) => true;
}

/// 热力图（单色阶饱和度分层、可选行列标签与点按单元格摘要）。
class UiHeatmapWidget extends StatefulWidget {
  const UiHeatmapWidget({
    required this.node,
    required this.controller,
    this.extraScope = const {},
    super.key,
  });

  final UiNode node;
  final UiBlockController controller;
  final Map<String, Object?> extraScope;

  @override
  State<UiHeatmapWidget> createState() => _UiHeatmapWidgetState();
}

class _UiHeatmapWidgetState extends State<UiHeatmapWidget> {
  ({int r, int c, double v})? _picked;

  @override
  Widget build(BuildContext context) {
    return uiGuardBuild(
      context,
      () => _buildHeatmap(context),
      controller: widget.controller,
      node: widget.node,
    );
  }

  Widget _buildHeatmap(BuildContext context) {
    final qy = context.qy;
    final raw = widget.controller.evalAttr(
      widget.node.attr('data') ?? widget.node.attr('values'),
      extra: widget.extraScope,
    );
    if (raw is! List || raw.isEmpty) {
      return const _EmptyChartPlaceholder(label: '暂无热力数据');
    }

    final matrix = <List<double>>[];
    for (final row in raw) {
      if (row is List) {
        matrix.add([for (final cell in row) parseChartNumber(cell)]);
      }
    }
    if (matrix.isEmpty) {
      return const _EmptyChartPlaceholder(label: '热力图需要二维数值数组');
    }

    final title = widget.controller
        .evalString(widget.node.attr('title'), extra: widget.extraScope)
        .trim();
    final unit = widget.controller
        .evalString(widget.node.attr('unit'), extra: widget.extraScope)
        .trim();
    final rowLabels = parseChartStringList(
      widget.controller.evalAttr(
        widget.node.attr('rows'),
        extra: widget.extraScope,
      ),
    );
    final colLabels = parseChartStringList(
      widget.controller.evalAttr(
        widget.node.attr('cols'),
        extra: widget.extraScope,
      ),
    );

    var minV = double.infinity;
    var maxV = double.negativeInfinity;
    var maxCols = 0;
    for (final r in matrix) {
      if (r.length > maxCols) maxCols = r.length;
      for (final v in r) {
        if (v < minV) minV = v;
        if (v > maxV) maxV = v;
      }
    }
    if ((maxV - minV).abs() < 1e-9) maxV = minV + 1;

    final rawColor = widget.controller
        .evalString(widget.node.attr('color'), extra: widget.extraScope)
        .trim();
    final rawColors = widget.controller.evalAttr(
      widget.node.attr('colors'),
      extra: widget.extraScope,
    );
    final fallbackColorStr = rawColor.isNotEmpty
        ? rawColor
        : (rawColors is List && rawColors.isNotEmpty
              ? rawColors.last?.toString()
              : null);
    final baseColor =
        UiColorResolver.resolve(fallbackColorStr, qy) ?? qy.chart1;

    final hasRowLabels = rowLabels.isNotEmpty;
    const cellSize = 26.0;
    const cellGap = 3.0;
    const rowLabelW = 52.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title.isNotEmpty) _ChartTitleHeader(title: title),
        if (_picked != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              '${_picked!.r < rowLabels.length ? rowLabels[_picked!.r] : '第 ${_picked!.r + 1} 行'}'
              ' · ${_picked!.c < colLabels.length ? colLabels[_picked!.c] : '第 ${_picked!.c + 1} 列'}'
              '：${_formatValueWithUnit(_picked!.v, unit)}',
              style: QiaoyueTypography.mono(
                fontSize: 11,
                height: 16,
                color: qy.ink2,
              ),
            ),
          ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (colLabels.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (hasRowLabels) const SizedBox(width: rowLabelW + 6),
                      for (var c = 0; c < maxCols; c++) ...[
                        if (c > 0) const SizedBox(width: cellGap),
                        SizedBox(
                          width: cellSize,
                          child: Text(
                            c < colLabels.length ? colLabels[c] : '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 10,
                              height: 14 / 10,
                              color: qy.ink2,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              for (var r = 0; r < matrix.length; r++)
                Padding(
                  padding: const EdgeInsets.only(bottom: cellGap),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (hasRowLabels) ...[
                        SizedBox(
                          width: rowLabelW,
                          child: Text(
                            r < rowLabels.length ? rowLabels[r] : '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.end,
                            style: TextStyle(
                              fontSize: 10,
                              height: 14 / 10,
                              color: qy.ink2,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      for (var c = 0; c < matrix[r].length; c++) ...[
                        if (c > 0) const SizedBox(width: cellGap),
                        GestureDetector(
                          onTap: () => setState(() {
                            if (_picked?.r == r && _picked?.c == c) {
                              _picked = null;
                            } else {
                              _picked = (r: r, c: c, v: matrix[r][c]);
                            }
                          }),
                          child: Container(
                            width: cellSize,
                            height: cellSize,
                            decoration: BoxDecoration(
                              color: Color.lerp(
                                qy.track,
                                baseColor,
                                ((matrix[r][c] - minV) / (maxV - minV)).clamp(
                                  0.0,
                                  1.0,
                                ),
                              ),
                              borderRadius: BorderRadius.circular(3),
                              border: _picked?.r == r && _picked?.c == c
                                  ? Border.all(color: qy.ink, width: 1.5)
                                  : null,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ChartTitleHeader extends StatelessWidget {
  const _ChartTitleHeader({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 13,
          height: 18 / 13,
          fontWeight: FontWeight.w600,
          color: context.qy.ink,
        ),
      ),
    );
  }
}

class _SeriesLegendBar extends StatelessWidget {
  const _SeriesLegendBar({
    required this.series,
    required this.hiddenKeys,
    required this.onToggle,
  });

  final List<ChartSeries> series;
  final Set<String> hiddenKeys;
  final ValueChanged<String> onToggle;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        for (final s in series)
          GestureDetector(
            onTap: () => onToggle(s.key),
            child: Opacity(
              opacity: hiddenKeys.contains(s.key) ? 0.42 : 1,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: qy.code,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: qy.line),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: s.color,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        s.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          height: 15 / 11,
                          color: qy.ink,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _ChartTooltipStrip extends StatelessWidget {
  const _ChartTooltipStrip({required this.label, required this.entries});

  final String label;
  final List<({String name, Color color, String value})> entries;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              height: 16 / 12,
              fontWeight: FontWeight.w600,
              color: qy.ink,
            ),
          ),
          for (final e in entries)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: e.color,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '${e.name} ',
                          style: TextStyle(
                            fontSize: 11,
                            height: 16 / 11,
                            color: qy.ink2,
                          ),
                        ),
                        TextSpan(
                          text: e.value,
                          style: QiaoyueTypography.mono(
                            fontSize: 11,
                            height: 16,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _EmptyChartPlaceholder extends StatelessWidget {
  const _EmptyChartPlaceholder({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 12),
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      alignment: Alignment.center,
      child: Text(
        label,
        style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
      ),
    );
  }
}

String _formatValueWithUnit(double value, String unit) {
  final numText = UiBlockController.formatValue(value);
  if (unit.isEmpty) return numText;
  final sep = unit == '%' || unit == '°' ? '' : ' ';
  return '$numText$sep$unit';
}

void _drawDashedHLine(
  Canvas canvas,
  double x1,
  double x2,
  double y,
  Paint paint,
) {
  var x = x1;
  while (x < x2) {
    canvas.drawLine(Offset(x, y), Offset(math.min(x + 3, x2), y), paint);
    x += 6;
  }
}

void _drawDashedVLine(
  Canvas canvas,
  double x,
  double y1,
  double y2,
  Paint paint,
) {
  var y = y1;
  while (y < y2) {
    canvas.drawLine(Offset(x, y), Offset(x, math.min(y + 3, y2)), paint);
    y += 6;
  }
}
