import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:path/path.dart' as p;

import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_icon_badge.dart';
import '../../../core/widgets/app_media_preview_panel.dart';
import '../../../core/widgets/app_media_preview_route.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../data/models/attachment.dart';
import '../content/attachment_image_frame.dart';
import '../content/content_toolbox.dart';
import '../content/gallery_image_saver.dart';
import 'artifact_text_sheet.dart';
import 'chat_markdown_media.dart';

/// 查看一份工具产物：文本直接显示内容，图片显示缩略图。
///
/// 文件不在磁盘上时给出明确文案，不假装内容为空。
Future<void> showToolArtifact(
  BuildContext context,
  Attachment attachment, {
  Object? heroTag,
}) {
  final file = File(attachment.localPath);
  if (!file.existsSync()) {
    return showAppDialog<void>(
      context: context,
      builder: (context) => AppDialog(
        title: attachment.name,
        titleStyle: Theme.of(context).textTheme.bodyMedium,
        icon: LucideIcons.circleAlert,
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
  if (attachment.isImage) {
    return showAppMediaPreview<void>(
      context: context,
      builder: (_) =>
          _ImageArtifactPreviewPage(attachment: attachment, file: file),
    );
  }
  if (attachment.isPathReference || !attachment.mimeType.startsWith('text/')) {
    return showAppDialog<void>(
      context: context,
      builder: (context) => AppDialog(
        title: attachment.name,
        titleStyle: Theme.of(context).textTheme.bodyMedium,
        icon: attachment.isVideo ? LucideIcons.video : LucideIcons.file,
        content: _FileFacts(attachment: attachment),
        actions: [
          if (attachment.isVideo) ContentToolbox(attachment: attachment),
          OutlinedButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
  return _showTextPreview(context, attachment, file);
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

  Future<bool> _saveToGallery(BuildContext panelContext, QiaoyueColors qy) {
    final attachment = widget.attachment;
    final svg = isSvgMedia(attachment.mimeType, attachment.localPath);
    return saveImageToGalleryWithFeedback(
      panelContext,
      save: () async {
        if (svg) {
          final source = await widget.file.readAsString();
          final pngBytes = await rasterizeSvgToPng(
            source,
            backgroundColor: qy.bg,
          );
          final stem = p.basenameWithoutExtension(attachment.name);
          final name = '${stem.isEmpty ? 'image' : stem}.png';
          return saveBytesToGallery(bytes: pngBytes, fileName: name);
        }
        return saveFileToGallery(
          file: widget.file,
          fileName: attachment.name,
          mimeType: attachment.mimeType,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final attachment = widget.attachment;
    final svg = isSvgMedia(attachment.mimeType, attachment.localPath);
    final image = svg
        ? SvgPicture.file(
            widget.file,
            width: double.infinity,
            height: double.infinity,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) =>
                Text('图片文件无法预览', style: TextStyle(color: qy.ink2)),
          )
        : Image.file(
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
      subtitle: _sizeLabel(attachment.size),
      onSaveImage: (panelContext) => _saveToGallery(panelContext, qy),
      actions: [
        IconButton(
          tooltip: '重置视图',
          onPressed: () => _transform.value = Matrix4.identity(),
          icon: Icon(LucideIcons.rotateCcw, size: 18, color: qy.ink2),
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
        icon: LucideIcons.circleAlert,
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
          '${attachment.mimeType} · ${_sizeLabel(attachment.size)}',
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

String _sizeLabel(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}
