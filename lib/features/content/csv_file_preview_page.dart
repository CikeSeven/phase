import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_media_preview_panel.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/attachment.dart';
import 'csv_table_parser.dart';
import 'external_file_opener.dart';
import 'file_code_viewer.dart';

/// 应用内本地 CSV / TSV 表格预览与源码查看页面。
///
/// 职责边界：
/// - 输入：本地 `.csv` 或 `.tsv` [attachment]；
/// - 输出：默认以巧月结构化表格渲染（支持横向与纵向双轴滚动、点按单元格复制、行列统计），
///   并可切换至原始文本视图、复制全文或用其他应用打开。
class CsvFilePreviewPage extends StatefulWidget {
  const CsvFilePreviewPage({required this.attachment, super.key});

  final Attachment attachment;

  @override
  State<CsvFilePreviewPage> createState() => _CsvFilePreviewPageState();
}

class _CsvFilePreviewPageState extends State<CsvFilePreviewPage> {
  static const int _maxReadBytes = 2 * 1024 * 1024;
  static const int _maxPreviewRows = 500;

  bool _loading = true;
  bool _showSource = false;
  bool _wrapLines = false;
  bool _fileTruncated = false;
  String _raw = '';
  CsvTableData? _table;
  String? _error;

  bool _copied = false;
  Timer? _copyTimer;

