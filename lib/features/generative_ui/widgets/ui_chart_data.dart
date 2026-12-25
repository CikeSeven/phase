import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../models/ui_node.dart';
import '../state/ui_block_controller.dart';
import 'ui_color_resolver.dart';

/// 归一化后的单条图表数据系列（保证 [values] 与 [ChartData.labels] 等长）。
class ChartSeries {
  const ChartSeries({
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

/// 归一化后的图表数据集（供 `BarChart` / `LineChart` 共享）。
class ChartData {
  const ChartData({required this.labels, required this.series});
  final List<String> labels;
  final List<ChartSeries> series;
}

/// 将图表节点属性解析为统一 [ChartData]。
///
/// 支持三种常见声明形态：
/// 1. 显式内嵌数组：`labels={[...]}` + `series={[{name, values: [...], color?}]}`（可与 `data` 共存）；
/// 2. 纯数值序列：`data`/`values` 为数值数组或逗号分隔数字串，可选配 `labels`；
/// 3. 行对象数组：`data={[{label, a, b}]}`，配合 `series` 列映射、`y`/`yKey` 或自动探测数值列。
///
/// 按设计规范前 5 系列取 `chart1..chart5`，第 6 系列起自动汇总为「其他」（`ink2`）。
ChartData extractChartData(
  UiNode node,
  UiBlockController controller,
  Map<String, Object?> scope,
  QiaoyueColors qy,
) {
  final rawData = controller.evalAttr(
    node.attr('data') ?? node.attr('items') ?? node.attr('values'),
    extra: scope,
  );
  final rawLabels = controller.evalAttr(node.attr('labels'), extra: scope);
  final explicitLabels = parseChartStringList(rawLabels);
  final seriesAttr = controller.evalAttr(node.attr('series'), extra: scope);

  // 1. 优先识别 series 内自带 values/data 数组的形态（BarChart/LineChart 常用契约）
  if (seriesAttr is List && _hasInlineSeriesValues(seriesAttr)) {
    final extracted =
        <({String key, String label, String? color, List<double> values})>[];
    var maxLen = 0;
    for (var i = 0; i < seriesAttr.length; i++) {
      final item = seriesAttr[i];
      if (item is! Map) continue;
      final vals = _parseNumericList(item['values'] ?? item['data']);
      if (vals == null) continue;
      final name =
          (item['label'] ?? item['name'] ?? item['key'] ?? '系列 ${i + 1}')
              .toString()
              .trim();
      final key = (item['key'] ?? item['name'] ?? item['label'] ?? 's$i')
          .toString()
          .trim();
      extracted.add((
        key: key.isEmpty ? 's$i' : key,
        label: name.isEmpty ? '系列 ${i + 1}' : name,
        color: item['color']?.toString(),
        values: vals,
      ));
      if (vals.length > maxLen) maxLen = vals.length;
    }
    if (extracted.isEmpty) {
      return const ChartData(labels: [], series: []);
    }

    var labels = explicitLabels;
    if (labels.isEmpty && rawData is List && rawData.isNotEmpty) {
      labels = _extractLabelsFromRows(rawData, node);
    }
    final targetLen = labels.isNotEmpty ? labels.length : maxLen;
    if (targetLen == 0) {
      return const ChartData(labels: [], series: []);
    }
    if (labels.isEmpty) {
      labels = [for (var i = 0; i < targetLen; i++) '${i + 1}'];
    }
    return ChartData(
      labels: labels,
      series: _capSeries(
        [
          for (final e in extracted)
            (
              key: e.key,
              label: e.label,
              color: e.color,
              values: _alignLength(e.values, targetLen),
            ),
        ],
        targetLen,
        qy,
      ),
    );
  }

  // 2. 纯数值数组或逗号分隔数字串（例如 values="120,180,150" + labels="1月,2月,3月"）
  final directNums = _parseNumericList(rawData);
  if (directNums != null && directNums.isNotEmpty) {
    final targetLen = explicitLabels.isNotEmpty
        ? explicitLabels.length
        : directNums.length;
    final labels = explicitLabels.isNotEmpty
        ? explicitLabels
        : [for (var i = 0; i < targetLen; i++) '${i + 1}'];
    final seriesLabel = controller
        .evalString(node.attr('seriesLabel'), extra: scope)
        .trim();
    return ChartData(
      labels: labels,
      series: [
        ChartSeries(
          key: 'value',
          label: seriesLabel.isEmpty ? '数值' : seriesLabel,
          color: UiColorResolver.seriesColor(0, qy),
          values: _alignLength(directNums, targetLen),
        ),
      ],
    );
  }

  // 3. 行对象数组 `[{label, a, b}]`
  if (rawData is! List || rawData.isEmpty) {
    return const ChartData(labels: [], series: []);
  }
  final rows = [
    for (final item in rawData)
      if (item is Map) Map<String, Object?>.from(item),
  ];
  if (rows.isEmpty) return const ChartData(labels: [], series: []);

  final resolvedXKey = _resolveXKey(rows.first, node);
  final labels = explicitLabels.isNotEmpty
      ? _alignLabels(explicitLabels, rows.length)
      : [for (final r in rows) UiBlockController.formatValue(r[resolvedXKey])];

  final yAttr = node.literalString('y') ?? node.literalString('yKey');
  final seriesDefs = <({String key, String label, String? color})>[];
  if (seriesAttr is List) {
    for (final s in seriesAttr) {
      if (s is String && s.trim().isNotEmpty) {
        seriesDefs.add((key: s.trim(), label: s.trim(), color: null));
      } else if (s is Map) {
        final k = (s['key'] ?? s['field'] ?? s['name'] ?? '').toString().trim();
        if (k.isNotEmpty) {
          seriesDefs.add((
            key: k,
            label: (s['label'] ?? s['name'] ?? k).toString(),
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
    for (final entry in rows.first.entries) {
      if (entry.key == resolvedXKey) continue;
      if (entry.value is num ||
          double.tryParse(entry.value?.toString() ?? '') != null) {
        seriesDefs.add((key: entry.key, label: entry.key, color: null));
      }
    }
  }
  if (seriesDefs.isEmpty) {
    return const ChartData(labels: [], series: []);
  }

  return ChartData(
    labels: labels,
    series: _capSeries(
      [
        for (final def in seriesDefs)
          (
            key: def.key,
            label: def.label,
            color: def.color,
            values: [for (final r in rows) parseChartNumber(r[def.key])],
          ),
      ],
      rows.length,
      qy,
    ),
  );
}

bool _hasInlineSeriesValues(List<Object?> list) {
  for (final item in list) {
    if (item is Map &&
        (item.containsKey('values') || item.containsKey('data'))) {
      final v = item['values'] ?? item['data'];
      if (v is List || v is String) return true;
    }
  }
  return false;
}

List<double>? _parseNumericList(Object? raw) {
  if (raw is List) {
    if (raw.isEmpty) return const [];
    final firstNonNull = raw.cast<Object?>().firstWhere(
      (e) => e != null,
      orElse: () => null,
    );
    if (firstNonNull is Map) return null;
    if (firstNonNull is! num &&
        double.tryParse(firstNonNull?.toString().trim() ?? '') == null) {
      return null;
    }
    return [for (final item in raw) parseChartNumber(item)];
  }
  if (raw is String && raw.trim().isNotEmpty) {
    final parts = raw.split(',');
    final nums = <double>[];
    for (final part in parts) {
      final parsed = double.tryParse(part.trim());
      if (parsed == null || !parsed.isFinite) return null;
      nums.add(parsed);
    }
    return nums;
  }
  return null;
}

List<String> _extractLabelsFromRows(List<Object?> rawData, UiNode node) {
  final rows = [
    for (final item in rawData)
      if (item is Map) Map<String, Object?>.from(item),
  ];
  if (rows.isEmpty) return const [];
  final xKey = _resolveXKey(rows.first, node);
  return [for (final r in rows) UiBlockController.formatValue(r[xKey])];
}

String _resolveXKey(Map<String, Object?> firstRow, UiNode node) {
  final xKey = node.literalString('x') ?? node.literalString('xKey') ?? 'label';
  if (firstRow.containsKey(xKey)) return xKey;
  if (firstRow.containsKey('x')) return 'x';
  if (firstRow.containsKey('name')) return 'name';
  return firstRow.keys.first;
}

List<double> _alignLength(List<double> src, int targetLen) {
  if (src.length == targetLen) return src;
  if (src.length > targetLen) return src.sublist(0, targetLen);
  return [...src, for (var i = src.length; i < targetLen; i++) 0.0];
}

List<String> _alignLabels(List<String> src, int targetLen) {
  if (src.length == targetLen) return src;
  if (src.length > targetLen) return src.sublist(0, targetLen);
  return [...src, for (var i = src.length; i < targetLen; i++) '${i + 1}'];
}

List<ChartSeries> _capSeries(
  List<({String key, String label, String? color, List<double> values})> raw,
  int length,
  QiaoyueColors qy,
) {
  final built = <ChartSeries>[];
  final overflow = List<double>.filled(length, 0);
  var hasOverflow = false;

  for (var idx = 0; idx < raw.length; idx++) {
    final def = raw[idx];
    if (idx < 5) {
      final color =
          UiColorResolver.resolve(def.color, qy) ??
          UiColorResolver.seriesColor(idx, qy);
      built.add(
        ChartSeries(
          key: def.key,
          label: def.label,
          color: color,
          values: def.values,
        ),
      );
    } else {
      hasOverflow = true;
      for (var i = 0; i < math.min(length, def.values.length); i++) {
        overflow[i] += def.values[i];
      }
    }
  }
  if (hasOverflow) {
    built.add(
      ChartSeries(key: '_other', label: '其他', color: qy.ink2, values: overflow),
    );
  }
  return built;
}

/// 解析字符串列表属性（支持 `List` 与逗号分隔字符串）。
List<String> parseChartStringList(Object? raw) {
  if (raw is List) {
    return [for (final item in raw) UiBlockController.formatValue(item)];
  }
  if (raw is String && raw.trim().isNotEmpty) {
    return [
      for (final seg in raw.split(','))
        if (seg.trim().isNotEmpty) seg.trim(),
    ];
  }
  return const [];
}

double parseChartNumber(Object? v) {
  if (v is num) return v.isFinite ? v.toDouble() : 0.0;
  if (v is String) {
    final p = double.tryParse(v.trim());
    if (p != null && p.isFinite) return p;
  }
  return 0.0;
}

String formatAxisNumber(double v) {
  if (!v.isFinite) return '0';
  final abs = v.abs();
  if (abs >= 1e8) return '${(v / 1e8).toStringAsFixed(1)}亿';
  if (abs >= 1e4) return '${(v / 1e4).toStringAsFixed(1)}万';
  if (v == v.truncateToDouble()) return v.truncate().toString();
  return v.toStringAsFixed(1);
}
