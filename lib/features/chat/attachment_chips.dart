import 'dart:io';

import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../data/models/attachment.dart';
import '../content/attachment_image_frame.dart';
import '../content/attachment_image_preview.dart';
import 'tool_artifact_viewer.dart';
import '../../core/widgets/icons/icons.dart';

/// 输入栏上方的附件草稿条：横向滚动，图片缩略图/文件名 + 移除按钮。
class AttachmentChips extends StatelessWidget {
  const AttachmentChips({
    required this.attachments,
    required this.onRemove,
    super.key,
  });

  final List<Attachment> attachments;
  final ValueChanged<Attachment> onRemove;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 56,
      child: ListView.separated(
        key: const ValueKey('attachment-chips'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.only(top: AppSpacing.s),
        itemCount: attachments.length,
        separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.s),
        itemBuilder: (context, index) {
          final attachment = attachments[index];
          return _Chip(
            key: ValueKey('attachment-${attachment.id}'),
            attachment: attachment,
            onRemove: () => onRemove(attachment),
          );
        },
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.attachment, required this.onRemove, super.key});

  final Attachment attachment;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final thumbCachePx = (48 * MediaQuery.devicePixelRatioOf(context))
        .round()
        .clamp(48, 192);
    return Material(
      color: qy.surface,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.innerAll,
        side: BorderSide(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (attachment.isImage)
            Image.file(
              File(attachment.localPath),
              frameBuilder: attachmentImageFrame,
              width: 48,
              height: 48,
              cacheWidth: thumbCachePx,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => SizedBox.square(
                dimension: 48,
                child: QiaoyueIcon(
                  QiaoyueIcons.imageOff,
                  size: 18,
                  color: qy.ink2,
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(left: 10),
              child: QiaoyueIcon(
                attachment.isVideo
                    ? QiaoyueIcons.video
                    : attachment.isAudio
                    ? QiaoyueIcons.fileAudio
                    : attachment.isPathReference
                    ? QiaoyueIcons.file
                    : QiaoyueIcons.fileText,
                size: 17,
                color: qy.ink,
              ),
            ),
          if (!attachment.isImage) ...[
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 148),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    attachment.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 16 / 12.5,
                      fontWeight: FontWeight.w500,
                      color: qy.ink,
                    ),
                  ),
                  if (attachment.isPathReference)
                    Text(
                      _formatBytes(attachment.size),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        height: 14 / 11,
                        color: qy.ink2,
                        fontFeatures: QiaoyueTypography.tabularFeatures,
                      ),
                    ),
                ],
              ),
            ),
            // 文档抽取失败：给出真实原因，而不是让内容悄悄缺失。
            if (attachment.extractionError != null) ...[
              const SizedBox(width: AppSpacing.xs),
              Tooltip(
                message: attachment.extractionError!,
                child: QiaoyueIcon(
                  QiaoyueIcons.warning,
                  key: ValueKey('attachment-warning-${attachment.id}'),
                  size: 15,
                  color: qy.err,
                ),
              ),
            ],
          ],
          IconButton(
            tooltip: '移除附件',
            color: qy.err,
            onPressed: onRemove,
            icon: const QiaoyueIcon(QiaoyueIcons.close, size: 16),
          ),
        ],
      ),
    );
  }
}

/// 消息气泡里的附件展示：图片缩略图（点开大图预览）与文件标签。
class MessageAttachments extends StatelessWidget {
  const MessageAttachments({required this.attachments, super.key});

  final List<Attachment> attachments;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final thumbCachePx = (160 * MediaQuery.devicePixelRatioOf(context))
        .round()
        .clamp(160, 640);
    return Wrap(
      spacing: AppSpacing.s,
      runSpacing: AppSpacing.s,
      children: [
        for (final attachment in attachments)
          if (attachment.isImage)
            AttachmentImagePreview(
              key: ValueKey('message-attachment-${attachment.id}'),
              attachment: attachment,
              onOpen: (tag) =>
                  showToolArtifact(context, attachment, heroTag: tag),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: AppRadius.innerAll,
                  border: Border.all(color: qy.line),
                ),
                clipBehavior: Clip.antiAlias,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: 160,
                    maxHeight: 160,
                  ),
                  child: Image.file(
                    File(attachment.localPath),
                    frameBuilder: attachmentImageFrame,
                    width: 160,
                    height:
                        (attachment.width ?? 0) > 0 &&
                            (attachment.height ?? 0) > 0
                        ? (160 * attachment.height! / attachment.width!).clamp(
                            1,
                            160,
                          )
                        : 120,
                    cacheWidth: thumbCachePx,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) =>
                        _fileFallback(context, attachment),
                  ),
                ),
              ),
            )
          else
            _fileFallback(context, attachment),
      ],
    );
  }

  Widget _fileFallback(BuildContext context, Attachment attachment) {
    final qy = context.qy;
    return Material(
      color: qy.code,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.innerAll,
        side: BorderSide(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => showToolArtifact(context, attachment),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              QiaoyueIcon(
                attachment.isVideo
                    ? QiaoyueIcons.video
                    : attachment.isAudio
                    ? QiaoyueIcons.fileAudio
                    : attachment.isPathReference
                    ? QiaoyueIcons.file
                    : QiaoyueIcons.fileText,
                size: 16,
                color: qy.ink,
              ),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      attachment.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 17 / 12.5,
                        fontWeight: FontWeight.w500,
                        color: qy.ink,
                      ),
                    ),
                    if (attachment.isPathReference)
                      Text(
                        _formatBytes(attachment.size),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          height: 14 / 11,
                          color: qy.ink2,
                          fontFeatures: QiaoyueTypography.tabularFeatures,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}
