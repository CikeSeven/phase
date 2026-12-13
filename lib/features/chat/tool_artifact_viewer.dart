import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/media/media_file_types.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_icon_badge.dart';
import '../../core/widgets/app_media_preview_panel.dart';
import '../../core/widgets/app_media_preview_route.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/icons/icons.dart';
import '../../data/models/attachment.dart';
import '../content/attachment_image_frame.dart';
import '../content/content_toolbox.dart';
import '../content/csv_file_preview_page.dart';
import '../content/external_file_opener.dart';
import '../content/file_code_viewer.dart';
import '../content/file_preview_kind.dart';
import '../content/gallery_image_saver.dart';
import '../content/html_file_preview_page.dart';
import '../content/markdown_file_preview_page.dart';
import '../content/mermaid_file_preview_page.dart';
import '../content/svg_file_preview_page.dart';
import '../content/video_artifact_preview.dart';
import 'artifact_text_sheet.dart';

/// 查看本地产物或文件：图片、SVG、视频、HTML、Markdown、Mermaid 与 CSV/TSV
/// 直接在应用内渲染预览效果（支持切换源码），代码与纯文本在应用内分页/高亮阅读，
/// 其他格式展示文件信息并提供「用其他应用打开」与保存导出。
///
/// [baseDirectory] 可选提供当前文件所属的工作区或宿主根目录，供 HTML 预览加载相对静态资源
/// 与 Markdown 解析相对路径媒体。文件不在磁盘上时给出明确文案，不假装内容为空。
Future<void> showToolArtifact(
  BuildContext context,
  Attachment attachment, {
  Object? heroTag,
  String? baseDirectory,
}) {
  final file = File(attachment.localPath);
  if (!file.existsSync()) {
    return showAppDialog<void>(
      context: context,
      builder: (context) => AppDialog(
        title: attachment.name,
        titleStyle: Theme.of(context).textTheme.bodyMedium,
        icon: QiaoyueIcons.error,
        tone: AppTone.gold,
        description: '产物文件不存在，可能已被删除或移动。',
        content: _FileFacts(attachment: attachment),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  final kind = resolveFilePreviewKind(attachment, file: file);
  return switch (kind) {
    FilePreviewKind.image => showAppMediaPreview<void>(
      context: context,
      builder: (_) =>
          _ImageArtifactPreviewPage(attachment: attachment, file: file),
    ),
    FilePreviewKind.svg => showAppMediaPreview<void>(
      context: context,
      builder: (_) => SvgFilePreviewPage(attachment: attachment),
    ),
    FilePreviewKind.video => showAppMediaPreview<void>(
      context: context,
      builder: (_) => VideoArtifactPreviewPage(attachment: attachment),
    ),
    FilePreviewKind.html => showAppMediaPreview<void>(
      context: context,
      builder: (_) => HtmlFilePreviewPage(
        attachment: attachment,
        baseDirectory: baseDirectory,
      ),
    ),
    FilePreviewKind.markdown => showAppMediaPreview<void>(
      context: context,
      builder: (_) => MarkdownFilePreviewPage(
        attachment: attachment,
        baseDirectory: baseDirectory,
      ),
    ),
    FilePreviewKind.mermaid => showAppMediaPreview<void>(
      context: context,
      builder: (_) => MermaidFilePreviewPage(attachment: attachment),
    ),
    FilePreviewKind.csv => showAppMediaPreview<void>(
      context: context,
      builder: (_) => CsvFilePreviewPage(attachment: attachment),
    ),
    FilePreviewKind.text => _showTextPreview(context, attachment, file),
    FilePreviewKind.unsupported => showAppDialog<void>(
      context: context,
      builder: (dialogContext) => AppDialog(
        title: attachment.name,
        titleStyle: Theme.of(dialogContext).textTheme.bodyMedium,
        icon: qiaoyueFileIcon(attachment.name),
        description: '应用暂不支持直接预览此格式，可使用其他应用打开。',
        content: _FileFacts(attachment: attachment),
        actions: [
          ContentToolbox(attachment: attachment),
          OutlinedButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
          FilledButton.icon(
            key: const ValueKey('artifact-open-external'),
            style: AppControlStyle.inkPrimary(dialogContext, compact: true),
            onPressed: () async {
              final opened = await openFileExternallyWithFeedback(
                dialogContext,
                attachment,
              );
              if (opened && dialogContext.mounted) {
                Navigator.of(dialogContext).pop();
              }
            },
            icon: const QiaoyueIcon(QiaoyueIcons.externalOpen, size: 15),
            label: const Text('用其他应用打开'),
          ),
        ],
      ),
    ),
  };
}

class _ImageArtifactPreviewPage extends StatefulWidget {
  const _ImageArtifactPreviewPage({
    required this.attachment,
    required this.file,
  });

  final Attachment attachment;
  final File file;

  @override
  State<_ImageArtifactPreviewPage> createState() =>
      _ImageArtifactPreviewPageState();
}

class _ImageArtifactPreviewPageState extends State<_ImageArtifactPreviewPage> {
  final TransformationController _transform = TransformationController();
  Size _viewportSize = Size.zero;
  Offset? _doubleTapLocal;

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _zoomAround(double targetScale, Offset focal) {
    final m = _transform.value;
    final current = m.getMaxScaleOnAxis();
    if (current <= 0) return;
    final next = targetScale.clamp(0.5, 8.0);
    final ratio = next / current;
    final tx = m.storage[12];
    final ty = m.storage[13];
    final nextTx = focal.dx - (focal.dx - tx) * ratio;
    final nextTy = focal.dy - (focal.dy - ty) * ratio;
    _transform.value = Matrix4.diagonal3Values(next, next, 1.0)
      ..setTranslationRaw(nextTx, nextTy, 0.0);
  }

  void _onDoubleTap() {
    final current = _transform.value.getMaxScaleOnAxis();
    if (current > 1.35) {
      _transform.value = Matrix4.identity();
    } else {
      final focal =
          _doubleTapLocal ??
          Offset(_viewportSize.width * 0.5, _viewportSize.height * 0.5);
      _zoomAround(2.5, focal);
    }
  }

  Future<bool> _saveToGallery(BuildContext panelContext) {
    final attachment = widget.attachment;
    return saveImageToGalleryWithFeedback(
      panelContext,
      save: () => saveFileToGallery(
        file: widget.file,
        fileName: attachment.name,
        mimeType: attachment.mimeType,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final attachment = widget.attachment;
    final image = Image.file(
      widget.file,
      frameBuilder: attachmentImageFrame,
      width: double.infinity,
      height: double.infinity,
      fit: BoxFit.contain,
      errorBuilder: (_, _, _) =>
          Text('图片文件已丢失', style: TextStyle(color: qy.ink2)),
    );

    return AppMediaPreviewPanel(
      title: attachment.name,
      subtitle: formatPreviewFileSize(attachment.size),
      onSaveImage: _saveToGallery,
      actions: [
        Builder(
          builder: (panelContext) => IconButton(
            key: const ValueKey('image-open-external'),
            tooltip: '用其他应用打开',
            onPressed: () => unawaited(
              openFileExternallyWithFeedback(panelContext, attachment),
            ),
            icon: QiaoyueIcon(
              QiaoyueIcons.externalOpen,
              size: 18,
              color: qy.ink2,
            ),
          ),
        ),
        IconButton(
          tooltip: '重置视图',
          onPressed: () => _transform.value = Matrix4.identity(),
          icon: QiaoyueIcon(QiaoyueIcons.resetView, size: 18, color: qy.ink2),
        ),
      ],
      body: LayoutBuilder(
        builder: (context, constraints) {
          _viewportSize = constraints.biggest;
          return GestureDetector(
            onDoubleTapDown: (d) => _doubleTapLocal = d.localPosition,
            onDoubleTap: _onDoubleTap,
            child: InteractiveViewer(
              transformationController: _transform,
              minScale: 0.5,
              maxScale: 8.0,
              boundaryMargin: const EdgeInsets.all(120),
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.m),
                  child: image,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

Future<void> _showTextPreview(
  BuildContext context,
  Attachment attachment,
  File file,
) async {
  final ({String text, int? next}) page;
  try {
    page = await readArtifactPage(file, 0);
  } on FileSystemException {
    if (!context.mounted) return;
    await showAppDialog<void>(
      context: context,
      builder: (context) => AppDialog(
        title: attachment.name,
        titleStyle: Theme.of(context).textTheme.bodyMedium,
        icon: QiaoyueIcons.error,
        tone: AppTone.gold,
        description: '读取产物文件失败。',
        content: _FileFacts(attachment: attachment),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    return;
  }
  if (!context.mounted) return;
  await showAppOptionSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    // 拖动杆由 AppSheet 自己画，这里不能再让框架画一个（会变成两根）。
    builder: (context) => ArtifactTextSheet(
      attachment: attachment,
      initialText: page.text,
      nextOffset: page.next,
    ),
  );
}

/// 文件事实：名称、类型与大小，用于无法预览时说明这份产物是什么。
class _FileFacts extends StatelessWidget {
  const _FileFacts({required this.attachment});

  final Attachment attachment;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          attachment.name,
          style: TextStyle(fontSize: 14, height: 20 / 14, color: qy.ink),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '${resolveMediaMimeType(attachment.mimeType, attachment.localPath)} · ${formatPreviewFileSize(attachment.size)}',
          style: TextStyle(
            fontSize: 12.5,
            height: 18 / 12.5,
            color: qy.ink2,
            fontFeatures: QiaoyueTypography.tabularFeatures,
          ),
        ),
        if (attachment.isPathReference) ...[
          const SizedBox(height: AppSpacing.s),
          SelectableText(
            attachment.localPath,
            style: QiaoyueTypography.mono(
              fontSize: 12,
              height: 17,
              color: qy.ink2,
              tabular: false,
            ),
          ),
        ],
      ],
    );
  }
}
