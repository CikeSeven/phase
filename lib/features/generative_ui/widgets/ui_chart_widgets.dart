import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../models/ui_node.dart';
import '../state/ui_block_controller.dart';
import 'ui_color_resolver.dart';
import 'ui_node_renderer.dart';

/// 解析统一图表数据结构：支持对象数组 `[{x, y, ...}]` 或数值数组 `[12, 18]`。
class _ChartSeries {
  const _ChartSeries({
    required this.key,
    required this.label,
    required this.color,
    required this.values,
  });

  final String key;
  final String label;
  final Color color;
  final List<double> values;
}

class _ChartData {
  const _ChartData({required this.labels, required this.series});
  final List<String> labels;
  final List<_ChartSeries> series;
}

_ChartData _extractChartData(
  UiNode node,
  UiBlockController controller,
  Map<String, Object?> scope,
  QiaoyueColors qy,
) {
  final raw = controller.evalAttr(
    node.attr('data') ?? node.attr('items') ?? node.attr('values'),
    extra: scope,
  );
  if (raw is! List || raw.isEmpty) {
    return const _ChartData(labels: [], series: []);
  }

  final xKey = node.literalString('x') ?? node.literalString('xKey') ?? 'label';
  final yAttr = node.literalString('y') ?? node.literalString('yKey');
  final seriesAttr = controller.evalAttr(node.attr('series'), extra: scope);

  // 1. 纯数值列表
  if (raw.first is num) {
    final vals = [
      for (final item in raw)
        if (item is num && item.isFinite) item.toDouble() else 0.0,
    ];
    final labels = [for (var i = 0; i < vals.length; i++) '${i + 1}'];
    return _ChartData(
      labels: labels,
      series: [
        _ChartSeries(
          key: 'value',
          label: node.literalString('seriesLabel') ?? '数值',
          color: UiColorResolver.seriesColor(0, qy),
          values: vals,
        ),
      ],
    );
  }

  final rows = [
    for (final item in raw)
      if (item is Map) Map<String, Object?>.from(item),
  ];
  if (rows.isEmpty) return const _ChartData(labels: [], series: []);

  final resolvedXKey = rows.first.containsKey(xKey)
      ? xKey
      : (rows.first.containsKey('x')
            ? 'x'
            : (rows.first.containsKey('name')
                  ? 'name'
                  : rows.first.keys.first));

  final labels = [
    for (final r in rows) UiBlockController.formatValue(r[resolvedXKey]),
  ];

  // 2. 显式多系列配置 `series="a,b,c"` 或 `series={[{key, label, color}]}`
  final seriesDefs = <({String key, String label, String? color})>[];
  if (seriesAttr is List) {
    for (final s in seriesAttr) {
      if (s is String && s.trim().isNotEmpty) {
        seriesDefs.add((key: s.trim(), label: s.trim(), color: null));
      } else if (s is Map) {
        final k = (s['key'] ?? s['field'] ?? s['name'] ?? '').toString();
        if (k.isNotEmpty) {
          seriesDefs.add((
            key: k,
            label: (s['label'] ?? k).toString(),
            color: s['color']?.toString(),
          ));
        }
      }
    }
  } else if (seriesAttr is String && seriesAttr.trim().isNotEmpty) {
    for (final s in seriesAttr.split(',')) {
      final k = s.trim();
      if (k.isNotEmpty) seriesDefs.add((key: k, label: k, color: null));
    }
  } else if (yAttr != null && yAttr.isNotEmpty) {
    for (final k in yAttr.split(',')) {
      final t = k.trim();
      if (t.isNotEmpty) seriesDefs.add((key: t, label: t, color: null));
    }
  } else {
    // 自动探测所有数值列
    for (final entry in rows.first.entries) {
      if (entry.key == resolvedXKey) continue;
      if (entry.value is num ||
          double.tryParse(entry.value?.toString() ?? '') != null) {
        seriesDefs.add((key: entry.key, label: entry.key, color: null));
      }
    }
  }

  // 规范 03：前 5 系列使用 c1..c5，第 6 类起合并为「其他」(ink2)
  final built = <_ChartSeries>[];
  final overflowValues = List<double>.filled(rows.length, 0);
  var hasOverflow = false;

  for (var idx = 0; idx < seriesDefs.length; idx++) {
    final def = seriesDefs[idx];
    final vals = [for (final r in rows) _toDouble(r[def.key])];
    if (idx < 5) {
      final color =
          UiColorResolver.resolve(def.color, qy) ??
          UiColorResolver.seriesColor(idx, qy);
      built.add(
        _ChartSeries(
          key: def.key,
          label: def.label,
          color: color,
          values: vals,
        ),
      );
    } else {
      hasOverflow = true;
      for (var i = 0; i < vals.length; i++) {
        overflowValues[i] += vals[i];
      }
    }
  }
  if (hasOverflow) {
    built.add(
      _ChartSeries(
        key: '_other',
        label: '其他',
        color: qy.ink2,
        values: overflowValues,
      ),
    );
  }

  return _ChartData(labels: labels, series: built);
}

