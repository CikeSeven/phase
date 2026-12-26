import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/error/failure.dart';
import '../../core/media/media_input_spec.dart';
import '../../core/media/video_thumbnail_cache.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../data/models/attachment.dart';
import '../../data/models/tool_call_record.dart';
import '../content/attachment_image_frame.dart';
import '../content/attachment_image_preview.dart';
import '../content/content_file_saver.dart';
import '../content/gallery_image_saver.dart';
import '../content/media_gallery_preview_page.dart';
import 'media_generation_presentation.dart';

/// 聊天内联生成图片成品展示（单图自适配画框、多图 2 列画廊网格、透明底纹与描边保存按钮）。
class GeneratedImageShowcase extends StatefulWidget {
  const GeneratedImageShowcase({
    super.key,
    required this.record,
    required this.artifacts,
    this.onOpenArtifact,
    this.onOpenImage,
    this.onOpenGallery,
  });

  final ToolCallRecord record;
  final List<Attachment> artifacts;
  final void Function(Attachment)? onOpenArtifact;
  final void Function(Attachment, Object)? onOpenImage;
  final void Function(
    List<Attachment> images,
    int initialIndex,
    MediaGenerationViewModel? viewModel,
  )?
  onOpenGallery;

  @override
  State<GeneratedImageShowcase> createState() => _GeneratedImageShowcaseState();
}

class _GeneratedImageShowcaseState extends State<GeneratedImageShowcase> {
  bool _saving = false;
  bool _saved = false;
  Timer? _savedTimer;

  @override
  void dispose() {
    _savedTimer?.cancel();
    super.dispose();
  }

  void _openAt(
    List<Attachment> images,
    int index,
    Object heroTag,
    MediaGenerationViewModel vm,
  ) {
    if (index < 0 || index >= images.length) return;
    if (widget.onOpenGallery != null) {
      widget.onOpenGallery!(images, index, vm);
      return;
    }
    final target = images[index];
    if (widget.onOpenImage != null) {
      widget.onOpenImage!(target, heroTag);
    } else if (widget.onOpenArtifact != null) {
      widget.onOpenArtifact!(target);
    }
  }

