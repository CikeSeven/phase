import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/theme/qiaoyue_syntax.dart';
import '../../core/widgets/app_breathing_dots.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../data/models/attachment.dart';
import '../content/external_file_opener.dart';
import '../content/file_code_viewer.dart';
import 'chat_code_highlighter.dart';

const artifactPageBytes = 256 * 1024;

Future<({String text, int? next})> readArtifactPage(
  File file,
  int offset,
) async {
  final length = await file.length();
  final buffer = BytesBuilder(copy: false);
  await for (final chunk in file.openRead(
    offset,
    (offset + artifactPageBytes + 4).clamp(0, length),
  )) {
    buffer.add(chunk);
  }
  final bytes = buffer.takeBytes();
  var end = bytes.length.clamp(0, artifactPageBytes);
  // Keep the next page on a UTF-8 code point boundary, including split log writes.
  while (end > 0 && end < bytes.length && (bytes[end] & 0xc0) == 0x80) {
    end--;
  }
  return (
    text: utf8.decode(bytes.sublist(0, end), allowMalformed: true),
    next: offset + end < length ? offset + end : null,
  );
}

class ArtifactTextSheet extends StatefulWidget {
  const ArtifactTextSheet({
    super.key,
    required this.attachment,
    required this.initialText,
    required this.nextOffset,
  });

  final Attachment attachment;
  final String initialText;
  final int? nextOffset;

  @override
  State<ArtifactTextSheet> createState() => _ArtifactTextSheetState();
}

class _ArtifactTextSheetState extends State<ArtifactTextSheet> {
  final offsets = [0];
  late final pages = [widget.initialText];
  final scroll = ScrollController();
  int first = 0;
  late int? next = widget.nextOffset;
  var index = 0;
  bool busy = false;
  String? error;

  String? _language;
  String? _prettyJson;
  bool _showPrettyJson = false;
  bool _copied = false;
  Timer? _copyTimer;

  @override
  void initState() {
    super.initState();
    scroll.addListener(_nearEnd);
    _language = ChatCodeHighlighter.languageForPath(widget.attachment.name);
    if (widget.nextOffset == null && _isJsonAttachment(widget.attachment)) {
      final formatted = tryPrettyPrintJson(widget.initialText);
      if (formatted != null && formatted != widget.initialText.trim()) {
        _prettyJson = formatted;
        _showPrettyJson = true;
      }
    }
  }

  static bool _isJsonAttachment(Attachment attachment) {
    final ext = p.extension(attachment.name).toLowerCase();
    return ext == '.json' ||
        ext == '.arb' ||
        attachment.mimeType.toLowerCase().contains('json');
  }

  @override
  void dispose() {
    _copyTimer?.cancel();
    scroll.dispose();
    super.dispose();
  }

  void _nearEnd() {
    if (!busy &&
        error == null &&
        next != null &&
        scroll.position.isScrollingNotifier.value &&
        scroll.position.userScrollDirection == ScrollDirection.reverse &&
        scroll.position.extentAfter < 220) {
      _load(index + 1, append: true);
    }
  }

