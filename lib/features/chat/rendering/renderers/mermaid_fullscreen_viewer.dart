import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../../core/theme/qiaoyue_colors.dart';
import '../../../../core/widgets/app_snack_bar.dart';
import '../../../../core/widgets/qiaoyue_primitives.dart';
import '../../chat_markdown_scroll_view.dart';
import '../block_ir.dart';
import '../mermaid_asset_loader.dart';
import '../mermaid_render_engine.dart';
import '../sandbox_webview_pool.dart';

String _hexColor(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

String _mermaidThemeVariablesJs(QiaoyueColors qy, {required bool dark}) =>
    '''{
        darkMode: ${dark ? 'true' : 'false'},
        background: '${_hexColor(qy.bg)}',
        primaryColor: '${_hexColor(qy.code)}',
        primaryTextColor: '${_hexColor(qy.ink)}',
        primaryBorderColor: '${_hexColor(qy.line)}',
        lineColor: '${_hexColor(qy.thread)}',
        secondaryColor: '${_hexColor(qy.tag)}',
        tertiaryColor: '${_hexColor(qy.surface)}',
        fontFamily: 'sans-serif'
      }''';

/// Builds the fullscreen WebView fallback HTML for rare Mermaid diagrams that contain
/// `<foreignObject>` and cannot be rasterized directly onto `<canvas>`.
String buildMermaidFullscreenHtml({
  String? preRenderedSvg,
  String? mermaidScript,
  required String source,
  required QiaoyueColors qy,
  required bool dark,
}) {
  final encodedSvg = preRenderedSvg == null
      ? 'null'
      : jsonEncode(preRenderedSvg);
  final encodedSource = jsonEncode(source);
  final themeVars = _mermaidThemeVariablesJs(qy, dark: dark);
  final scriptTag = (preRenderedSvg == null && mermaidScript != null)
      ? '<script>$mermaidScript</script>'
      : '';
  return '''<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"/>
<style>
  html, body {
    margin: 0;
    padding: 0;
    width: 100%;
    height: 100%;
    overflow: hidden;
    background: ${_hexColor(qy.bg)};
    color: ${_hexColor(qy.ink)};
    font-family: sans-serif;
    touch-action: none;
    user-select: none;
    -webkit-user-select: none;
  }
  #stage { position: fixed; inset: 0; overflow: hidden; touch-action: none; }
  #canvas { position: absolute; left: 0; top: 0; transform-origin: 0 0; }
  #canvas svg { display: block; max-width: none !important; shape-rendering: geometricPrecision; }
</style>
</head>
<body>
<div id="stage"><div id="canvas"></div></div>
$scriptTag
<script>
(async function() {
  const stage = document.getElementById('stage');
  const canvas = document.getElementById('canvas');
  let baseWidth = 300, baseHeight = 200;
  let scale = 1, tx = 0, ty = 0, fitScale = 1;
  const MIN_RATIO = 0.4, MAX_RATIO = 8.0;

  function applyTransform() {
    canvas.style.transform = 'translate3d(' + tx + 'px,' + ty + 'px,0) scale(' + scale + ')';
  }

  function fitToViewport() {
    const sw = stage.clientWidth || window.innerWidth || 360;
    const sh = stage.clientHeight || window.innerHeight || 640;
    const pad = 24;
    const availW = Math.max(80, sw - pad * 2);
    const availH = Math.max(80, sh - pad * 2);
    const containScale = Math.min(availW / baseWidth, availH / baseHeight);
    fitScale = (!isFinite(containScale) || containScale <= 0) ? 1 : Math.min(containScale, 2.2);
    if (baseWidth * fitScale < availW * 0.55 && baseHeight > availH) {
      scale = Math.min(1.0, availW / baseWidth);
      tx = (sw - baseWidth * scale) * 0.5;
      ty = pad;
    } else {
      scale = fitScale;
      tx = (sw - baseWidth * scale) * 0.5;
      ty = (sh - baseHeight * scale) * 0.5;
    }
    applyTransform();
  }

  function zoomAround(newScale, cx, cy) {
    const minS = fitScale * MIN_RATIO;
    const maxS = Math.max(fitScale * MAX_RATIO, 6.0);
    const clamped = Math.max(minS, Math.min(maxS, newScale));
    const ratio = clamped / scale;
    tx = cx - (cx - tx) * ratio;
    ty = cy - (cy - ty) * ratio;
    scale = clamped;
    applyTransform();
  }

  window.phaseZoom = function(factor) {
    const sw = stage.clientWidth || window.innerWidth || 360;
    const sh = stage.clientHeight || window.innerHeight || 640;
    zoomAround(scale * factor, sw * 0.5, sh * 0.5);
  };
  window.phaseResetView = function() { fitToViewport(); };

  function measureSvgNaturalSize(svgEl) {
    let minX = 0, minY = 0, w = 0, h = 0;
    const vb = svgEl.getAttribute('viewBox');
    if (vb) {
      const parts = vb.trim().split(/[\\s,]+/).map(Number);
      if (parts.length === 4 && parts[2] > 0 && parts[3] > 0) {
        minX = parts[0]; minY = parts[1]; w = parts[2]; h = parts[3];
      }
    }
    try {
      const bb = svgEl.getBBox();
      if (bb && bb.width > 0 && bb.height > 0) {
        const pad = 8;
        if (w <= 0 || h <= 0) {
          minX = bb.x - pad; minY = bb.y - pad;
          w = bb.width + pad * 2; h = bb.height + pad * 2;
        } else {
          const x0 = Math.min(minX, bb.x - pad);
          const y0 = Math.min(minY, bb.y - pad);
          const x1 = Math.max(minX + w, bb.x + bb.width + pad);
          const y1 = Math.max(minY + h, bb.y + bb.height + pad);
          minX = x0; minY = y0; w = x1 - x0; h = y1 - y0;
        }
        svgEl.setAttribute('viewBox', minX + ' ' + minY + ' ' + w + ' ' + h);
      }
    } catch (_) {}
    if (w <= 0 || h <= 0) {
      const rect = svgEl.getBoundingClientRect();
      w = Math.max(60, rect.width || 300);
      h = Math.max(60, rect.height || 200);
    }
    svgEl.setAttribute('width', String(w));
    svgEl.setAttribute('height', String(h));
    svgEl.style.width = w + 'px';
    svgEl.style.height = h + 'px';
    return { w, h };
  }

  try {
    let svgMarkup = $encodedSvg;
    if (!svgMarkup) {
      mermaid.initialize({
        startOnLoad: false,
        securityLevel: 'strict',
        theme: 'base',
        themeVariables: $themeVars
      });
      const res = await mermaid.render('phase_mmd_fs', $encodedSource);
      svgMarkup = res.svg;
    }
    canvas.innerHTML = svgMarkup;
    const svgEl = canvas.querySelector('svg');
    if (svgEl) {
      const size = measureSvgNaturalSize(svgEl);
      baseWidth = size.w;
      baseHeight = size.h;
    }
    fitToViewport();
    if (window.PhaseMermaidFs) PhaseMermaidFs.postMessage('ready');
  } catch (err) {
    if (window.PhaseMermaidFs) {
      PhaseMermaidFs.postMessage('error:' + (err && err.message ? err.message : String(err)));
    }
  }

  window.addEventListener('resize', fitToViewport);

  let mode = 'none', startX = 0, startY = 0, startTx = 0, startTy = 0;
  let startDist = 0, startScale = 1, startMidX = 0, startMidY = 0;
  let lastTapAt = 0, lastTapX = 0, lastTapY = 0;
  function dist(t0, t1) { return Math.hypot(t1.clientX - t0.clientX, t1.clientY - t0.clientY) || 1; }

  stage.addEventListener('touchstart', function(e) {
    if (e.touches.length === 1) {
      const t = e.touches[0], now = Date.now();
      if (now - lastTapAt < 280 && Math.hypot(t.clientX - lastTapX, t.clientY - lastTapY) < 36) {
        lastTapAt = 0;
        if (scale > fitScale * 1.35) fitToViewport();
        else zoomAround(fitScale * 2.4, t.clientX, t.clientY);
        e.preventDefault();
        return;
      }
      lastTapAt = now; lastTapX = t.clientX; lastTapY = t.clientY;
      mode = 'pan'; startX = t.clientX; startY = t.clientY; startTx = tx; startTy = ty;
    } else if (e.touches.length === 2) {
      lastTapAt = 0; mode = 'pinch';
      const t0 = e.touches[0], t1 = e.touches[1];
      startDist = dist(t0, t1); startScale = scale;
      startMidX = (t0.clientX + t1.clientX) * 0.5; startMidY = (t0.clientY + t1.clientY) * 0.5;
      startTx = tx; startTy = ty;
    }
    e.preventDefault();
  }, { passive: false });

  stage.addEventListener('touchmove', function(e) {
    if (mode === 'pan' && e.touches.length === 1) {
      const t = e.touches[0];
      tx = startTx + (t.clientX - startX); ty = startTy + (t.clientY - startY);
      applyTransform();
    } else if (e.touches.length === 2) {
      const t0 = e.touches[0], t1 = e.touches[1];
      if (mode !== 'pinch') {
        mode = 'pinch'; startDist = dist(t0, t1); startScale = scale;
        startMidX = (t0.clientX + t1.clientX) * 0.5; startMidY = (t0.clientY + t1.clientY) * 0.5;
        startTx = tx; startTy = ty;
      }
      const curDist = dist(t0, t1);
      const curMidX = (t0.clientX + t1.clientX) * 0.5, curMidY = (t0.clientY + t1.clientY) * 0.5;
      const minS = fitScale * MIN_RATIO, maxS = Math.max(fitScale * MAX_RATIO, 6.0);
      const nextScale = Math.max(minS, Math.min(maxS, startScale * (curDist / startDist)));
      const ratio = nextScale / startScale;
      tx = curMidX - (startMidX - startTx) * ratio; ty = curMidY - (startMidY - startTy) * ratio;
      scale = nextScale;
      applyTransform();
    }
    e.preventDefault();
  }, { passive: false });

  stage.addEventListener('touchend', function(e) {
    if (e.touches.length === 1) {
      const t = e.touches[0];
      mode = 'pan'; startX = t.clientX; startY = t.clientY; startTx = tx; startTy = ty;
    } else if (e.touches.length === 0) {
      mode = 'none';
    }
  });
})();
</script>
</body>
</html>''';
}

/// Opens a fullscreen Qiaoyue zoomable viewer for a Mermaid diagram.
///
/// Uses [MaterialPageRoute] so entry/exit transitions and Android Predictive Back
/// gesture previews match the rest of the app via `AppPageTransitionsBuilder`.
/// Unfocuses any active text field before pushing so closing the viewer never
/// re-opens the soft keyboard.
Future<void> showMermaidFullscreenViewer(
  BuildContext context, {
  required DiagramBlockPayload payload,
  MermaidRenderResult? rendered,
}) {
  FocusManager.instance.primaryFocus?.unfocus();
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) =>
          _MermaidFullscreenPage(payload: payload, rendered: rendered),
    ),
  );
}

