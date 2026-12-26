import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/media/media_file_types.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_icon_badge.dart';
import '../../core/widgets/app_media_preview_route.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/icons/icons.dart';
import '../../data/models/attachment.dart';
import '../content/content_toolbox.dart';
import '../content/csv_file_preview_page.dart';
import '../content/external_file_opener.dart';
import '../content/file_code_viewer.dart';
import '../content/file_preview_kind.dart';
import '../content/html_file_preview_page.dart';
import '../content/markdown_file_preview_page.dart';
import '../content/media_gallery_preview_page.dart';
import '../content/mermaid_file_preview_page.dart';
import '../content/svg_file_preview_page.dart';
import '../content/video_artifact_preview.dart';
import '../tools/media_generation_presentation.dart';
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
      builder: (_) => MediaGalleryPreviewPage(attachments: [attachment]),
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

/// 打开单张或多张生成图片的沉浸式画廊预览（支持左右切换、透明底纹、提示词与规格面板及保存到相册）。
Future<void> showToolArtifactGallery(
  BuildContext context,
  List<Attachment> attachments, {
  int initialIndex = 0,
  MediaGenerationViewModel? viewModel,
}) {
  final valid = [
    for (final item in attachments)
      if (File(item.localPath).existsSync()) item,
  ];
  if (valid.isEmpty) {
    if (attachments.isEmpty) return Future<void>.value();
    return showToolArtifact(context, attachments.first);
  }
  final targetIndex = initialIndex.clamp(0, valid.length - 1);
  return showAppMediaPreview<void>(
    context: context,
    builder: (_) => MediaGalleryPreviewPage(
      attachments: valid,
      initialIndex: targetIndex,
      prompt: viewModel?.prompt,
      revisedPrompt: viewModel?.revisedPrompt,
      specPills: viewModel?.specPills ?? const [],
      initialCheckerboard: viewModel?.transparentBackground ?? false,
    ),
  );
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
