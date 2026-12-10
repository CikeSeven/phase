import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/theme/qiaoyue_syntax.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import 'chat_code_highlighter.dart';
import 'chat_markdown_scroll_view.dart';
import '../../core/widgets/icons/icons.dart';

/// Qiaoyue code block widget consuming precomputed Rust UTF-16 `Uint32List` highlights
/// (or highlighting on-demand via Rust `ChatCodeHighlighter`). Preserves line numbers,
/// soft-wrap toggle, one-tap copy, HTML preview entrypoint, and 0dp anti-jitter closing.
class ChatCodeBlock extends StatefulWidget {
  const ChatCodeBlock({
    required this.language,
    required this.code,
    this.closed = true,
    this.precomputedHighlights,
    this.metaTitle,
    super.key,
  });

  final String language;
  final String code;
  final bool closed;

  /// Optional flat `[u16Start, u16End, slotId, ...]` precomputed by `phase-doc`.
  final Uint32List? precomputedHighlights;

  /// Optional meta info from fence header (e.g. `title="app.dart"`).
  final String? metaTitle;

  @override
  State<ChatCodeBlock> createState() => _ChatCodeBlockState();
}

class _ChatCodeBlockState extends State<ChatCodeBlock> {
  static const int _individualLineNumberLimit = 12;

  String _normalized = '';
  int _lineCount = 1;
  String _langDisplay = '代码';
  String? _joinedLineNumbers;
  bool _isHtml = false;
  CodeHighlightData? _highlight;
  TextSpan? _span;
  (Brightness, int, int, int)? _spanThemeKey;

  Timer? _copyFeedbackTimer;
  bool _copying = false;
  bool _copied = false;
  bool _previewOpen = false;
  bool _wrapLines = false;

  @override
  void initState() {
    super.initState();
    _parseCode();
  }