double _toDouble(Object? v) {
  if (v is num) return v.isFinite ? v.toDouble() : 0.0;
  if (v is String) {
    final p = double.tryParse(v.trim());
    if (p != null && p.isFinite) return p;
  }
  return 0.0;
}

String _fmtAxisNum(double v) {
  final abs = v.abs();
  if (abs >= 1e8) return '${(v / 1e8).toStringAsFixed(1)}亿';
  if (abs >= 1e4) return '${(v / 1e4).toStringAsFixed(1)}万';
  if (v == v.truncateToDouble()) return v.truncate().toString();
  return v.toStringAsFixed(1);
}

/// 柱状图（规范 03：c1..c5 数据色序，顶部圆角 4，柱距 ≥ 2dp，点击柱项显示悬停数值条）。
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
    final data = _extractChartData(
      widget.node,
      widget.controller,
      widget.extraScope,
      qy,
    );
    if (data.labels.isEmpty || data.series.isEmpty) {
      return _EmptyChartPlaceholder(label: '暂无图表数据');
    }

    final unit = widget.node.literalString('unit') ?? '';
    final height = (widget.node.literalNum('height') ?? 190).clamp(
      130.0,
      320.0,
    );
    final activeSeries = [
      for (final s in data.series)
        if (!_hiddenSeries.contains(s.key)) s,
    ];
    final effectiveSeries = activeSeries.isEmpty
        ? [data.series.first]
        : activeSeries;

    var maxVal = 0.0;
    for (final s in effectiveSeries) {
      for (final v in s.values) {
        if (v > maxVal) maxVal = v;
      }
    }
    if (maxVal <= 0) maxVal = 1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (data.series.length > 1)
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
        if (_selectedIndex != null && _selectedIndex! < data.labels.length)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _ChartTooltipStrip(
              label: data.labels[_selectedIndex!],
              entries: [
                for (final s in effectiveSeries)
                  (
                    name: s.label,
                    color: s.color,
                    value:
                        '${UiBlockController.formatValue(s.values[_selectedIndex!])}${unit.isEmpty ? '' : ' $unit'}',
                  ),
              ],
            ),
          ),
        SizedBox(
          height: height,
          child: LayoutBuilder(
            builder: (context, constraints) {
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) {
                  const leftPad = 42.0;
                  final plotW = math.max(1.0, constraints.maxWidth - leftPad);
                  final relX = d.localPosition.dx - leftPad;
                  if (relX < 0) return;
                  final idx = (relX / plotW * data.labels.length).floor().clamp(
                    0,
                    data.labels.length - 1,
                  );
                  setState(() {
                    _selectedIndex = _selectedIndex == idx ? null : idx;
                  });
                },
                child: CustomPaint(
                  size: Size(constraints.maxWidth, height),
                  painter: _BarChartPainter(
                    labels: data.labels,
                    series: effectiveSeries,
                    maxVal: maxVal,
                    selectedIndex: _selectedIndex,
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
}

class _BarChartPainter extends CustomPainter {
  const _BarChartPainter({
    required this.labels,
    required this.series,
    required this.maxVal,
    required this.selectedIndex,
    required this.qy,
  });

  final List<String> labels;
  final List<_ChartSeries> series;
  final double maxVal;
  final int? selectedIndex;
  final QiaoyueColors qy;

  @override
  void paint(Canvas canvas, Size size) {
    const leftPad = 42.0;
    const rightPad = 8.0;
    const topPad = 10.0;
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

    // 4 条水平虚线网格 + 左侧 Y 轴刻度
    for (var i = 0; i <= 3; i++) {
      final frac = i / 3;
      final y = topPad + plotH * (1 - frac);
      _drawDashedHLine(canvas, leftPad, leftPad + plotW, y, gridPaint);
      final tp = TextPainter(
        text: TextSpan(text: _fmtAxisNum(maxVal * frac), style: axisStyle),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: leftPad - 6);
      tp.paint(canvas, Offset(leftPad - tp.width - 6, y - tp.height / 2));
    }

    final n = labels.length;
    final groupW = plotW / n;
    final groupPad = math.min(10.0, groupW * 0.18);
    final innerW = math.max(4.0, groupW - groupPad * 2);
    const barGap = 2.0;
    final barW = math.max(
      2.0,
      (innerW - barGap * (series.length - 1)) / series.length,
    );

    // 控制 X 轴标签疏密避免重叠
    final labelStep = math.max(
      1,
      (n / math.max(2, (plotW / 54).floor())).ceil(),
    );

    for (var i = 0; i < n; i++) {
      final gx = leftPad + i * groupW + groupPad;
      final isSelected = selectedIndex == i;
      if (isSelected) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(leftPad + i * groupW + 1, topPad, groupW - 2, plotH),
            const Radius.circular(6),
          ),
          Paint()..color = qy.sel,
        );
      }

      for (var sIdx = 0; sIdx < series.length; sIdx++) {
        final val = series[sIdx].values[i].clamp(0.0, maxVal);
        final h = (val / maxVal) * plotH;
        final x = gx + sIdx * (barW + barGap);
        final y = topPad + plotH - h;
        final rect = RRect.fromRectAndCorners(
          Rect.fromLTWH(x, y, barW, h),
          topLeft: const Radius.circular(4),
          topRight: const Radius.circular(4),
        );
        final dimmed = selectedIndex != null && !isSelected;
        final color = series[sIdx].color;
        canvas.drawRRect(
          rect,
          Paint()..color = dimmed ? color.withValues(alpha: 0.42) : color,
        );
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
        final lx = (leftPad + i * groupW + groupW / 2 - tp.width / 2).clamp(
          leftPad,
          size.width - tp.width,
        );
        tp.paint(canvas, Offset(lx, topPad + plotH + 6));
      }
    }
  }

  @override
  bool shouldRepaint(_BarChartPainter old) => true;
}

