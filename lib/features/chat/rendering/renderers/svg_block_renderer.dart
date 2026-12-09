import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/qiaoyue_colors.dart';
import '../../../../core/widgets/app_snack_bar.dart';
import '../../../../core/widgets/qiaoyue_primitives.dart';
import '../../chat_markdown_scroll_view.dart';
import '../block_ir.dart';
import '../block_renderer.dart';

/// Pure native `flutter_svg` zero-WebView renderer for Rust-sanitized SVG blocks.
///
/// Supports anti-jitter streaming placeholder, source toggle, fullscreen pinch-zoom,
/// copy, and graceful diagnostic fallback on invalid SVG markup.
class SvgBlockRenderer implements BlockRenderer {
  const SvgBlockRenderer();

  @override
  Widget build(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload as DiagramBlockPayload;
    return _SvgDiagramCard(payload: payload);
  }
}

class _SvgDiagramCard extends StatefulWidget {
  const _SvgDiagramCard({required this.payload});

  final DiagramBlockPayload payload;

  @override
  State<_SvgDiagramCard> createState() => _SvgDiagramCardState();
}

class _SvgDiagramCardState extends State<_SvgDiagramCard> {
  bool _showSource = false;
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.payload.source));
      if (!mounted) return;
      _timer?.cancel();
      setState(() => _copied = true);
      _timer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _copied = false);
      });
    } on PlatformException {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('复制失败，请重试')));
    }
  }

  void _openFullscreen() {
    final p = widget.payload;
    if (!p.valid || !p.closed) return;
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => _SvgFullscreenPage(source: p.source),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final p = widget.payload;
    final lineCount = p.source.isEmpty ? 0 : p.source.split('\n').length;

    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
        child: Material(
          color: qy.surface,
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
                child: Container(
                  color: qy.code,
                  padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
                  child: Row(
                    children: [
                      Icon(LucideIcons.shapes, size: 15, color: qy.ink2),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          p.closed ? 'SVG 矢量图' : 'SVG 构建中 · $lineCount 行',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 18 / 12,
                            fontWeight: FontWeight.w600,
                            color: p.closed ? qy.ink2 : qy.accent,
                            fontFeatures: QiaoyueTypography.tabularFeatures,
                          ),
                        ),
                      ),
                      if (p.closed && p.valid) ...[
                        IconButton(
                          tooltip: _showSource ? '查看图形' : '查看源码',
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: () =>
                              setState(() => _showSource = !_showSource),
                          icon: Icon(
                            _showSource ? LucideIcons.eye : LucideIcons.codeXml,
                            size: 15,
                            color: _showSource ? qy.accent : qy.ink2,
                          ),
                        ),
                        IconButton(
                          tooltip: '全屏缩放',
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: _openFullscreen,
                          icon: Icon(
                            LucideIcons.maximize2,
                            size: 15,
                            color: qy.ink2,
                          ),
                        ),
                      ],
                      IconButton(
                        tooltip: _copied ? '已复制 SVG' : '复制 SVG 源码',
                        style: IconButton.styleFrom(
                          minimumSize: const Size.square(32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          padding: EdgeInsets.zero,
                        ),
                        onPressed: _copy,
                        icon: Icon(
                          _copied ? LucideIcons.check : LucideIcons.copy,
                          size: 15,
                          color: _copied ? qy.ready : qy.ink2,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const QiaoyueDashedDivider(),
              if (!p.closed || _showSource || !p.valid) ...[
                if (p.closed && !p.valid && p.errorHint != null)
                  Container(
                    color: qy.errBg,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        Icon(LucideIcons.circleAlert, size: 14, color: qy.err),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            p.errorHint!,
                            style: TextStyle(fontSize: 12, color: qy.err),
                          ),
                        ),
                      ],
                    ),
                  ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: SingleChildScrollView(
                    child: ChatMarkdownScrollView(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        p.source,
                        style: QiaoyueTypography.mono(
                          fontSize: 12,
                          height: 18,
                          color: qy.ink3,
                          tabular: false,
                        ),
                      ),
                    ),
                  ),
                ),
              ] else
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _openFullscreen,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: 80,
                        maxHeight: 320,
                      ),
                      child: Center(
                        child: SvgPicture.string(
                          p.source,
                          fit: BoxFit.contain,
                          placeholderBuilder: (_) => const SizedBox(height: 80),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SvgFullscreenPage extends StatefulWidget {
  const _SvgFullscreenPage({required this.source});

  final String source;

  @override
  State<_SvgFullscreenPage> createState() => _SvgFullscreenPageState();
}

class _SvgFullscreenPageState extends State<_SvgFullscreenPage> {
  final TransformationController _transform = TransformationController();
  Size _viewportSize = Size.zero;
  Offset? _doubleTapLocal;
  bool _copied = false;
  Timer? _copyTimer;

  @override
  void dispose() {
    _copyTimer?.cancel();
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

  void _zoomBy(double factor) {
    final current = _transform.value.getMaxScaleOnAxis();
    _zoomAround(
      current * factor,
      Offset(_viewportSize.width * 0.5, _viewportSize.height * 0.5),
    );
  }

  void _resetView() {
    _transform.value = Matrix4.identity();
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

  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.source));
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

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Scaffold(
      backgroundColor: qy.bg,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(LucideIcons.x, color: qy.ink),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      'SVG 矢量图',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: QiaoyueTypography.serif(
                        fontSize: 17,
                        height: 24,
                        color: qy.ink,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '缩小',
                    onPressed: () => _zoomBy(0.8),
                    icon: Icon(LucideIcons.zoomOut, size: 18, color: qy.ink2),
                  ),
                  IconButton(
                    tooltip: '放大',
                    onPressed: () => _zoomBy(1.25),
                    icon: Icon(LucideIcons.zoomIn, size: 18, color: qy.ink2),
                  ),
                  IconButton(
                    tooltip: '重置视图',
                    onPressed: _resetView,
                    icon: Icon(LucideIcons.rotateCcw, size: 18, color: qy.ink2),
                  ),
                  IconButton(
                    tooltip: _copied ? '已复制 SVG' : '复制 SVG 源码',
                    onPressed: _copy,
                    icon: Icon(
                      _copied ? LucideIcons.check : LucideIcons.copy,
                      size: 18,
                      color: _copied ? qy.ready : qy.ink2,
                    ),
                  ),
                ],
              ),
            ),
            const QiaoyueDashedDivider(),
            Expanded(
              child: LayoutBuilder(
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
                          padding: const EdgeInsets.all(24),
                          child: SvgPicture.string(
                            widget.source,
                            fit: BoxFit.contain,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