class _MermaidFullscreenPage extends StatefulWidget {
  const _MermaidFullscreenPage({required this.payload, this.rendered});

  final DiagramBlockPayload payload;
  final MermaidRenderResult? rendered;

  @override
  State<_MermaidFullscreenPage> createState() => _MermaidFullscreenPageState();
}

class _MermaidFullscreenPageState extends State<_MermaidFullscreenPage> {
  final TransformationController _transform = TransformationController();
  Size _viewportSize = Size.zero;
  Offset? _doubleTapLocal;
  WebViewController? _webFallbackController;
  bool _loadingWebFallback = false;
  bool _webReady = false;
  bool _copied = false;
  String? _error;
  Timer? _copyTimer;
  Brightness? _loadedBrightness;

  bool get _useWebFallback =>
      widget.rendered?.hasImage != true &&
      SandboxWebViewPool.isSupportedPlatform;

  @override
  void dispose() {
    _copyTimer?.cancel();
    _transform.dispose();
    final ctrl = _webFallbackController;
    if (ctrl != null) {
      SandboxWebViewPool.disposeModalController(ctrl);
    }
    super.dispose();
  }

  Future<void> _ensureWebFallback(
    QiaoyueColors qy,
    Brightness brightness,
  ) async {
    if (!_useWebFallback) return;
    if (_webFallbackController != null && _loadedBrightness == brightness) {
      return;
    }
    if (_loadingWebFallback) return;
    _loadingWebFallback = true;
    try {
      final rawSvg = widget.rendered?.rawSvg;
      final hasSvg = rawSvg != null && rawSvg.isNotEmpty;
      final script = hasSvg ? null : await MermaidAssetLoader.loadScript();
      if (!mounted) return;
      final ctrl =
          _webFallbackController ?? SandboxWebViewPool.createModalController();
      if (_webFallbackController == null) {
        await ctrl.addJavaScriptChannel(
          'PhaseMermaidFs',
          onMessageReceived: (msg) {
            if (!mounted) return;
            if (msg.message == 'ready') {
              setState(() {
                _webReady = true;
                _error = null;
              });
            } else if (msg.message.startsWith('error:')) {
              setState(() {
                _webReady = true;
                _error = msg.message.substring(6);
              });
            }
          },
        );
      }
      final html = buildMermaidFullscreenHtml(
        preRenderedSvg: hasSvg ? rawSvg : null,
        mermaidScript: script,
        source: widget.payload.source,
        qy: qy,
        dark: brightness == Brightness.dark,
      );
      await ctrl.loadHtmlString(html, baseUrl: 'https://phase.local/');
      if (!mounted) return;
      setState(() {
        _webFallbackController = ctrl;
        _loadedBrightness = brightness;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _webReady = true;
          _error = '离线 Mermaid 资源加载失败';
        });
      }
    } finally {
      _loadingWebFallback = false;
    }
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
    final ctrl = _webFallbackController;
    if (ctrl != null) {
      unawaited(
        ctrl.runJavaScript('window.phaseZoom && window.phaseZoom($factor);'),
      );
      return;
    }
    final current = _transform.value.getMaxScaleOnAxis();
    final center = Offset(
      _viewportSize.width * 0.5,
      _viewportSize.height * 0.5,
    );
    _zoomAround(current * factor, center);
  }

  void _resetView() {
    final ctrl = _webFallbackController;
    if (ctrl != null) {
      unawaited(
        ctrl.runJavaScript('window.phaseResetView && window.phaseResetView();'),
      );
      return;
    }
    _transform.value = Matrix4.identity();
  }

  void _onDoubleTapNative() {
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
      await Clipboard.setData(ClipboardData(text: widget.payload.source));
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
    final brightness = Theme.of(context).brightness;
    final p = widget.payload;

    if (_useWebFallback &&
        (_webFallbackController == null || _loadedBrightness != brightness)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_ensureWebFallback(qy, brightness));
      });
    }

    final Uint8List? pngBytes = widget.rendered?.pngBytes;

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
                      'Mermaid · ${p.diagramType}',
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
                    tooltip: _copied ? '已复制源码' : '复制源码',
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
              child: _error != null
                  ? _buildErrorBody(qy, _error!, p.source)
                  : pngBytes != null && pngBytes.isNotEmpty
                  ? LayoutBuilder(
                      builder: (context, constraints) {
                        _viewportSize = constraints.biggest;
                        return GestureDetector(
                          onDoubleTapDown: (d) =>
                              _doubleTapLocal = d.localPosition,
                          onDoubleTap: _onDoubleTapNative,
                          child: InteractiveViewer(
                            transformationController: _transform,
                            minScale: 0.5,
                            maxScale: 8.0,
                            boundaryMargin: const EdgeInsets.all(120),
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.all(20),
                                child: Image.memory(
                                  pngBytes,
                                  fit: BoxFit.contain,
                                  filterQuality: FilterQuality.medium,
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    )
                  : _webFallbackController != null
                  ? Stack(
                      fit: StackFit.expand,
                      children: [
                        WebViewWidget(controller: _webFallbackController!),
                        if (!_webReady)
                          Center(
                            child: SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: qy.accent,
                              ),
                            ),
                          ),
                      ],
                    )
                  : InteractiveViewer(
                      transformationController: _transform,
                      minScale: 0.5,
                      maxScale: 6.0,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: qy.surface,
                              border: Border.all(color: qy.line),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: ChatMarkdownScrollView(
                              child: Text(
                                p.source,
                                style: QiaoyueTypography.mono(
                                  fontSize: 13,
                                  height: 20,
                                  color: qy.ink,
                                  tabular: false,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorBody(QiaoyueColors qy, String error, String source) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: qy.errBg,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(LucideIcons.circleAlert, size: 15, color: qy.err),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    error,
                    style: TextStyle(fontSize: 13, color: qy.err),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          ChatMarkdownScrollView(
            child: Text(
              source,
              style: QiaoyueTypography.mono(
                fontSize: 12.5,
                height: 19,
                color: qy.ink2,
                tabular: false,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