/// 折线图（规范 03：2dp 线宽、单 Y 轴、防重叠末点标签、点击竖向准线与浮层提示、图例开关）。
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
    final data = _extractChartData(
      widget.node,
      widget.controller,
      widget.extraScope,
      qy,
    );
    if (data.labels.isEmpty || data.series.isEmpty) {
      return _EmptyChartPlaceholder(label: '暂无趋势数据');
    }

    final unit = widget.node.literalString('unit') ?? '';
    final height = (widget.node.literalNum('height') ?? 196).clamp(
      136.0,
      320.0,
    );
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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (data.series.length > 1)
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
        if (_activeIndex != null && _activeIndex! < data.labels.length)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _ChartTooltipStrip(
              label: data.labels[_activeIndex!],
              entries: [
                for (final s in effectiveSeries)
                  (
                    name: s.label,
                    color: s.color,
                    value:
                        '${UiBlockController.formatValue(s.values[_activeIndex!])}${unit.isEmpty ? '' : ' $unit'}',
                  ),
              ],
            ),
          ),
        SizedBox(
          height: height,
          child: LayoutBuilder(
            builder: (context, constraints) {
              void selectAt(double dx) {
                const leftPad = 42.0;
                const rightPad = 50.0;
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

              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => selectAt(d.localPosition.dx),
                onHorizontalDragUpdate: (d) => selectAt(d.localPosition.dx),
                child: CustomPaint(
                  size: Size(constraints.maxWidth, height),
                  painter: _LineChartPainter(
                    labels: data.labels,
                    series: effectiveSeries,
                    minVal: minVal,
                    maxVal: maxVal,
                    activeIndex: _activeIndex,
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
}

class _LineChartPainter extends CustomPainter {
  const _LineChartPainter({
    required this.labels,
    required this.series,
    required this.minVal,
    required this.maxVal,
    required this.activeIndex,
    required this.qy,
  });

  final List<String> labels;
  final List<_ChartSeries> series;
  final double minVal;
  final double maxVal;
  final int? activeIndex;
  final QiaoyueColors qy;

  @override
  void paint(Canvas canvas, Size size) {
    const leftPad = 42.0;
    const rightPad = 50.0;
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
        text: TextSpan(text: _fmtAxisNum(val), style: axisStyle),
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

    // 点击竖向准线
    if (activeIndex != null && activeIndex! < n) {
      final cx = xAt(activeIndex!);
      final p = Paint()
        ..color = qy.outline
        ..strokeWidth = 1;
      var y = topPad;
      while (y < topPad + plotH) {
        canvas.drawLine(
          Offset(cx, y),
          Offset(cx, math.min(y + 3, topPad + plotH)),
          p,
        );
        y += 6;
      }
    }

    // 绘制折线并收集右端末点标签做 14dp 避让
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
      endLabels.add((y: lastPt.dy, text: _fmtAxisNum(lastVal), color: s.color));

      if (activeIndex != null && activeIndex! < s.values.length) {
        final ap = Offset(xAt(activeIndex!), yAt(s.values[activeIndex!]));
        canvas.drawCircle(ap, 5, Paint()..color = qy.surface);
        canvas.drawCircle(ap, 3.5, Paint()..color = s.color);
      }
    }

    // 末点数值标签避让（最小间距 14dp）
    endLabels.sort((a, b) => a.y.compareTo(b.y));
    var prevY = -100.0;
    for (final item in endLabels) {
      final drawY = math
          .max(item.y, prevY + 14.0)
          .clamp(topPad + 6, topPad + plotH - 4);
      prevY = drawY;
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
      tp.paint(canvas, Offset(leftPad + plotW + 6, drawY - tp.height / 2));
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
      final lx = (xAt(i) - tp.width / 2).clamp(leftPad, size.width - tp.width);
      tp.paint(canvas, Offset(lx, topPad + plotH + 6));
    }
  }

  @override
  bool shouldRepaint(_LineChartPainter old) => true;
}

/// 饼图 / 环图（规范 03：最多 5 片 + 第 6 类起自动并入「其他」，2dp surface 分隔缝）。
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
    if (raw is! List || raw.isEmpty) {
      return const _EmptyChartPlaceholder(label: '暂无占比数据');
    }

    final labelKey = widget.node.literalString('labelKey') ?? 'label';
    final valKey = widget.node.literalString('valueKey') ?? 'value';
    final donut = widget.node.literalBool('donut', fallback: true);
    final unit = widget.node.literalString('unit') ?? '';

    final rawSlices = <({String label, double value})>[];
    for (final item in raw) {
      if (item is Map) {
        final label = (item[labelKey] ?? item['name'] ?? item['x'] ?? '')
            .toString();
        final v = _toDouble(item[valKey] ?? item['y'] ?? item['amount']);
        if (v > 0) rawSlices.add((label: label, value: v));
      }
    }
    if (rawSlices.isEmpty) {
      return const _EmptyChartPlaceholder(label: '暂无正数占比');
    }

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

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 320;
        final chartSize = compact ? 132.0 : 148.0;
        final pie = SizedBox(
          width: chartSize,
          height: chartSize,
          child: CustomPaint(
            painter: _PieChartPainter(
              slices: slices,
              total: total,
              donut: donut,
              selected: _selected,
              surface: qy.surface,
            ),
          ),
        );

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
                    color: _selected == i ? qy.sel : Colors.transparent,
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
                      Text(
                        '${(slices[i].value / total * 100).toStringAsFixed(1)}%',
                        style: QiaoyueTypography.mono(
                          fontSize: 11,
                          height: 16,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                      ),
                      if (unit.isNotEmpty) ...[
                        const SizedBox(width: 4),
                        Text(
                          '${UiBlockController.formatValue(slices[i].value)} $unit',
                          style: QiaoyueTypography.mono(
                            fontSize: 11,
                            height: 16,
                            color: qy.ink2,
                          ),
                        ),
                      ],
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
    );
  }
}

class _PieChartPainter extends CustomPainter {
  const _PieChartPainter({
    required this.slices,
    required this.total,
    required this.donut,
    required this.selected,
    required this.surface,
  });

  final List<({String label, double value, Color color})> slices;
  final double total;
  final bool donut;
  final int? selected;
  final Color surface;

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
          ..color = surface
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      startAngle += sweep;
    }

    if (donut) {
      canvas.drawCircle(center, baseR * 0.54, Paint()..color = surface);
    }
  }

  @override
  bool shouldRepaint(_PieChartPainter old) => true;
}

