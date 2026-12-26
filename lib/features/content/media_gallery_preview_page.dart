import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/media/media_input_spec.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_media_preview_panel.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/attachment.dart';
import 'attachment_image_frame.dart';
import 'content_toolbox.dart';
import 'external_file_opener.dart';
import 'gallery_image_saver.dart';

/// 透明图像棋盘格底纹绘制器（素绢/墨纸双主题低对比协调色，无渐变、无滤镜）。
class TransparencyCheckerboardPainter extends CustomPainter {
  const TransparencyCheckerboardPainter({
    required this.lightCell,
    required this.darkCell,
    this.cellSize = 10,
  });

  final Color lightCell;
  final Color darkCell;
  final double cellSize;

  @override
  void paint(Canvas canvas, Size size) {
    final lightPaint = Paint()..color = lightCell;
    final darkPaint = Paint()..color = darkCell;
    canvas.drawRect(Offset.zero & size, lightPaint);
    final cols = (size.width / cellSize).ceil();
    final rows = (size.height / cellSize).ceil();
    for (var row = 0; row < rows; row++) {
      for (var col = 0; col < cols; col++) {
        if ((row + col).isOdd) {
          canvas.drawRect(
            Rect.fromLTWH(col * cellSize, row * cellSize, cellSize, cellSize),
            darkPaint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant TransparencyCheckerboardPainter oldDelegate) =>
      oldDelegate.lightCell != lightCell ||
      oldDelegate.darkCell != darkCell ||
      oldDelegate.cellSize != cellSize;
}

/// 沉浸式单图/多图画廊预览页：
/// 复用巧月 `AppMediaPreviewPanel` 壳，支持左右滑动切图、双指缩放、双击定点缩放、
/// 透明棋盘格底纹切换、底部提示词/规格抽屉条、一键保存到相册与外部应用打开。
class MediaGalleryPreviewPage extends StatefulWidget {
  const MediaGalleryPreviewPage({
    required this.attachments,
    this.initialIndex = 0,
    this.prompt,
    this.revisedPrompt,
    this.specPills = const [],
    this.initialCheckerboard = false,
    super.key,
  });

  final List<Attachment> attachments;
  final int initialIndex;
  final String? prompt;
  final String? revisedPrompt;
  final List<String> specPills;
  final bool initialCheckerboard;

  @override
  State<MediaGalleryPreviewPage> createState() =>
      _MediaGalleryPreviewPageState();
}

class _MediaGalleryPreviewPageState extends State<MediaGalleryPreviewPage> {
  late final PageController _pageController;
  late int _currentIndex;
  late bool _checkerboard;
  bool _showInfoDrawer = false;
  bool _isZoomed = false;
  final Map<int, TransformationController> _transforms = {};
  Size _viewportSize = Size.zero;
  Offset? _doubleTapLocal;

  Attachment get _current => widget.attachments[_currentIndex];

  TransformationController _controllerFor(int index) {
    return _transforms.putIfAbsent(index, () {
      final ctrl = TransformationController();
      ctrl.addListener(() {
        if (!mounted || index != _currentIndex) return;
        final zoomed = ctrl.value.getMaxScaleOnAxis() > 1.05;
        if (zoomed != _isZoomed) {
          setState(() => _isZoomed = zoomed);
        }
      });
      return ctrl;
    });
  }

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex.clamp(0, widget.attachments.length - 1);
    _pageController = PageController(initialPage: _currentIndex);
    _checkerboard = widget.initialCheckerboard;
  }

  @override
  void dispose() {
    _pageController.dispose();
    for (final ctrl in _transforms.values) {
      ctrl.dispose();
    }
    super.dispose();
  }

  void _zoomAround(TransformationController ctrl, double target, Offset focal) {
    final m = ctrl.value;
    final current = m.getMaxScaleOnAxis();
    if (current <= 0) return;
    final next = target.clamp(0.5, 8.0);
    final ratio = next / current;
    final tx = m.storage[12];
    final ty = m.storage[13];
    final nextTx = focal.dx - (focal.dx - tx) * ratio;
    final nextTy = focal.dy - (focal.dy - ty) * ratio;
    ctrl.value = Matrix4.diagonal3Values(next, next, 1.0)
      ..setTranslationRaw(nextTx, nextTy, 0.0);
  }

  void _handleDoubleTap(int index) {
    final ctrl = _controllerFor(index);
    final current = ctrl.value.getMaxScaleOnAxis();
    if (current > 1.35) {
      ctrl.value = Matrix4.identity();
    } else {
      final focal =
          _doubleTapLocal ??
          Offset(_viewportSize.width * 0.5, _viewportSize.height * 0.5);
      _zoomAround(ctrl, 2.5, focal);
    }
  }

  Future<bool> _saveCurrentToGallery(BuildContext panelContext) {
    final att = _current;
    return saveImageToGalleryWithFeedback(
      panelContext,
      save: () => saveFileToGallery(
        file: File(att.localPath),
        fileName: att.name,
        mimeType: att.mimeType,
      ),
    );
  }

  String _subtitleFor(Attachment att) {
    final parts = <String>[
      if (widget.attachments.length > 1)
        '${_currentIndex + 1} / ${widget.attachments.length}',
      if (att.width != null && att.height != null) '${att.width}×${att.height}',
      formatMediaBytes(att.size),
    ];
    return parts.join(' · ');
  }

  bool get _hasPromptInfo =>
      (widget.prompt != null && widget.prompt!.trim().isNotEmpty) ||
      (widget.revisedPrompt != null &&
          widget.revisedPrompt!.trim().isNotEmpty) ||
      widget.specPills.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final att = _current;
    final multi = widget.attachments.length > 1;

    return AppMediaPreviewPanel(
      title: att.name,
      subtitle: _subtitleFor(att),
      onSaveImage: _saveCurrentToGallery,
      actions: [
        if (_hasPromptInfo)
          IconButton(
            key: const ValueKey('gallery-toggle-info'),
            tooltip: _showInfoDrawer ? '收起画面信息' : '查看提示词与规格',
            onPressed: () => setState(() => _showInfoDrawer = !_showInfoDrawer),
            icon: QiaoyueIcon(
              QiaoyueIcons.prompt,
              size: 18,
              color: _showInfoDrawer ? qy.accent : qy.ink2,
            ),
          ),
        IconButton(
          key: const ValueKey('gallery-toggle-checkerboard'),
          tooltip: _checkerboard ? '关闭透明网格底纹' : '显示透明网格底纹',
          onPressed: () => setState(() => _checkerboard = !_checkerboard),
          icon: QiaoyueIcon(
            QiaoyueIcons.shapes,
            size: 18,
            color: _checkerboard ? qy.accent : qy.ink2,
          ),
        ),
        Builder(
          builder: (panelContext) => IconButton(
            key: const ValueKey('image-open-external'),
            tooltip: '用其他应用打开',
            onPressed: () =>
                unawaited(openFileExternallyWithFeedback(panelContext, att)),
            icon: QiaoyueIcon(
              QiaoyueIcons.externalOpen,
              size: 18,
              color: qy.ink2,
            ),
          ),
        ),
        IconButton(
          tooltip: '重置视图',
          onPressed: () =>
              _controllerFor(_currentIndex).value = Matrix4.identity(),
          icon: QiaoyueIcon(QiaoyueIcons.resetView, size: 18, color: qy.ink2),
        ),
      ],
      body: LayoutBuilder(
        builder: (context, constraints) {
          _viewportSize = constraints.biggest;
          return Stack(
            children: [
              if (_checkerboard)
                Positioned.fill(
                  child: CustomPaint(
                    painter: TransparencyCheckerboardPainter(
                      lightCell: qy.surface,
                      darkCell: qy.code,
                      cellSize: 12,
                    ),
                  ),
                ),
              PageView.builder(
                controller: _pageController,
                physics: _isZoomed
                    ? const NeverScrollableScrollPhysics()
                    : null,
                itemCount: widget.attachments.length,
                onPageChanged: (index) => setState(() {
                  _currentIndex = index;
                  final ctrl = _transforms[index];
                  _isZoomed =
                      ctrl != null && ctrl.value.getMaxScaleOnAxis() > 1.05;
                }),
                itemBuilder: (context, index) {
                  final item = widget.attachments[index];
                  final ctrl = _controllerFor(index);
                  return GestureDetector(
                    onDoubleTapDown: (d) => _doubleTapLocal = d.localPosition,
                    onDoubleTap: () => _handleDoubleTap(index),
                    child: InteractiveViewer(
                      transformationController: ctrl,
                      minScale: 0.5,
                      maxScale: 8.0,
                      boundaryMargin: const EdgeInsets.all(120),
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(AppSpacing.m),
                          child: Image.file(
                            File(item.localPath),
                            frameBuilder: attachmentImageFrame,
                            width: double.infinity,
                            height: double.infinity,
                            fit: BoxFit.contain,
                            errorBuilder: (_, _, _) => Text(
                              '图片文件已丢失',
                              style: TextStyle(color: qy.ink2),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          );
        },
      ),
      footer: (multi || _showInfoDrawer)
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_showInfoDrawer && _hasPromptInfo) ...[
                  const QiaoyueDashedDivider(),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 180),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.l,
                        AppSpacing.m,
                        AppSpacing.l,
                        AppSpacing.m,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (widget.specPills.isNotEmpty) ...[
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final pill in widget.specPills)
                                  QiaoyueStatusPill(
                                    label: pill,
                                    tone: QiaoyuePillTone.neutral,
                                  ),
                              ],
                            ),
                            const SizedBox(height: AppSpacing.s),
                          ],
                          if (widget.prompt != null &&
                              widget.prompt!.trim().isNotEmpty)
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: SelectableText(
                                    widget.prompt!.trim(),
                                    style: TextStyle(
                                      fontSize: 13,
                                      height: 20 / 13,
                                      color: qy.ink,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: '复制提示词',
                                  onPressed: () => unawaited(
                                    copyContentText(
                                      context,
                                      widget.prompt!.trim(),
                                    ),
                                  ),
                                  icon: QiaoyueIcon(
                                    QiaoyueIcons.copy,
                                    size: 16,
                                    color: qy.ink2,
                                  ),
                                ),
                              ],
                            ),
                          if (widget.revisedPrompt != null &&
                              widget.revisedPrompt!.trim().isNotEmpty) ...[
                            const SizedBox(height: AppSpacing.xs),
                            Text(
                              '优化提示词：${widget.revisedPrompt!.trim()}',
                              style: TextStyle(
                                fontSize: 12,
                                height: 18 / 12,
                                color: qy.ink2,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
                if (multi) ...[
                  const QiaoyueDashedDivider(),
                  SizedBox(
                    height: 68,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.l,
                        vertical: AppSpacing.s,
                      ),
                      itemCount: widget.attachments.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, index) {
                        final item = widget.attachments[index];
                        final selected = index == _currentIndex;
                        return GestureDetector(
                          key: ValueKey('gallery-thumb-$index'),
                          onTap: () => _pageController.animateToPage(
                            index,
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOutCubic,
                          ),
                          child: Container(
                            width: 52,
                            height: 52,
                            decoration: BoxDecoration(
                              borderRadius: AppRadius.tagAll,
                              border: Border.all(
                                color: selected ? qy.accent : qy.line,
                                width: selected ? 2 : 1,
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Image.file(
                              File(item.localPath),
                              fit: BoxFit.cover,
                              cacheWidth: 160,
                              errorBuilder: (_, _, _) => Center(
                                child: QiaoyueIcon(
                                  QiaoyueIcons.imageOff,
                                  size: 16,
                                  color: qy.ink3,
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ],
            )
          : null,
    );
  }
}
