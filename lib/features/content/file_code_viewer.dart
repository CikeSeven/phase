import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/theme/qiaoyue_syntax.dart';
import '../chat/chat_code_highlighter.dart';

/// 格式化文件字节体积，统一供各应用内预览面板副标题展示。
String formatPreviewFileSize(int bytes) {
  if (bytes < 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// 尝试将合法 JSON 文本格式化为缩进美观的多行文本；解析失败时返回 null。
String? tryPrettyPrintJson(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final first = trimmed.codeUnitAt(0);
  if (first != 0x7B && first != 0x5B) return null; // '{' 或 '['
  try {
    final decoded = jsonDecode(trimmed);
    const encoder = JsonEncoder.withIndent('  ');
    return encoder.convert(decoded);
  } on Object {
    return null;
  }
}

/// 通用巧月语法高亮源码查看视图，供 HTML / Markdown / SVG / Mermaid / CSV 等预览页的「源码」模式复用。
///
/// 职责边界：
/// - 输入：源码文本 [code]、可选文件名/语言提示（用于推断树形词法高亮语言）、是否自动折行 [wrapLines]；
/// - 输出：支持选区复制、墨韵色板高亮、可选行号与横/纵双轴平滑滚动的代码视图。
class FileCodeViewer extends StatefulWidget {
  const FileCodeViewer({
    required this.code,
    this.fileName,
    this.language,
    this.wrapLines = true,
    this.showLineNumbers = true,
    this.padding = const EdgeInsets.fromLTRB(
      AppSpacing.l,
      AppSpacing.m,
      AppSpacing.l,
      AppSpacing.xxl,
    ),
    super.key,
  });

  final String code;
  final String? fileName;
  final String? language;
  final bool wrapLines;
  final bool showLineNumbers;
  final EdgeInsetsGeometry padding;

  @override
  State<FileCodeViewer> createState() => _FileCodeViewerState();
}

class _FileCodeViewerState extends State<FileCodeViewer> {
  static const int _maxLineNumberCount = 4000;

  CodeHighlightData? _highlight;
  String? _resolvedLanguage;
  int _lineCount = 1;
  String? _lineNumberBlock;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void didUpdateWidget(covariant FileCodeViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code ||
        oldWidget.fileName != widget.fileName ||
        oldWidget.language != widget.language) {
      _prepare();
    }
  }

  void _prepare() {
    final lang =
        widget.language ??
        (widget.fileName != null
            ? ChatCodeHighlighter.languageForPath(widget.fileName!)
            : null);
    _resolvedLanguage = lang;
    _highlight = ChatCodeHighlighter.parse(lang, widget.code);
    _lineCount = _countLines(widget.code);
    _lineNumberBlock = _lineCount > 1 && _lineCount <= _maxLineNumberCount
        ? _buildLineNumbers(_lineCount)
        : null;
  }

  static int _countLines(String text) {
    if (text.isEmpty) return 1;
    var count = 1;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 0x0A) count++;
    }
    return count;
  }

  static String _buildLineNumbers(int count) {
    final buffer = StringBuffer();
    for (var i = 1; i <= count; i++) {
      if (i > 1) buffer.write('\n');
      buffer.write(i);
    }
    return buffer.toString();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final codeStyle = QiaoyueTypography.mono(
      fontSize: 12.5,
      height: 19,
      color: qy.ink,
      tabular: false,
    );

    if (widget.code.isEmpty) {
      return Center(
        child: Text('（空文件）', style: TextStyle(fontSize: 14, color: qy.ink2)),
      );
    }

    final span = _highlight == null
        ? TextSpan(text: widget.code, style: codeStyle)
        : ChatCodeHighlighter.render(
            context,
            _highlight,
            widget.code,
            codeStyle,
            palette: QiaoyueSyntaxPalette.of(context),
          );

    final showNumbers =
        widget.showLineNumbers && !widget.wrapLines && _lineNumberBlock != null;
    final lineNumberStyle = codeStyle.copyWith(
      color: qy.ink2.withValues(alpha: 0.55),
      fontFeatures: QiaoyueTypography.tabularFeatures,
    );

    final Widget codeBody;
    if (widget.wrapLines) {
      codeBody = SingleChildScrollView(
        key: const ValueKey('file-code-viewer-scroll'),
        padding: widget.padding,
        child: SelectionArea(
          child: SizedBox(
            width: double.infinity,
            child: Text.rich(
              span,
              style: codeStyle,
              softWrap: true,
              textDirection: TextDirection.ltr,
            ),
          ),
        ),
      );
    } else {
      codeBody = SingleChildScrollView(
        key: const ValueKey('file-code-viewer-scroll'),
        padding: widget.padding,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SelectionArea(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (showNumbers)
                  SelectionContainer.disabled(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: Text(
                        _lineNumberBlock!,
                        textAlign: TextAlign.right,
                        style: lineNumberStyle,
                      ),
                    ),
                  ),
                Text.rich(
                  span,
                  style: codeStyle,
                  softWrap: false,
                  textDirection: TextDirection.ltr,
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Semantics(
      label: _resolvedLanguage == null
          ? '文件源码'
          : '${ChatCodeHighlighter.formatLanguageName(_resolvedLanguage!)} 源码',
      child: ColoredBox(color: qy.code, child: codeBody),
    );
  }
}
