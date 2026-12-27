import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/qiaoyue_colors.dart';
import '../../../../core/widgets/app_snack_bar.dart';
import '../../chat_markdown_scroll_view.dart';
import '../block_ir.dart';
import '../block_renderer.dart';
import '../inline_span_builder.dart';
import '../../../../core/widgets/icons/icons.dart';

/// Qiaoyue GFM Table renderer: 1dp solid outer border, dashed row dividers,
/// `code` header fill, horizontal scroll, and one-tap Markdown/CSV copy.
class TableBlockRenderer implements BlockRenderer {
  const TableBlockRenderer();

  @override
  Widget build(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload as TableBlockPayload;
    if (payload.headers.isEmpty && payload.rows.isEmpty) {
      return const SizedBox.shrink();
    }
    return ChatMarkdownTableView(payload: payload, renderContext: ctx);
  }
}

class ChatMarkdownTableView extends StatefulWidget {
  const ChatMarkdownTableView({
    required this.payload,
    required this.renderContext,
    super.key,
  });

  final TableBlockPayload payload;
  final BlockRenderContext renderContext;

  @override
  State<ChatMarkdownTableView> createState() => _ChatMarkdownTableViewState();
}

class _ChatMarkdownTableViewState extends State<ChatMarkdownTableView> {
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _toCsv() {
    final buf = StringBuffer();
    void writeRow(List<TableCellIR> cells) {
      for (var i = 0; i < cells.length; i++) {
        if (i > 0) buf.write(',');
        final raw = cells[i].text.replaceAll('"', '""');
        if (raw.contains(',') || raw.contains('"') || raw.contains('\n')) {
          buf.write('"$raw"');
        } else {
          buf.write(raw);
        }
      }
      buf.writeln();
    }

    if (widget.payload.headers.isNotEmpty) writeRow(widget.payload.headers);
    for (final row in widget.payload.rows) {
      writeRow(row);
    }
    return buf.toString().trimRight();
  }

  String _toMarkdown() {
    final p = widget.payload;
    final buf = StringBuffer();
    buf.writeln('| ${p.headers.map((h) => h.text).join(' | ')} |');
    final sep = [
      for (final a in p.alignments)
        switch (a) {
          TableAlignmentIR.left => ':---',
          TableAlignmentIR.center => ':---:',
          TableAlignmentIR.right => '---:',
          TableAlignmentIR.none => '---',
        },
    ];
    buf.writeln('| ${sep.join(' | ')} |');
    for (final r in p.rows) {
      buf.writeln('| ${r.map((c) => c.text).join(' | ')} |');
    }
    return buf.toString().trimRight();
  }

  Future<void> _copy(String data, String label) async {
    try {
      await Clipboard.setData(ClipboardData(text: data));
      if (!mounted) return;
      _timer?.cancel();
      setState(() => _copied = true);
      _timer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _copied = false);
      });
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(label)));
    } on PlatformException {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('复制失败，请重试')));
    }
  }

  TextAlign _alignFor(int col) {
    if (col >= widget.payload.alignments.length) return TextAlign.start;
    return switch (widget.payload.alignments[col]) {
      TableAlignmentIR.left => TextAlign.left,
      TableAlignmentIR.center => TextAlign.center,
      TableAlignmentIR.right => TextAlign.right,
      TableAlignmentIR.none => TextAlign.start,
    };
  }

  // 部分 TeX 装饰符用 LayoutBuilder 绘制，不能参与 Table 的固有尺寸测量。
  // 仅为含行内公式的列预留随字号缩放的宽度，普通列继续按内容收紧。
  Map<int, TableColumnWidth> _mathColumnWidths(double fontSize) {
    final table = widget.payload;
    final width = FixedColumnWidth((fontSize * 10 + 24).clamp(56.0, 280.0));
    final widths = <int, TableColumnWidth>{};
    for (final row in [table.headers, ...table.rows]) {
      for (var col = 0; col < row.length; col++) {
        if (!widths.containsKey(col) &&
            row[col].inlines.any((item) => item is InlineMathIR)) {
          widths[col] = width;
        }
      }
    }
    return widths;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final p = widget.payload;
    final ctx = widget.renderContext;
    final headerStyle = ctx.baseTextStyle.copyWith(
      fontSize: 13,
      height: 19 / 13,
      fontWeight: FontWeight.w600,
      color: qy.ink,
    );
    final cellStyle = ctx.baseTextStyle.copyWith(
      fontSize: 13.5,
      height: 20 / 13.5,
      color: qy.ink,
    );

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
                  padding: const EdgeInsets.fromLTRB(12, 2, 4, 2),
                  child: Row(
                    children: [
                      QiaoyueIcon(QiaoyueIcons.table, size: 14, color: qy.ink2),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '表格 · ${p.rows.length} 行 × ${p.colCount} 列',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 18 / 12,
                            color: qy.ink2,
                            fontFeatures: QiaoyueTypography.tabularFeatures,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '复制 CSV',
                        style: IconButton.styleFrom(
                          minimumSize: const Size.square(32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          padding: EdgeInsets.zero,
                        ),
                        onPressed: () => _copy(_toCsv(), '已复制 CSV'),
                        icon: QiaoyueIcon(
                          QiaoyueIcons.table,
                          size: 15,
                          color: qy.ink2,
                        ),
                      ),
                      IconButton(
                        tooltip: _copied ? '已复制表格' : '复制 Markdown 表格',
                        style: IconButton.styleFrom(
                          minimumSize: const Size.square(32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          padding: EdgeInsets.zero,
                        ),
                        onPressed: () =>
                            _copy(_toMarkdown(), '已复制 Markdown 表格'),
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
              ChatMarkdownScrollView(
                child: Table(
                  columnWidths: _mathColumnWidths(
                    MediaQuery.textScalerOf(context).scale(cellStyle.fontSize!),
                  ),
                  defaultColumnWidth: const IntrinsicColumnWidth(),
                  border: TableBorder(
                    top: BorderSide(color: qy.line, width: 1),
                    horizontalInside: BorderSide(color: qy.dashed, width: 0.8),
                    verticalInside: BorderSide(color: qy.line, width: 0.6),
                  ),
                  children: [
                    if (p.headers.isNotEmpty)
                      TableRow(
                        decoration: BoxDecoration(color: qy.code),
                        children: [
                          for (var col = 0; col < p.headers.length; col++)
                            _TableCellWidget(
                              cell: p.headers[col],
                              style: headerStyle,
                              align: _alignFor(col),
                              ctx: ctx,
                            ),
                        ],
                      ),
                    for (final row in p.rows)
                      TableRow(
                        children: [
                          for (var col = 0; col < p.colCount; col++)
                            _TableCellWidget(
                              cell: col < row.length
                                  ? row[col]
                                  : const TableCellIR(text: '', inlines: []),
                              style: cellStyle,
                              align: _alignFor(col),
                              ctx: ctx,
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TableCellWidget extends StatelessWidget {
  const _TableCellWidget({
    required this.cell,
    required this.style,
    required this.align,
    required this.ctx,
  });

  final TableCellIR cell;
  final TextStyle style;
  final TextAlign align;
  final BlockRenderContext ctx;

  @override
  Widget build(BuildContext context) {
    final spans = cell.inlines.isEmpty
        ? <InlineSpan>[TextSpan(text: cell.text, style: style)]
        : buildInlineSpans(cell.inlines, ctx, styleOverride: style);
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 56, maxWidth: 280),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Text.rich(
          TextSpan(style: style, children: spans),
          textAlign: align,
        ),
      ),
    );
  }
}