  bool get _isTsv {
    final ext = p.extension(widget.attachment.name).toLowerCase();
    return ext == '.tsv' ||
        widget.attachment.mimeType.toLowerCase().contains('tab-separated');
  }

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _copyTimer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final file = File(widget.attachment.localPath);
      final length = await file.length();
      final readLen = length > _maxReadBytes ? _maxReadBytes : length;
      final builder = BytesBuilder(copy: false);
      await for (final chunk in file.openRead(0, readLen)) {
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      var end = bytes.length;
      if (length > _maxReadBytes) {
        while (end > 0 && (bytes[end - 1] & 0xc0) == 0x80) {
          end--;
        }
        if (end > 0 && (bytes[end - 1] & 0x80) != 0) {
          end--;
        }
      }
      final text = utf8.decode(bytes.sublist(0, end), allowMalformed: true);
      final parsed = parseDelimitedTable(
        text,
        delimiter: _isTsv ? '\t' : ',',
        maxDataRows: _maxPreviewRows,
      );
      if (!mounted) return;
      setState(() {
        _raw = text;
        _table = parsed;
        _fileTruncated = length > _maxReadBytes;
        _loading = false;
      });
    } on FileSystemException {
      if (mounted) {
        setState(() {
          _error = '读取表格文件失败';
          _loading = false;
        });
      }
    }
  }

  Future<void> _copyText(
    BuildContext panelContext,
    String value, {
    String? snackMessage,
    bool updateHeaderIcon = false,
  }) async {
    try {
      await Clipboard.setData(ClipboardData(text: value));
      if (!mounted) return;
      if (updateHeaderIcon) {
        _copyTimer?.cancel();
        setState(() => _copied = true);
        _copyTimer = Timer(const Duration(seconds: 2), () {
          if (mounted) setState(() => _copied = false);
        });
      }
      if (snackMessage != null && panelContext.mounted) {
        ScaffoldMessenger.maybeOf(panelContext)
          ?..hideCurrentSnackBar()
          ..showSnackBar(buildAppSnackBar(content: Text(snackMessage)));
      }
    } on PlatformException {
      if (!panelContext.mounted) return;
      ScaffoldMessenger.maybeOf(panelContext)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('复制失败，请重试')));
    }
  }

  String _subtitleLabel() {
    final kind = _isTsv ? 'TSV' : 'CSV';
    final size = formatPreviewFileSize(widget.attachment.size);
    final table = _table;
    if (table == null || table.isEmpty) return '$kind · $size';
    return '$kind · ${table.totalDataRows} 行 × ${table.columnCount} 列 · $size';
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return AppMediaPreviewPanel(
      title: widget.attachment.name,
      subtitle: _subtitleLabel(),
      actions: [
        IconButton(
          key: const ValueKey('csv-preview-toggle-mode'),
          tooltip: _showSource ? '查看表格效果' : '查看源码',
          onPressed: _loading
              ? null
              : () => setState(() => _showSource = !_showSource),
          icon: QiaoyueIcon(
            _showSource ? QiaoyueIcons.table : QiaoyueIcons.code,
            size: 18,
            color: _showSource ? qy.accent : qy.ink2,
          ),
        ),
        if (_showSource)
          IconButton(
            tooltip: _wrapLines ? '单行横滚' : '自动折行',
            onPressed: () => setState(() => _wrapLines = !_wrapLines),
            icon: QiaoyueIcon(
              _wrapLines ? QiaoyueIcons.noWrap : QiaoyueIcons.wrap,
              size: 18,
              color: _wrapLines ? qy.accent : qy.ink2,
            ),
          )
        else
          Builder(
            builder: (panelContext) => IconButton(
              key: const ValueKey('csv-preview-copy'),
              tooltip: _copied ? '已复制全文' : '复制全文',
              onPressed: _loading
                  ? null
                  : () => unawaited(
                      _copyText(panelContext, _raw, updateHeaderIcon: true),
                    ),
              icon: QiaoyueAnimatedIcon.trigger(
                QiaoyueMotions.copy,
                trigger: _copied ? true : null,
                icon: _copied ? QiaoyueIcons.confirm : QiaoyueIcons.copy,
                size: 18,
                color: _copied ? qy.ready : qy.ink2,
              ),
            ),
          ),
        Builder(
          builder: (panelContext) => IconButton(
            key: const ValueKey('csv-preview-open-external'),
            tooltip: '用其他应用打开',
            onPressed: () => unawaited(
              openFileExternallyWithFeedback(panelContext, widget.attachment),
            ),
            icon: QiaoyueIcon(
              QiaoyueIcons.externalOpen,
              size: 18,
              color: qy.ink2,
            ),
          ),
        ),
      ],
      body: Builder(builder: (panelContext) => _buildBody(panelContext, qy)),
    );
  }

  Widget _buildBody(BuildContext panelContext, QiaoyueColors qy) {
    if (_loading) {
      return const Center(child: AppLoadingIndicator(semanticsLabel: '正在解析表格'));
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: QiaoyueStatusBanner(
            icon: QiaoyueIcons.error,
            title: _error!,
            tone: QiaoyuePillTone.warning,
            action: OutlinedButton(
              onPressed: () => unawaited(_load()),
              child: const Text('重试'),
            ),
          ),
        ),
      );
    }
    if (_showSource) {
      return FileCodeViewer(
        key: const ValueKey('csv-source-viewer'),
        code: _raw,
        fileName: widget.attachment.name,
        wrapLines: _wrapLines,
      );
    }

    final table = _table;
    if (table == null || table.isEmpty) {
      return Center(
        child: Text('（空表格）', style: TextStyle(fontSize: 14, color: qy.ink2)),
      );
    }

    final colCount = table.columnCount;
    String cellAt(List<String> row, int col) =>
        col < row.length ? row[col] : '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_fileTruncated || table.truncated)
          Container(
            color: qy.track,
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.l,
              vertical: AppSpacing.s,
            ),
            child: Text(
              table.truncated
                  ? '表格较大，仅预览前 $_maxPreviewRows 行（共 ${table.totalDataRows} 行）。'
                  : '文件超过 2 MiB，仅展示前 2 MiB 解析结果。',
              style: TextStyle(fontSize: 12, color: qy.ink2),
            ),
          ),
        Expanded(
          child: SingleChildScrollView(
            key: const ValueKey('csv-table-scroll'),
            padding: const EdgeInsets.all(AppSpacing.l),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Material(
                color: qy.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: AppRadius.innerAll,
                  side: BorderSide(color: qy.line),
                ),
                clipBehavior: Clip.antiAlias,
                child: Table(
                  defaultColumnWidth: const IntrinsicColumnWidth(),
                  border: TableBorder(
                    horizontalInside: BorderSide(color: qy.dashed, width: 0.9),
                    verticalInside: BorderSide(color: qy.line, width: 0.6),
                  ),
                  children: [
                    TableRow(
                      decoration: BoxDecoration(color: qy.code),
                      children: [
                        _buildHeaderCell('#', qy, numeric: true),
                        for (var c = 0; c < colCount; c++)
                          _buildHeaderCell(
                            cellAt(table.headers, c).isEmpty
                                ? '列 ${c + 1}'
                                : cellAt(table.headers, c),
                            qy,
                          ),
                      ],
                    ),
                    for (var r = 0; r < table.rows.length; r++)
                      TableRow(
                        children: [
                          _buildIndexCell('${r + 1}', qy),
                          for (var c = 0; c < colCount; c++)
                            _buildDataCell(
                              panelContext,
                              cellAt(table.rows[r], c),
                              qy,
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildHeaderCell(
    String label,
    QiaoyueColors qy, {
    bool numeric = false,
  }) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 260),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Text(
        label,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: numeric
            ? QiaoyueTypography.mono(
                fontSize: 12,
                height: 17,
                fontWeight: FontWeight.w600,
                color: qy.ink2,
              )
            : TextStyle(
                fontSize: 12.5,
                height: 18 / 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
      ),
    ),
  );

  Widget _buildIndexCell(String indexLabel, QiaoyueColors qy) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    child: Text(
      indexLabel,
      textAlign: TextAlign.right,
      style: QiaoyueTypography.mono(fontSize: 11.5, height: 17, color: qy.ink2),
    ),
  );

  Widget _buildDataCell(
    BuildContext panelContext,
    String value,
    QiaoyueColors qy,
  ) {
    final numeric = _looksNumeric(value);
    return InkWell(
      onTap: value.isEmpty
          ? null
          : () => unawaited(
              _copyText(panelContext, value, snackMessage: '已复制单元格内容'),
            ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 280),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text(
            value.isEmpty ? '—' : value,
            style: numeric
                ? QiaoyueTypography.mono(
                    fontSize: 12.5,
                    height: 18,
                    color: qy.ink,
                  )
                : TextStyle(
                    fontSize: 13,
                    height: 19 / 13,
                    color: value.isEmpty ? qy.ink2 : qy.ink,
                  ),
          ),
        ),
      ),
    );
  }

  static final RegExp _numericPattern = RegExp(r'^-?\d+(?:\.\d+)?%?$');

  static bool _looksNumeric(String value) {
    final trimmed = value.trim();
    return trimmed.isNotEmpty && _numericPattern.hasMatch(trimmed);
  }
}
