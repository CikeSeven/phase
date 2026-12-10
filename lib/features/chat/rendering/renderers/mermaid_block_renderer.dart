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
import '../mermaid_render_engine.dart';
import 'mermaid_fullscreen_viewer.dart';
import '../../../../core/widgets/icons/icons.dart';

/// 100% offline Mermaid diagram renderer backed by the single shared headless
/// [MermaidRenderEngine] + LRU bitmap cache.
///
/// Renders diagrams inside chat messages as pure native Flutter `Image.memory` with
/// `BoxFit.contain` (zero `PlatformView` flickering, zero eviction ping-pong, zero
/// clipping on tall diagrams, and 120Hz native fullscreen pinch-zoom matching SVG).
class MermaidBlockRenderer implements BlockRenderer {
  const MermaidBlockRenderer();

  @override
  Widget build(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload as DiagramBlockPayload;
    return _MermaidCard(payload: payload);
  }
}

class _MermaidCard extends StatefulWidget {
  const _MermaidCard({required this.payload});

  final DiagramBlockPayload payload;

  @override
  State<_MermaidCard> createState() => _MermaidCardState();
}

class _MermaidCardState extends State<_MermaidCard> {
  static const double _maxInlinePreviewHeight = 420.0;

  bool _showSource = false;
  bool _copied = false;
  bool _loading = false;
  String? _renderError;
  MermaidRenderResult? _rendered;
  Brightness? _loadedBrightness;
  String? _loadedSource;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _syncFromCacheOrRequest(QiaoyueColors qy, Brightness brightness) {
    final p = widget.payload;
    if (!p.closed || !p.valid || _showSource) return;

    // Frame-0 synchronous memory cache hit (works both on Android and in unit tests).
    final cached = MermaidRenderEngine.getCached(p.source, brightness);
    if (cached != null) {
      if (!identical(_rendered, cached) ||
          _loadedBrightness != brightness ||
          _loadedSource != p.source) {
        _rendered = cached;
        _loadedBrightness = brightness;
        _loadedSource = p.source;
        _renderError = null;
        _loading = false;
      }
      return;
    }

    if (!MermaidRenderEngine.isAvailable) return;
    if (_loading &&
        _loadedBrightness == brightness &&
        _loadedSource == p.source) {
      return;
    }
    if (_renderError != null &&
        _loadedBrightness == brightness &&
        _loadedSource == p.source) {
      return;
    }

    _loading = true;
    _loadedBrightness = brightness;
    _loadedSource = p.source;
    _renderError = null;
    final targetSource = p.source;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_runRender(targetSource, qy, brightness));
    });
  }

  Future<void> _runRender(
    String targetSource,
    QiaoyueColors qy,
    Brightness brightness,
  ) async {
    try {
      final result = await MermaidRenderEngine.render(
        source: targetSource,
        qy: qy,
        brightness: brightness,
      );
      if (!mounted ||
          widget.payload.source != targetSource ||
          _loadedBrightness != brightness) {
        return;
      }
      setState(() {
        _rendered = result;
        _loading = false;
        _renderError = null;
      });
    } catch (e) {
      if (!mounted ||
          widget.payload.source != targetSource ||
          _loadedBrightness != brightness) {
        return;
      }
      final msg = e is FormatException ? e.message : '离线 Mermaid 渲染失败';
      setState(() {
        _loading = false;
        _renderError = msg;
      });
    }
  }

  void _openFullscreen() {
    final p = widget.payload;
    if (!p.closed || !p.valid || _renderError != null) return;
    final brightness = Theme.of(context).brightness;
    final currentRendered =
        _loadedBrightness == brightness && _loadedSource == p.source
        ? _rendered
        : MermaidRenderEngine.getCached(p.source, brightness);
    unawaited(
      showMermaidFullscreenViewer(
        context,
        payload: p,
        rendered: currentRendered,
      ),
    );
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

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final brightness = Theme.of(context).brightness;
    final p = widget.payload;
    final lineCount = p.source.isEmpty ? 0 : p.source.split('\n').length;

    _syncFromCacheOrRequest(qy, brightness);

    final title = p.closed
        ? 'Mermaid · ${p.diagramType}'
        : 'Mermaid 构建中 · $lineCount 行';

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
                      QiaoyueIcon(
                        QiaoyueIcons.diagram,
                        size: 15,
                        color: qy.ink2,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          title,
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
                      if (p.closed)
                        IconButton(
                          tooltip: _showSource ? '查看图表' : '查看源码',
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: () =>
                              setState(() => _showSource = !_showSource),
                          icon: QiaoyueIcon(
                            _showSource
                                ? QiaoyueIcons.preview
                                : QiaoyueIcons.code,
                            size: 15,
                            color: _showSource ? qy.accent : qy.ink2,
                          ),
                        ),
                      if (p.closed && p.valid && _renderError == null)
                        IconButton(
                          tooltip: '全屏缩放',
                          style: IconButton.styleFrom(
                            minimumSize: const Size.square(32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: _openFullscreen,
                          icon: QiaoyueIcon(
                            QiaoyueIcons.fullscreen,
                            size: 15,
                            color: qy.ink2,
                          ),
                        ),
                      IconButton(
                        tooltip: _copied ? '已复制源码' : '复制 Mermaid 源码',
                        style: IconButton.styleFrom(
                          minimumSize: const Size.square(32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          padding: EdgeInsets.zero,
                        ),
                        onPressed: _copy,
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
              if (!p.closed || _showSource || !p.valid || _renderError != null)
                _buildSourceFallback(qy, p)
              else if (_rendered != null && _rendered!.hasImage)
                _buildRenderedImage(qy, _rendered!)
              else if (_rendered != null && _rendered!.rawSvg != null)
                _buildFullscreenOnlyFallback(qy)
              else if (_loading)
                _buildLoadingPlaceholder(qy)
              else
                _buildStaticPreview(qy, p),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRenderedImage(QiaoyueColors qy, MermaidRenderResult rendered) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth.isFinite
            ? (constraints.maxWidth - 24).clamp(120.0, 1200.0)
            : 320.0;
        final scaleByW = (maxW / rendered.width).clamp(0.05, 1.0);
        final heightAtW = rendered.height * scaleByW;
        final tallScaledDown = heightAtW > _maxInlinePreviewHeight;
        final wideScaledDown = !tallScaledDown && scaleByW < 0.65;
        final scaledDown = tallScaledDown || wideScaledDown;
        final displayHeight = heightAtW.clamp(80.0, _maxInlinePreviewHeight);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _openFullscreen,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: SizedBox(
                  height: displayHeight,
                  child: Center(
                    child: Image.memory(
                      rendered.pngBytes!,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                ),
              ),
            ),
            if (scaledDown) ...[
              const QiaoyueDashedDivider(),
              SelectionContainer.disabled(
                child: InkWell(
                  onTap: _openFullscreen,
                  child: Container(
                    color: qy.code,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        QiaoyueIcon(
                          QiaoyueIcons.fullscreen,
                          size: 13,
                          color: qy.ink2,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          tallScaledDown
                              ? '图幅较长已完整缩放 · 点按全屏放大查看细节'
                              : '图幅较宽已完整缩放 · 点按全屏放大查看细节',
                          style: TextStyle(
                            fontSize: 12,
                            height: 18 / 12,
                            color: qy.ink2,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildFullscreenOnlyFallback(QiaoyueColors qy) {
    return SelectionContainer.disabled(
      child: InkWell(
        onTap: _openFullscreen,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 22),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              QiaoyueIcon(QiaoyueIcons.fullscreen, size: 15, color: qy.ink2),
              const SizedBox(width: 8),
              Text(
                '图表已就绪 · 点按全屏缩放查看',
                style: TextStyle(fontSize: 13, color: qy.ink2),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLoadingPlaceholder(QiaoyueColors qy) {
    return SizedBox(
      height: 140,
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 15,
              height: 15,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: qy.accent,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '正在渲染 Mermaid 图表…',
              style: TextStyle(fontSize: 12.5, color: qy.ink2),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStaticPreview(QiaoyueColors qy, DiagramBlockPayload p) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _openFullscreen,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                QiaoyueIcon(QiaoyueIcons.diagram, size: 14, color: qy.ink2),
                const SizedBox(width: 6),
                Text(
                  '离线 Mermaid 视图（${p.diagramType}）',
                  style: TextStyle(fontSize: 12, color: qy.ink2),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ChatMarkdownScrollView(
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
          ],
        ),
      ),
    );
  }

  Widget _buildSourceFallback(QiaoyueColors qy, DiagramBlockPayload p) {
    final err = _renderError ?? p.errorHint;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (p.closed && err != null)
          Container(
            color: qy.errBg,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                QiaoyueIcon(QiaoyueIcons.error, size: 14, color: qy.err),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    err,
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
      ],
    );
  }
}