  Future<void> _saveAll(List<Attachment> images) async {
    if (_saving || images.isEmpty) return;
    setState(() => _saving = true);
    var savedCount = 0;
    String? lastError;
    try {
      if (images.length == 1) {
        final att = images.single;
        final ok = await saveImageToGalleryWithFeedback(
          context,
          save: () => saveFileToGallery(
            file: File(att.localPath),
            fileName: att.name,
            mimeType: att.mimeType,
          ),
        );
        if (ok) savedCount = 1;
      } else {
        for (final att in images) {
          if (!mounted) return;
          try {
            await saveFileToGallery(
              file: File(att.localPath),
              fileName: att.name,
              mimeType: att.mimeType,
            );
            savedCount++;
          } on Failure catch (error) {
            lastError = error.userMessage;
          }
        }
        if (!mounted) return;
        final message = savedCount == images.length
            ? '已保存 $savedCount 张图片到相册'
            : savedCount > 0
            ? '已保存 $savedCount/${images.length} 张图片到相册'
            : (lastError ?? '保存图片到相册失败');
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(buildAppSnackBar(content: Text(message)));
      }
      if (!mounted) return;
      if (savedCount > 0) {
        _savedTimer?.cancel();
        setState(() => _saved = true);
        _savedTimer = Timer(const Duration(seconds: 2), () {
          if (mounted) setState(() => _saved = false);
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final vm = parseMediaGenerationRecord(widget.record);
    final images = [
      for (final att in widget.artifacts)
        if (att.isImage) att,
    ];
    if (images.isEmpty) return const SizedBox.shrink();

    final firstMeta = vm.images.firstOrNull;
    final firstAtt = images.first;
    final w = firstAtt.width ?? firstMeta?.width;
    final h = firstAtt.height ?? firstMeta?.height;
    final specLine = [
      if (images.length > 1) '${images.length} 张图片',
      if (w != null && h != null && w > 0 && h > 0) '$w×$h',
      if (vm.specPills.isNotEmpty)
        ...vm.specPills.where((p) => p != '$w×$h' && p != '${images.length} 张'),
      formatMediaBytes(firstAtt.size),
    ].take(4).join(' · ');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (images.length == 1)
          _buildSingleImageFrame(context, images.single, vm, w: w, h: h)
        else
          _buildMultiImageGrid(context, images, vm),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (specLine.isNotEmpty)
                    Text(
                      specLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: QiaoyueTypography.mono(
                        fontSize: 11.5,
                        height: 16,
                        color: qy.ink2,
                      ),
                    ),
                  if (vm.prompt.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      vm.prompt,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 18 / 12.5,
                        color: qy.ink,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              key: ValueKey('generated-image-save-${widget.record.id}'),
              style: AppControlStyle.secondaryOutlined(context, compact: true),
              onPressed: _saving ? null : () => unawaited(_saveAll(images)),
              icon: _saving
                  ? const AppLoadingIndicator.small(semanticsLabel: '正在保存图片')
                  : QiaoyueIcon(
                      _saved ? QiaoyueIcons.confirm : QiaoyueIcons.exportOut,
                      size: 14,
                      color: _saved ? qy.ready : qy.ink,
                    ),
              label: Text(
                _saved
                    ? '已保存'
                    : images.length > 1
                    ? '全部保存'
                    : '保存',
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSingleImageFrame(
    BuildContext context,
    Attachment att,
    MediaGenerationViewModel vm, {
    int? w,
    int? h,
  }) {
    final qy = context.qy;
    final rawAspect = (w != null && h != null && w > 0 && h > 0)
        ? w / h
        : (16 / 9);
    final aspect = rawAspect.clamp(0.62, 2.2);

    return Semantics(
      label: '查看生成图片',
      button: true,
      child: AttachmentImagePreview(
        attachment: att,
        onOpen: (tag) => _openAt([att], 0, tag, vm),
        child: Container(
          key: ValueKey('tool-artifact-${att.id}'),
          decoration: BoxDecoration(
            color: qy.code,
            borderRadius: AppRadius.controlAll,
            border: Border.all(color: qy.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320, minHeight: 80),
            child: AspectRatio(
              aspectRatio: aspect,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (vm.transparentBackground)
                    CustomPaint(
                      painter: TransparencyCheckerboardPainter(
                        lightCell: qy.surface,
                        darkCell: qy.code,
                        cellSize: 10,
                      ),
                    ),
                  Image.file(
                    File(att.localPath),
                    key: ValueKey('tool-screenshot-${att.id}'),
                    frameBuilder: attachmentImageFrame,
                    fit: BoxFit.contain,
                    cacheWidth: 960,
                    excludeFromSemantics: true,
                    errorBuilder: (_, _, _) => Center(
                      child: Padding(
                        padding: const EdgeInsets.all(AppSpacing.m),
                        child: Text(
                          '图片文件无法读取，可能已被删除或损坏。',
                          style: TextStyle(fontSize: 12.5, color: qy.ink2),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMultiImageGrid(
    BuildContext context,
    List<Attachment> images,
    MediaGenerationViewModel vm,
  ) {
    final qy = context.qy;
    final rows = <Widget>[];
    for (var i = 0; i < images.length; i += 2) {
      final left = images[i];
      final right = i + 1 < images.length ? images[i + 1] : null;
      rows.add(
        Row(
          children: [
            Expanded(
              child: _buildGridTile(
                context,
                images,
                left,
                i,
                images.length,
                vm,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: right != null
                  ? _buildGridTile(
                      context,
                      images,
                      right,
                      i + 1,
                      images.length,
                      vm,
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      );
      if (i + 2 < images.length) rows.add(const SizedBox(height: 8));
    }
    return Container(
      decoration: BoxDecoration(
        borderRadius: AppRadius.controlAll,
        color: qy.bg,
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: rows),
    );
  }

  Widget _buildGridTile(
    BuildContext context,
    List<Attachment> images,
    Attachment att,
    int index,
    int total,
    MediaGenerationViewModel vm,
  ) {
    final qy = context.qy;
    return Semantics(
      label: '查看第 ${index + 1} 张生成图片',
      button: true,
      child: AttachmentImagePreview(
        attachment: att,
        onOpen: (tag) => _openAt(images, index, tag, vm),
        child: Container(
          key: ValueKey('tool-artifact-${att.id}'),
          decoration: BoxDecoration(
            color: qy.code,
            borderRadius: AppRadius.controlAll,
            border: Border.all(color: qy.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: AspectRatio(
            aspectRatio: 1,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (vm.transparentBackground)
                  CustomPaint(
                    painter: TransparencyCheckerboardPainter(
                      lightCell: qy.surface,
                      darkCell: qy.code,
                      cellSize: 8,
                    ),
                  ),
                Image.file(
                  File(att.localPath),
                  key: ValueKey('tool-screenshot-${att.id}'),
                  frameBuilder: attachmentImageFrame,
                  fit: BoxFit.cover,
                  cacheWidth: 520,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) => Center(
                    child: QiaoyueIcon(
                      QiaoyueIcons.imageOff,
                      size: 20,
                      color: qy.ink3,
                    ),
                  ),
                ),
                Positioned(
                  top: 6,
                  right: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: qy.term,
                      borderRadius: AppRadius.tagAll,
                    ),
                    child: Text(
                      '${index + 1}/$total',
                      style: QiaoyueTypography.mono(
                        fontSize: 10.5,
                        height: 14,
                        fontWeight: FontWeight.w600,
                        color: qy.termInk,
                      ),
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

/// 聊天内联生成视频封面海报预览卡（自动提取首帧封面 + 播放入口 + 时长/分辨率角标 + 描边保存按钮）。
class GeneratedVideoShowcase extends StatefulWidget {
  const GeneratedVideoShowcase({
    super.key,
    required this.record,
    required this.artifact,
    this.onOpenArtifact,
  });

  final ToolCallRecord record;
  final Attachment artifact;
  final void Function(Attachment)? onOpenArtifact;

  @override
  State<GeneratedVideoShowcase> createState() => _GeneratedVideoShowcaseState();
}

class _GeneratedVideoShowcaseState extends State<GeneratedVideoShowcase> {
  VideoPreviewMetadata? _meta;
  bool _saving = false;
  bool _saved = false;
  Timer? _savedTimer;

  @override
  void initState() {
    super.initState();
    _meta = VideoThumbnailCache.peek(widget.artifact.localPath);
    if (_meta == null) {
      unawaited(_loadThumb());
    }
  }

  @override
  void didUpdateWidget(covariant GeneratedVideoShowcase oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.artifact.localPath != widget.artifact.localPath) {
      _meta = VideoThumbnailCache.peek(widget.artifact.localPath);
      if (_meta == null) unawaited(_loadThumb());
    }
  }

  Future<void> _loadThumb() async {
    final resolved = await VideoThumbnailCache.resolve(
      widget.artifact.localPath,
    );
    if (mounted) setState(() => _meta = resolved);
  }

  @override
  void dispose() {
    _savedTimer?.cancel();
    super.dispose();
  }

  Future<void> _saveVideo() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final saved = await saveContentFile(widget.artifact);
      if (!mounted) return;
      if (saved) {
        _savedTimer?.cancel();
        setState(() => _saved = true);
        _savedTimer = Timer(const Duration(seconds: 2), () {
          if (mounted) setState(() => _saved = false);
        });
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(buildAppSnackBar(content: const Text('已保存视频')));
      }
    } on Failure catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: Text(error.userMessage)));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final vm = parseMediaGenerationRecord(widget.record);
    final width = _meta?.width ?? vm.width;
    final height = _meta?.height ?? vm.height;
    final duration = _meta?.durationSeconds ?? vm.durationSeconds;
    final hasAudio = _meta?.hasAudio ?? vm.hasAudio;
    final thumbPath = _meta?.thumbnailPath;
    final hasThumb = thumbPath != null && File(thumbPath).existsSync();

    final rawAspect =
        (width != null && height != null && width > 0 && height > 0)
        ? width / height
        : (16 / 9);
    final aspect = rawAspect.clamp(0.68, 2.0);

    final badgeText = [
      if (duration != null && duration > 0) formatMediaDuration(duration),
      if (width != null && height != null && width > 0 && height > 0)
        '$width×$height'
      else if (vm.resolution != null && vm.resolution!.isNotEmpty)
        vm.resolution!,
    ].join(' · ');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          label: '播放生成视频',
          button: widget.onOpenArtifact != null,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: ValueKey('tool-artifact-${widget.artifact.id}'),
              borderRadius: AppRadius.controlAll,
              onTap: widget.onOpenArtifact == null
                  ? null
                  : () => widget.onOpenArtifact!(widget.artifact),
              child: Container(
                decoration: BoxDecoration(
                  color: qy.term,
                  borderRadius: AppRadius.controlAll,
                  border: Border.all(color: qy.line),
                ),
                clipBehavior: Clip.antiAlias,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxHeight: 260,
                    minHeight: 120,
                  ),
                  child: AspectRatio(
                    aspectRatio: aspect,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (hasThumb)
                          Image.file(
                            File(thumbPath),
                            key: ValueKey('video-poster-${widget.artifact.id}'),
                            fit: BoxFit.cover,
                            cacheWidth: 960,
                            excludeFromSemantics: true,
                          )
                        else
                          Center(
                            child: QiaoyueIcon(
                              QiaoyueIcons.video,
                              size: 32,
                              color: qy.termDim,
                            ),
                          ),
                        Center(
                          child: Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              color: qy.surface,
                              borderRadius: AppRadius.cardAll,
                              border: Border.all(color: qy.line),
                            ),
                            alignment: Alignment.center,
                            child: QiaoyueIcon(
                              QiaoyueIcons.resume,
                              size: 22,
                              color: qy.ink,
                            ),
                          ),
                        ),
                        Positioned(
                          left: 8,
                          bottom: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: qy.term,
                              borderRadius: AppRadius.tagAll,
                              border: Border.all(color: qy.termLine),
                            ),
                            child: Text(
                              formatMediaBytes(widget.artifact.size),
                              style: QiaoyueTypography.mono(
                                fontSize: 11,
                                height: 15,
                                color: qy.termInk,
                              ),
                            ),
                          ),
                        ),
                        if (badgeText.isNotEmpty || hasAudio == true)
                          Positioned(
                            right: 8,
                            bottom: 8,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: qy.term,
                                borderRadius: AppRadius.tagAll,
                                border: Border.all(color: qy.termLine),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (hasAudio == true) ...[
                                    QiaoyueIcon(
                                      QiaoyueIcons.volumeOn,
                                      size: 12,
                                      color: qy.termInk,
                                    ),
                                    if (badgeText.isNotEmpty)
                                      const SizedBox(width: 4),
                                  ],
                                  if (badgeText.isNotEmpty)
                                    Text(
                                      badgeText,
                                      style: QiaoyueTypography.mono(
                                        fontSize: 11,
                                        height: 15,
                                        color: qy.termInk,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Text(
                vm.prompt.isNotEmpty ? vm.prompt : widget.artifact.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 18 / 12.5,
                  color: qy.ink,
                ),
              ),
            ),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              key: ValueKey('generated-video-save-${widget.record.id}'),
              style: AppControlStyle.secondaryOutlined(context, compact: true),
              onPressed: _saving ? null : () => unawaited(_saveVideo()),
              icon: _saving
                  ? const AppLoadingIndicator.small(semanticsLabel: '正在保存视频')
                  : QiaoyueIcon(
                      _saved ? QiaoyueIcons.confirm : QiaoyueIcons.exportOut,
                      size: 14,
                      color: _saved ? qy.ready : qy.ink,
                    ),
              label: Text(_saved ? '已保存' : '保存'),
            ),
          ],
        ),
      ],
    );
  }
}
