import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/qiaoyue_colors.dart';
import '../../../../core/theme/qiaoyue_syntax.dart';
import '../../../../core/widgets/app_snack_bar.dart';
import '../../../../core/widgets/qiaoyue_primitives.dart';
import '../../chat_markdown_scroll_view.dart';
import '../block_ir.dart';
import '../block_renderer.dart';
import 'chart_painters.dart';
import '../../../../core/widgets/icons/icons.dart';

enum _ChartViewMode { visual, table, source }

/// Pure Flutter native declarative chart renderer (zero WebView, 120Hz CustomPainter).
class ChartBlockRenderer implements BlockRenderer {
  const ChartBlockRenderer();

  @override
  Widget build(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload as ChartBlockPayload;
    return _ChartCard(payload: payload);
  }
}

class _ChartCard extends StatefulWidget {
  const _ChartCard({required this.payload});

  final ChartBlockPayload payload;

  @override
  State<_ChartCard> createState() => _ChartCardState();
}

class _ChartCardState extends State<_ChartCard> {
  _ChartViewMode _mode = _ChartViewMode.visual;
  int? _activeIndex;
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _typeLabel(ChartTypeIR t) => switch (t) {
    ChartTypeIR.line => '折线图',
    ChartTypeIR.bar => '柱状图',
    ChartTypeIR.area => '面积图',
    ChartTypeIR.pie => '饼图',
    ChartTypeIR.donut => '环形图',
    ChartTypeIR.scatter => '散点图',
    ChartTypeIR.radar => '雷达图',
  };