  Future<void> _load(int target, {bool append = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final offset = target < offsets.length ? offsets[target] : next!;
      final page = await readArtifactPage(
        File(widget.attachment.localPath),
        offset,
      );
      if (!mounted) return;
      setState(() {
        if (target == offsets.length) offsets.add(offset);
        index = target;
        if (!append) {
          first = target;
          pages.clear();
        }
        pages.add(page.text);
        next = page.next;
      });
      if (!append && scroll.hasClients) scroll.jumpTo(0);
    } on FileSystemException {
      if (mounted) setState(() => error = '读取产物文件失败');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _copyCurrent() async {
    final text = _showPrettyJson && _prettyJson != null
        ? _prettyJson!
        : pages.join();
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      _copyTimer?.cancel();
      setState(() => _copied = true);
      _copyTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _copied = false);
      });
    } on PlatformException {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('复制失败，请重试')));
    }
  }

  Widget _buildPageContent(
    BuildContext context,
    String text,
    QiaoyueColors qy,
  ) {
    final style = QiaoyueTypography.mono(
      fontSize: 12.5,
      height: 19,
      color: qy.ink,
      tabular: false,
    );
    final parsed = _language != null
        ? ChatCodeHighlighter.parse(_language, text)
        : null;
    if (parsed == null) {
      return SelectableText(text, style: style);
    }
    final span = ChatCodeHighlighter.render(
      context,
      parsed,
      text,
      style,
      palette: QiaoyueSyntaxPalette.of(context),
    );
    return SelectableText.rich(span, style: style);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final canTogglePrettyJson =
        _prettyJson != null && next == null && index == 0;
    final effectivePages = canTogglePrettyJson && _showPrettyJson
        ? [_prettyJson!]
        : pages;

    final compactIconStyle = IconButton.styleFrom(
      minimumSize: const Size(34, 40),
      maximumSize: const Size(36, 40),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );

    return AppSheet(
      title: widget.attachment.name,
      subtitle:
          '${(widget.attachment.size / 1024).toStringAsFixed(1)} KiB'
          '${canTogglePrettyJson && _showPrettyJson ? ' · 已格式化 JSON' : ''}'
          '${next != null || index > 0 ? ' · 第 ${index + 1} 页，每页最多 256 KiB' : ''}',
      titleTrailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (canTogglePrettyJson)
            IconButton(
              key: const ValueKey('artifact-text-toggle-pretty'),
              tooltip: _showPrettyJson ? '查看原始 JSON' : '格式化 JSON',
              style: compactIconStyle,
              onPressed: () =>
                  setState(() => _showPrettyJson = !_showPrettyJson),
              icon: QiaoyueIcon(
                QiaoyueIcons.json,
                size: 18,
                color: _showPrettyJson ? qy.accent : qy.ink2,
              ),
            ),
          IconButton(
            key: const ValueKey('artifact-text-copy'),
            tooltip: _copied ? '已复制内容' : '复制内容',
            style: compactIconStyle,
            onPressed: () => unawaited(_copyCurrent()),
            icon: QiaoyueAnimatedIcon.trigger(
              QiaoyueMotions.copy,
              trigger: _copied ? true : null,
              icon: _copied ? QiaoyueIcons.confirm : QiaoyueIcons.copy,
              size: 18,
              color: _copied ? qy.ready : qy.ink2,
            ),
          ),
          IconButton(
            key: const ValueKey('artifact-text-open-external'),
            tooltip: '用其他应用打开',
            style: compactIconStyle,
            onPressed: () => unawaited(
              openFileExternallyWithFeedback(context, widget.attachment),
            ),
            icon: QiaoyueIcon(
              QiaoyueIcons.externalOpen,
              size: 18,
              color: qy.ink2,
            ),
          ),
        ],
      ),
      footer: next != null || index > 0
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      error!,
                      style: TextStyle(fontSize: 12.5, color: qy.err),
                    ),
                  ),
                Wrap(
                  spacing: 12,
                  children: [
                    OutlinedButton(
                      onPressed: busy || index == 0
                          ? null
                          : () => _load(index - 1),
                      child: const Text('上一页'),
                    ),
                    OutlinedButton(
                      onPressed: busy || next == null
                          ? null
                          : () => _load(index + 1),
                      child: Text(busy ? '读取中…' : '下一页'),
                    ),
                  ],
                ),
              ],
            )
          : null,
      child: ListView.builder(
        controller: scroll,
        key: const ValueKey('tool-artifact-content'),
        padding: const EdgeInsets.fromLTRB(0, AppSpacing.xs, 0, AppSpacing.l),
        itemCount: effectivePages.length + (next != null ? 1 : 0),
        itemBuilder: (context, i) {
          if (i == effectivePages.length) {
            return const Center(child: AppBreathingDots(label: '还有更多内容'));
          }
          return TweenAnimationBuilder<double>(
            key: ValueKey('${first + i}-$_showPrettyJson'),
            tween: Tween(begin: i == 0 ? 1 : 0, end: 1),
            duration: AppMotion.reduce(context)
                ? Duration.zero
                : AppMotion.effects,
            curve: Curves.easeOutCubic,
            builder: (_, t, child) => Transform.translate(
              offset: Offset(0, 10 * (1 - t)),
              child: Opacity(opacity: t, child: child),
            ),
            child: _buildPageContent(context, effectivePages[i], qy),
          );
        },
      ),
    );
  }
}
