import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_media_preview_panel.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/attachment.dart';
import '../chat/chat_markdown.dart';
import 'external_file_opener.dart';
import 'file_code_viewer.dart';

/// 应用内本地 Markdown 文档渲染与源码查看页面。
///
/// 职责边界：
/// - 输入：待预览的本地 [attachment] 与可选工作区根目录 [baseDirectory]；
/// - 输出：默认使用巧月 [ChatMarkdown] 渲染排版效果（支持标题、表格、代码块、LaTeX、Mermaid、
///   SVG 与基于当前文件目录的相对路径图片/视频/文档链接），并支持切换语法高亮源码与复制/外部打开。
class MarkdownFilePreviewPage extends StatefulWidget {
  const MarkdownFilePreviewPage({
    required this.attachment,
    this.baseDirectory,
    super.key,
  });

  final Attachment attachment;
  final String? baseDirectory;

  @override
  State<MarkdownFilePreviewPage> createState() =>
      _MarkdownFilePreviewPageState();
}

class _MarkdownFilePreviewPageState extends State<MarkdownFilePreviewPage> {
  static const int _maxRenderBytes = 2 * 1024 * 1024;

  bool _loading = true;
  bool _showSource = false;
  bool _wrapLines = true;
  bool _truncated = false;
  String _content = '';
  String? _error;

  bool _copied = false;
  Timer? _copyTimer;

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
      final readLen = length > _maxRenderBytes ? _maxRenderBytes : length;
      final builder = BytesBuilder(copy: false);
      await for (final chunk in file.openRead(0, readLen)) {
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      var end = bytes.length;
      if (length > _maxRenderBytes) {
        while (end > 0 && (bytes[end - 1] & 0xc0) == 0x80) {
          end--;
        }
        if (end > 0 && (bytes[end - 1] & 0x80) != 0) {
          end--;
        }
      }
      final decoded = utf8.decode(bytes.sublist(0, end), allowMalformed: true);
      if (!mounted) return;
      setState(() {
        _content = decoded;
        _truncated = length > _maxRenderBytes;
        _loading = false;
      });
    } on FileSystemException {
      if (mounted) {
        setState(() {
          _error = '读取 Markdown 文件失败';
          _loading = false;
        });
      }
    }
  }

  Future<void> _copy(BuildContext panelContext) async {
    try {
      await Clipboard.setData(ClipboardData(text: _content));
      if (!mounted) return;
      _copyTimer?.cancel();
      setState(() => _copied = true);
      _copyTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _copied = false);
      });
    } on PlatformException {
      if (!panelContext.mounted) return;
      ScaffoldMessenger.maybeOf(panelContext)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('复制失败，请重试')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final size = formatPreviewFileSize(widget.attachment.size);
    final fileDir = p.dirname(widget.attachment.localPath);
    final allowedRoots = <String>[
      fileDir,
      if (widget.baseDirectory != null &&
          widget.baseDirectory!.trim().isNotEmpty &&
          widget.baseDirectory!.trim() != fileDir)
        widget.baseDirectory!.trim(),
    ];

    return AppMediaPreviewPanel(
      title: widget.attachment.name,
      subtitle: _showSource ? 'Markdown 源码 · $size' : 'Markdown 预览 · $size',
      actions: [
        IconButton(
          key: const ValueKey('markdown-preview-toggle-mode'),
          tooltip: _showSource ? '查看排版效果' : '查看源码',
          onPressed: _loading
              ? null
              : () => setState(() => _showSource = !_showSource),
          icon: QiaoyueIcon(
            _showSource ? QiaoyueIcons.preview : QiaoyueIcons.code,
            size: 18,
            color: _showSource ? qy.accent : qy.ink2,
          ),
        ),
        if (_showSource)
          IconButton(
            key: const ValueKey('markdown-preview-toggle-wrap'),
            tooltip: _wrapLines ? '单行横滚' : '自动折行',
            onPressed: () => setState(() => _wrapLines = !_wrapLines),
            icon: QiaoyueIcon(
              _wrapLines ? QiaoyueIcons.noWrap : QiaoyueIcons.wrap,
              size: 18,
              color: _wrapLines ? qy.ink2 : qy.accent,
            ),
          )
        else
          Builder(
            builder: (panelContext) => IconButton(
              key: const ValueKey('markdown-preview-copy'),
              tooltip: _copied ? '已复制内容' : '复制全文',
              onPressed: _loading ? null : () => unawaited(_copy(panelContext)),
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
            key: const ValueKey('markdown-preview-open-external'),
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
      body: _buildBody(qy, fileDir, allowedRoots),
    );
  }

  Widget _buildBody(
    QiaoyueColors qy,
    String fileDir,
    List<String> allowedRoots,
  ) {
    if (_loading) {
      return const Center(
        child: AppLoadingIndicator(semanticsLabel: '正在加载 Markdown 预览'),
      );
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

    final truncationBanner = _truncated
        ? Container(
            color: qy.track,
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.l,
              vertical: AppSpacing.s,
            ),
            child: Text(
              '文件超过 2 MiB，当前仅展示前 2 MiB 内容。',
              style: TextStyle(fontSize: 12, color: qy.ink2),
            ),
          )
        : null;

    if (_showSource) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?truncationBanner,
          Expanded(
            child: FileCodeViewer(
              key: const ValueKey('markdown-source-viewer'),
              code: _content,
              fileName: widget.attachment.name,
              language: 'markdown',
              wrapLines: _wrapLines,
            ),
          ),
        ],
      );
    }

    if (_content.trim().isEmpty) {
      return Center(
        child: Text('（空白文档）', style: TextStyle(fontSize: 14, color: qy.ink2)),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?truncationBanner,
        Expanded(
          child: SelectionArea(
            child: SingleChildScrollView(
              key: const ValueKey('markdown-rendered-scroll'),
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xl,
                AppSpacing.l,
                AppSpacing.xl,
                AppSpacing.xxl,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ChatMarkdown(
                    text: _content,
                    workingDirectory: fileDir,
                    allowedLocalRoots: allowedRoots,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
