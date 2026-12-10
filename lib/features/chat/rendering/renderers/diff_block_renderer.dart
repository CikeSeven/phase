import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/qiaoyue_colors.dart';
import '../../../../core/widgets/app_snack_bar.dart';
import '../../../../core/widgets/qiaoyue_primitives.dart';
import '../../chat_markdown_scroll_view.dart';
import '../block_ir.dart';
import '../block_renderer.dart';
import '../../../../core/widgets/icons/icons.dart';

/// Qiaoyue Diff block renderer: dual line numbers, moss/ochre semantic backgrounds,
/// intra-line UTF-16 word-level diff emphasis from Rust `imara-diff`, and one-tap copy.
class DiffBlockRenderer implements BlockRenderer {
  const DiffBlockRenderer();

  @override
  Widget build(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload as DiffBlockPayload;
    return _DiffBlockView(payload: payload);
  }
}

class _DiffBlockView extends StatefulWidget {
  const _DiffBlockView({required this.payload});

  final DiffBlockPayload payload;

  @override
  State<_DiffBlockView> createState() => _DiffBlockViewState();
}

class _DiffBlockViewState extends State<_DiffBlockView> {
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _extractNewVersion() {
    final buf = StringBuffer();
    for (final hunk in widget.payload.hunks) {
      for (final line in hunk.lines) {
        if (line.kind != DiffLineKindIR.removed) {
          buf.writeln(line.text);
        }
      }
    }
    return buf.toString().trimRight();
  }

  Future<void> _copyText(String text, String msg) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      _timer?.cancel();
      setState(() => _copied = true);
      _timer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _copied = false);
      });
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(msg)));
    } on PlatformException {
      // Ignore clipboard failure safely.
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final p = widget.payload;
    final codeStyle = QiaoyueTypography.mono(
      fontSize: 12,
      height: 19,
      color: qy.ink,
      tabular: false,
    );
    final numStyle = QiaoyueTypography.mono(
      fontSize: 11,
      height: 19,
      color: qy.ink2.withValues(alpha: 0.65),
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
                        QiaoyueIcon(
                          QiaoyueIcons.diff,
                          size: 15,
                          color: qy.ink2,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            p.filePath ?? '代码差异',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: QiaoyueTypography.mono(
                              fontSize: 12,
                              height: 18,
                              fontWeight: FontWeight.w600,
                              color: qy.ink,
                              tabular: false,
                            ),
                          ),
                        ),
                        if (p.additions > 0) ...[
                          Text(
                            '+${p.additions}',
                            style: QiaoyueTypography.mono(
                              fontSize: 12,
                              height: 18,
                              fontWeight: FontWeight.w600,
                              color: qy.addInk,
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        if (p.deletions > 0) ...[
                          Text(
                            '−${p.deletions}',
                            style: QiaoyueTypography.mono(
                              fontSize: 12,
                              height: 18,
                              fontWeight: FontWeight.w600,
                              color: qy.delInk,
                            ),
                          ),
                          const SizedBox(width: 4),
                        ],
                        IconButton(
                          tooltip: '复制新版代码',
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: () =>
                              _copyText(_extractNewVersion(), '已复制新版代码'),
                          icon: QiaoyueIcon(
                            QiaoyueIcons.fileCode,
                            size: 15,
                            color: qy.ink2,
                          ),
                        ),
                        IconButton(
                          tooltip: _copied ? '已复制补丁' : '复制补丁',
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: () => _copyText(p.rawSource, '已复制补丁'),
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
                ChatMarkdownScrollView(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: IntrinsicWidth(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final hunk in p.hunks) ...[
                          if (hunk.header.isNotEmpty)
                            Container(
                              color: qy.surface,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 3,
                              ),
                              child: Text(
                                hunk.header,
                                style: QiaoyueTypography.mono(
                                  fontSize: 11.5,
                                  height: 17,
                                  color: qy.ink2,
                                  tabular: false,
                                ),
                              ),
                            ),
                          for (final line in hunk.lines)
                            _DiffLineRow(
                              line: line,
                              qy: qy,
                              codeStyle: codeStyle,
                              numStyle: numStyle,
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DiffLineRow extends StatelessWidget {
  const _DiffLineRow({
    required this.line,
    required this.qy,
    required this.codeStyle,
    required this.numStyle,
  });

  final DiffLineIR line;
  final QiaoyueColors qy;
  final TextStyle codeStyle;
  final TextStyle numStyle;

  @override
  Widget build(BuildContext context) {
    final (bg, sign, signColor, wordBg) = switch (line.kind) {
      DiffLineKindIR.added => (
        qy.addBg,
        '+',
        qy.addInk,
        qy.addInk.withValues(alpha: 0.18),
      ),
      DiffLineKindIR.removed => (
        qy.errBg,
        '−',
        qy.delInk,
        qy.delInk.withValues(alpha: 0.18),
      ),
      DiffLineKindIR.context => (Colors.transparent, ' ', qy.ink2, null),
    };

    return Container(
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SelectionContainer.disabled(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 30,
                  child: Text(
                    line.oldLine?.toString() ?? '',
                    textAlign: TextAlign.right,
                    style: numStyle,
                  ),
                ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 30,
                  child: Text(
                    line.newLine?.toString() ?? '',
                    textAlign: TextAlign.right,
                    style: numStyle,
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 12,
                  child: Text(
                    sign,
                    style: codeStyle.copyWith(
                      color: signColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Text.rich(
            _buildHighlightedText(line.text, line.wordHighlights, wordBg),
            softWrap: false,
          ),
        ],
      ),
    );
  }

  TextSpan _buildHighlightedText(
    String text,
    List<int> pairs,
    Color? highlightBg,
  ) {
    if (pairs.length < 2 || highlightBg == null || text.isEmpty) {
      return TextSpan(text: text, style: codeStyle);
    }
    final children = <InlineSpan>[];
    var cursor = 0;
    for (var i = 0; i + 1 < pairs.length; i += 2) {
      final s = pairs[i];
      final e = pairs[i + 1];
      if (s < cursor || e <= s || e > text.length) continue;
      if (s > cursor) {
        children.add(TextSpan(text: text.substring(cursor, s)));
      }
      children.add(
        TextSpan(
          text: text.substring(s, e),
          style: TextStyle(backgroundColor: highlightBg),
        ),
      );
      cursor = e;
    }
    if (cursor < text.length) {
      children.add(TextSpan(text: text.substring(cursor)));
    }
    return TextSpan(style: codeStyle, children: children);
  }
}