  Future<void> _copySource() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.payload.rawSource));
      if (!mounted) return;
      _timer?.cancel();
      setState(() => _copied = true);
      _timer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _copied = false);
      });
    } on PlatformException {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('复制失败，请重试')));
    }
  }

  void _handlePointer(Offset localPos, Size boxSize) {
    final p = widget.payload;
    if (!p.valid || p.series.isEmpty) return;
    if (p.chartType == ChartTypeIR.pie || p.chartType == ChartTypeIR.donut) {
      final values = p.series.first.values;
      final total = values.fold<double>(0, (acc, v) => acc + math.max(0, v));
      if (total <= 0) return;
      final center = Offset(boxSize.width / 2, boxSize.height / 2);
      var angle =
          math.atan2(localPos.dy - center.dy, localPos.dx - center.dx) +
          math.pi / 2;
      if (angle < 0) angle += math.pi * 2;
      var acc = 0.0;
      for (var i = 0; i < values.length; i++) {
        acc += (math.max(0.0, values[i]) / total) * math.pi * 2;
        if (angle <= acc) {
          if (_activeIndex != i) setState(() => _activeIndex = i);
          return;
        }
      }
      return;
    }
    final count = math.max(
      p.categories.length,
      p.series.fold<int>(
        0,
        (m, s) => math.max(m, math.max(s.values.length, s.points.length)),
      ),
    );
    if (count <= 0) return;
    final plotLeft = 44.0;
    final plotWidth = math.max(1.0, boxSize.width - 60.0);
    final ratio = ((localPos.dx - plotLeft) / plotWidth).clamp(0.0, 1.0);
    final idx = (ratio * (count - 1)).round().clamp(0, count - 1);
    if (_activeIndex != idx) setState(() => _activeIndex = idx);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final syntax = QiaoyueSyntaxPalette.of(context);
    final palette = qiaoyueChartPalette(syntax);
    final p = widget.payload;
    final lineCount = p.rawSource.isEmpty ? 0 : p.rawSource.split('\n').length;
    final headerText = !p.closed
        ? '图表构建中 · $lineCount 行'
        : (p.title != null && p.title!.isNotEmpty
              ? '${p.title} · ${_typeLabel(p.chartType)}'
              : _typeLabel(p.chartType));

    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
        child: Material(
          color: qy.surface,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.innerAll,
            side: BorderSide(color: qy.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              SelectionContainer.disabled(
                child: Container(
                  color: qy.code,
                  padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
                  child: Row(
                    children: [
                      QiaoyueIcon(QiaoyueIcons.chart, size: 15, color: qy.ink2),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          headerText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 18 / 12,
                            fontWeight: FontWeight.w600,
                            color: p.closed ? qy.ink2 : qy.accent,
                            fontFeatures: QiaoyueTypography.tabularFeatures,
                          ),
                        ),
                      ),
                      if (p.closed && p.valid) ...[
                        IconButton(
                          tooltip: _mode == _ChartViewMode.table
                              ? '切换图表'
                              : '查看数据表',
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: () => setState(() {
                            _mode = _mode == _ChartViewMode.table
                                ? _ChartViewMode.visual
                                : _ChartViewMode.table;
                          }),
                          icon: QiaoyueIcon(
                            QiaoyueIcons.table,
                            size: 15,
                            color: _mode == _ChartViewMode.table
                                ? qy.accent
                                : qy.ink2,
                          ),
                        ),
                        IconButton(
                          tooltip: _mode == _ChartViewMode.source
                              ? '切换图表'
                              : '查看源码',
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: () => setState(() {
                            _mode = _mode == _ChartViewMode.source
                                ? _ChartViewMode.visual
                                : _ChartViewMode.source;
                          }),
                          icon: QiaoyueIcon(
                            QiaoyueIcons.code,
                            size: 15,
                            color: _mode == _ChartViewMode.source
                                ? qy.accent
                                : qy.ink2,
                          ),
                        ),
                      ],
                      IconButton(
                        tooltip: _copied ? '已复制数据' : '复制图表数据',
                        style: IconButton.styleFrom(
                          minimumSize: const Size.square(32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          padding: EdgeInsets.zero,
                        ),
                        onPressed: _copySource,
                        icon: QiaoyueAnimatedIcon.trigger(
                          QiaoyueMotions.copy,
                          trigger: _copied ? true : null,
                          icon: _copied
                              ? QiaoyueIcons.confirm
                              : QiaoyueIcons.copy,
                          size: 15,
                          color: _copied ? qy.ready : qy.ink2,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const QiaoyueDashedDivider(),
              if (!p.closed || !p.valid || _mode == _ChartViewMode.source)
                _buildSourceOrError(qy, p)
              else if (_mode == _ChartViewMode.table)
                _buildDataTable(qy, p)
              else
                _buildChartCanvas(qy, palette, p),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildChartCanvas(
    QiaoyueColors qy,
    List<Color> palette,
    ChartBlockPayload p,
  ) {
    return SelectionContainer.disabled(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_activeIndex != null) _buildTooltipBar(qy, palette, p),
            SizedBox(
              height: 210,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final boxSize = Size(
                    constraints.maxWidth,
                    constraints.maxHeight,
                  );
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (d) => _handlePointer(d.localPosition, boxSize),
                    onHorizontalDragUpdate: (d) =>
                        _handlePointer(d.localPosition, boxSize),
                    child: CustomPaint(
                      size: boxSize,
                      painter: QiaoyueChartPainter(
                        payload: p,
                        colors: qy,
                        palette: palette,
                        activeIndex: _activeIndex,
                      ),
                    ),
                  );
                },
              ),
            ),
            if (p.series.length > 1 ||
                p.chartType == ChartTypeIR.pie ||
                p.chartType == ChartTypeIR.donut) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 6,
                children:
                    (p.chartType == ChartTypeIR.pie ||
                        p.chartType == ChartTypeIR.donut)
                    ? [
                        for (var i = 0; i < p.categories.length; i++)
                          _LegendChip(
                            color: palette[i % palette.length],
                            label: p.categories[i],
                            qy: qy,
                          ),
                      ]
                    : [
                        for (final s in p.series)
                          _LegendChip(
                            color: palette[s.colorSlot % palette.length],
                            label: s.name,
                            qy: qy,
                          ),
                      ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTooltipBar(
    QiaoyueColors qy,
    List<Color> palette,
    ChartBlockPayload p,
  ) {
    final idx = _activeIndex!;
    final cat = idx < p.categories.length ? p.categories[idx] : '#${idx + 1}';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.tagAll,
        border: Border.all(color: qy.line),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            cat,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: qy.ink,
            ),
          ),
          for (final s in p.series)
            if (idx < s.values.length)
              Text(
                '${s.name}: ${s.values[idx]}',
                style: QiaoyueTypography.mono(
                  fontSize: 11.5,
                  height: 16,
                  color: palette[s.colorSlot % palette.length],
                ),
              )
            else if (idx < s.points.length)
              Text(
                '${s.name}: (${s.points[idx].x}, ${s.points[idx].y})',
                style: QiaoyueTypography.mono(
                  fontSize: 11.5,
                  height: 16,
                  color: palette[s.colorSlot % palette.length],
                ),
              ),
        ],
      ),
    );
  }

  Widget _buildDataTable(QiaoyueColors qy, ChartBlockPayload p) {
    final rowCount = math.max(
      p.categories.length,
      p.series.fold<int>(0, (m, s) => math.max(m, s.values.length)),
    );
    return ChatMarkdownScrollView(
      padding: const EdgeInsets.all(10),
      child: Table(
        defaultColumnWidth: const IntrinsicColumnWidth(),
        border: TableBorder(
          horizontalInside: BorderSide(color: qy.dashed, width: 0.8),
        ),
        children: [
          TableRow(
            decoration: BoxDecoration(color: qy.code),
            children: [
              _dataCell(p.xLabel ?? '类别', qy, bold: true),
              for (final s in p.series) _dataCell(s.name, qy, bold: true),
            ],
          ),
          for (var i = 0; i < rowCount; i++)
            TableRow(
              children: [
                _dataCell(
                  i < p.categories.length ? p.categories[i] : '${i + 1}',
                  qy,
                ),
                for (final s in p.series)
                  _dataCell(
                    i < s.values.length
                        ? s.values[i].toString()
                        : (i < s.points.length
                              ? '(${s.points[i].x}, ${s.points[i].y})'
                              : '—'),
                    qy,
                    mono: true,
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _dataCell(
    String text,
    QiaoyueColors qy, {
    bool bold = false,
    bool mono = false,
  }) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    child: Text(
      text,
      style: mono
          ? QiaoyueTypography.mono(fontSize: 12, height: 18, color: qy.ink)
          : TextStyle(
              fontSize: 12.5,
              height: 18 / 12.5,
              fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
              color: qy.ink,
            ),
    ),
  );

  Widget _buildSourceOrError(QiaoyueColors qy, ChartBlockPayload p) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (p.closed && !p.valid && p.errorHint != null)
          Container(
            color: qy.errBg,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                QiaoyueIcon(QiaoyueIcons.error, size: 14, color: qy.err),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    p.errorHint!,
                    style: TextStyle(fontSize: 12, color: qy.err),
                  ),
                ),
              ],
            ),
          ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 200),
          child: SingleChildScrollView(
            child: ChatMarkdownScrollView(
              padding: const EdgeInsets.all(12),
              child: Text(
                p.rawSource,
                style: QiaoyueTypography.mono(
                  fontSize: 12,
                  height: 18,
                  color: qy.ink3,
                  tabular: false,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _LegendChip extends StatelessWidget {
  const _LegendChip({
    required this.color,
    required this.label,
    required this.qy,
  });

  final Color color;
  final String label;
  final QiaoyueColors qy;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(fontSize: 11.5, height: 16 / 11.5, color: qy.ink2),
        ),
      ],
    );
  }
}