/// 热力图（单色阶饱和度分层 + 点按单元格摘要）。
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
        matrix.add([for (final cell in row) _toDouble(cell)]);
      }
    }
    if (matrix.isEmpty) {
      return const _EmptyChartPlaceholder(label: '热力图需要二维数值数组');
    }

    var minV = double.infinity;
    var maxV = double.negativeInfinity;
    for (final r in matrix) {
      for (final v in r) {
        if (v < minV) minV = v;
        if (v > maxV) maxV = v;
      }
    }
    if ((maxV - minV).abs() < 1e-9) maxV = minV + 1;
    final baseColor =
        UiColorResolver.resolve(widget.node.literalString('color'), qy) ??
        qy.chart1;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_picked != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              '第 ${_picked!.r + 1} 行 · 第 ${_picked!.c + 1} 列：${UiBlockController.formatValue(_picked!.v)}',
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
              for (var r = 0; r < matrix.length; r++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var c = 0; c < matrix[r].length; c++) ...[
                        if (c > 0) const SizedBox(width: 3),
                        GestureDetector(
                          onTap: () => setState(() {
                            _picked = (r: r, c: c, v: matrix[r][c]);
                          }),
                          child: Container(
                            width: 24,
                            height: 24,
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

class _SeriesLegendBar extends StatelessWidget {
  const _SeriesLegendBar({
    required this.series,
    required this.hiddenKeys,
    required this.onToggle,
  });

  final List<_ChartSeries> series;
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
                    Text(
                      s.label,
                      style: TextStyle(
                        fontSize: 11,
                        height: 15 / 11,
                        color: qy.ink,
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
                Text(
                  '${e.name} ',
                  style: TextStyle(
                    fontSize: 11,
                    height: 16 / 11,
                    color: qy.ink2,
                  ),
                ),
                Text(
                  e.value,
                  style: QiaoyueTypography.mono(
                    fontSize: 11,
                    height: 16,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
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
