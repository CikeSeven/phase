import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:re_highlight/re_highlight.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import 'chat_code_highlighter.dart';
import 'chat_markdown_scroll_view.dart';

class ChatCodeBlock extends StatefulWidget {
  const ChatCodeBlock({
    required this.language,
    required this.code,
    this.closed = true,
    super.key,
  });

  final String language;
  final String code;
  final bool closed;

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
  HighlightResult? _highlight;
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
        oldWidget.closed != widget.closed) {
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

  /// 统一规范化代码正文：闭合态去除末尾单个换行，流式未闭合态同步剥离末尾等待下一行的
  /// 孤立换行或半截闭合围栏前缀（`` ` `` / `` `` `` / `~` / `~~`），确保行数单调递增、
  /// 闭合瞬间高度变化严格为 0dp。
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
    if (first != 0x60 && first != 0x7E) return false; // ` or ~
    for (var i = 1; i < trimmed.length; i++) {
      if (trimmed.codeUnitAt(i) != first) return false;
    }
    return true;
  }

  void _parseCode() {
    final code = _normalizeCode(widget.code, closed: widget.closed);
    _normalized = code;
    _lineCount = _countLines(code);
    _joinedLineNumbers = _lineCount > _individualLineNumberLimit
        ? _buildJoinedLineNumbers(_lineCount)
        : null;
    _langDisplay = ChatCodeHighlighter.formatLanguageName(widget.language);
    _isHtml = widget.language.trim().toLowerCase() == 'html';
    _highlight = widget.closed
        ? ChatCodeHighlighter.parse(widget.language, code)
        : null;
    _span = null;
    _spanThemeKey = null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final qy = context.qy;
    final reduced = AppMotion.reduce(context);
    final showLineNumbers = _lineCount > 1 && !_wrapLines;

    final copyIcon = Icon(
      _copied ? LucideIcons.check : LucideIcons.copy,
      key: ValueKey(_copied),
      size: 16,
      color: _copied ? qy.ready : qy.ink2,
    );

    final codeStyle = TextStyle(
      fontFamily: kGptMarkdownMonoFontFamily,
      package: kGptMarkdownFontPackage,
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
      _span = ChatCodeHighlighter.render(
        context,
        _highlight,
        _normalized,
        codeStyle,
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
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                _langDisplay,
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
                          icon: Icon(LucideIcons.eye, size: 16, color: qy.ink2),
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
                        icon: Icon(
                          _wrapLines
                              ? LucideIcons.alignLeft
                              : LucideIcons.wrapText,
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
                          Padding(
                            padding: const EdgeInsets.only(right: 12),
                            child: _joinedLineNumbers != null
                                ? Text(
                                    _joinedLineNumbers!,
                                    textAlign: TextAlign.right,
                                    style: lineNumberStyle,
                                  )
                                : Column(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      for (var i = 1; i <= _lineCount; i++)
                                        Text('$i', style: lineNumberStyle),
                                    ],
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