  @override
  void didUpdateWidget(ChatCodeBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code) {
      _copyFeedbackTimer?.cancel();
      _copied = false;
    }
    if (oldWidget.code != widget.code ||
        oldWidget.language != widget.language ||
        oldWidget.closed != widget.closed ||
        !identical(
          oldWidget.precomputedHighlights,
          widget.precomputedHighlights,
        )) {
      _parseCode();
    }
  }

  @override
  void dispose() {
    _copyFeedbackTimer?.cancel();
    super.dispose();
  }

  static int _countLines(String text) {
    var count = 1;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 0x0A) count++;
    }
    return count;
  }

  static String _buildJoinedLineNumbers(int lineCount) {
    final buffer = StringBuffer();
    for (var i = 1; i <= lineCount; i++) {
      if (i > 1) buffer.write('\n');
      buffer.write(i);
    }
    return buffer.toString();
  }

  static String _normalizeCode(String raw, {required bool closed}) {
    if (raw.isEmpty) return raw;
    if (closed) {
      return raw.endsWith('\n') ? raw.substring(0, raw.length - 1) : raw;
    }
    final lastNewline = raw.lastIndexOf('\n');
    if (lastNewline >= 0) {
      final tail = raw.substring(lastNewline + 1).trim();
      if (tail.isEmpty || _isPartialClosingFence(tail)) {
        return raw.substring(0, lastNewline);
      }
      return raw;
    }
    return _isPartialClosingFence(raw.trim()) ? '' : raw;
  }

  static bool _isPartialClosingFence(String trimmed) {
    if (trimmed.isEmpty || trimmed.length > 2) return false;
    final first = trimmed.codeUnitAt(0);
    if (first != 0x60 && first != 0x7E) return false;
    for (var i = 1; i < trimmed.length; i++) {
      if (trimmed.codeUnitAt(i) != first) return false;
    }
    return true;
  }

  void _parseCode() {
    final pre = widget.precomputedHighlights;
    final code = pre != null
        ? widget.code
        : _normalizeCode(widget.code, closed: widget.closed);
    _normalized = code;
    _lineCount = _countLines(code);
    _joinedLineNumbers = _lineCount > _individualLineNumberLimit
        ? _buildJoinedLineNumbers(_lineCount)
        : null;
    _langDisplay = ChatCodeHighlighter.formatLanguageName(widget.language);
    _isHtml = widget.language.trim().toLowerCase() == 'html';
    if (pre != null && pre.isNotEmpty) {
      _highlight = CodeHighlightData(runs: pre);
    } else if (widget.closed) {
      _highlight = ChatCodeHighlighter.parse(widget.language, code);
    } else {
      _highlight = null;
    }
    _span = null;
    _spanThemeKey = null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final showLineNumbers = _lineCount > 1 && !_wrapLines;

    final copyIcon = QiaoyueIcon(
      _copied ? QiaoyueIcons.confirm : QiaoyueIcons.copy,
      key: ValueKey(_copied),
      size: 16,
      color: _copied ? qy.ready : qy.ink2,
    );

    final codeStyle = TextStyle(
      fontFamily: 'monospace',
      fontFamilyFallback: QiaoyueTypography.monoFallback,
      fontSize: 12.5,
      height: 19 / 12.5,
      color: qy.ink,
    );

    final themeKey = (
      theme.brightness,
      qy.ink.toARGB32(),
      qy.ink2.toARGB32(),
      qy.err.toARGB32(),
    );
    if (_span == null || _spanThemeKey != themeKey) {
      _span = _highlight == null
          ? TextSpan(text: _normalized, style: codeStyle)
          : ChatCodeHighlighter.renderFromRuns(
              runs: _highlight!.runs,
              code: _normalized,
              style: codeStyle,
              palette: QiaoyueSyntaxPalette.of(context),
            );
      _spanThemeKey = themeKey;
    }

    final lineNumberStyle = codeStyle.copyWith(
      color: qy.ink2.withValues(alpha: 0.55),
      fontFeatures: QiaoyueTypography.tabularFeatures,
    );

    return RepaintBoundary(
      child: MediaQuery.withNoTextScaling(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
          child: Material(
            color: qy.code,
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
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  widget.metaTitle != null &&
                                          widget.metaTitle!.isNotEmpty
                                      ? '$_langDisplay · ${widget.metaTitle}'
                                      : _langDisplay,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 18 / 12,
                                    color: qy.ink2,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (_lineCount > 1) ...[
                                const SizedBox(width: 6),
                                Text(
                                  '$_lineCount 行',
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 18 / 12,
                                    color: qy.ink2,
                                    fontFeatures:
                                        QiaoyueTypography.tabularFeatures,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (_isHtml)
                          IconButton(
                            tooltip: '预览 HTML',
                            style: IconButton.styleFrom(
                              minimumSize: const Size.square(36),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              padding: EdgeInsets.zero,
                            ),
                            onPressed: _previewOpen ? null : _preview,
                            icon: QiaoyueIcon(
                              QiaoyueIcons.preview,
                              size: 16,
                              color: qy.ink2,
                            ),
                          ),
                        IconButton(
                          tooltip: _wrapLines ? '单行横滚' : '自动折行',
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(36),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: () =>
                              setState(() => _wrapLines = !_wrapLines),
                          icon: QiaoyueIcon(
                            _wrapLines
                                ? QiaoyueIcons.noWrap
                                : QiaoyueIcons.wrap,
                            size: 16,
                            color: _wrapLines ? qy.accent : qy.ink2,
                          ),
                        ),
                        Semantics(
                          liveRegion: _copied,
                          child: IconButton(
                            tooltip: _copied ? '代码已复制' : '复制代码',
                            style: IconButton.styleFrom(
                              minimumSize: const Size.square(36),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              padding: EdgeInsets.zero,
                            ),
                            onPressed: _copy,
                            icon: ExcludeSemantics(
                              child: SizedBox.square(
                                dimension: 16,
                                child: reduced
                                    ? copyIcon
                                    : AnimatedSwitcher(
                                        duration: AppMotion.effects,
                                        child: copyIcon,
                                      ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const QiaoyueDashedDivider(),
                if (_wrapLines)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text.rich(
                      _span!,
                      style: codeStyle,
                      softWrap: true,
                      textDirection: TextDirection.ltr,
                    ),
                  )
                else
                  ChatMarkdownScrollView(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (showLineNumbers)
                          SelectionContainer.disabled(
                            child: Padding(
                              padding: const EdgeInsets.only(right: 12),
                              child: _joinedLineNumbers != null
                                  ? Text(
                                      _joinedLineNumbers!,
                                      textAlign: TextAlign.right,
                                      style: lineNumberStyle,
                                    )
                                  : Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.end,
                                      children: [
                                        for (var i = 1; i <= _lineCount; i++)
                                          Text('$i', style: lineNumberStyle),
                                      ],
                                    ),
                            ),
                          ),
                        Text.rich(
                          _span!,
                          style: codeStyle,
                          softWrap: false,
                          textDirection: TextDirection.ltr,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _preview() async {
    if (_previewOpen) return;
    setState(() => _previewOpen = true);
    try {
      await context.push<void>('/html-preview', extra: _normalized);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(content: const Text('无法打开 HTML 预览，请重试')),
        );
    } finally {
      if (mounted) setState(() => _previewOpen = false);
    }
  }

  Future<void> _copy() async {
    if (_copying) return;
    _copying = true;
    final code = _normalized;
    try {
      await Clipboard.setData(ClipboardData(text: code));
      if (!mounted || _normalized != code) return;
      _copyFeedbackTimer?.cancel();
      setState(() => _copied = true);
      _copyFeedbackTimer = Timer(const Duration(seconds: 2), () {
        if (!mounted) return;
        setState(() => _copied = false);
      });
    } on PlatformException {
      if (!mounted || _normalized != code) return;
      _copyFeedbackTimer?.cancel();
      setState(() => _copied = false);
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('复制失败，请重试')));
    } finally {
      _copying = false;
    }
  }
}
