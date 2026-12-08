import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/qiaoyue_colors.dart';
import '../../../../core/widgets/app_snack_bar.dart';
import '../../../../core/widgets/qiaoyue_primitives.dart';
import '../../chat_markdown_scroll_view.dart';
import '../block_ir.dart';
import '../block_renderer.dart';
import '../mermaid_asset_loader.dart';
import '../sandbox_webview_pool.dart';

/// 100% offline Mermaid diagram renderer using bundled `mermaid.min.js.gz`,
/// Qiaoyue warm light/dark theme variables, and pooled [SandboxWebViewPool] (max 2 active).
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
  final Object _poolToken = Object();
  WebViewController? _controller;
  bool _showSource = false;
  bool _evicted = false;
  bool _copied = false;
  bool _loading = false;
  String? _renderError;
  double _height = 240;
  Brightness? _loadedBrightness;
  String? _loadedSource;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    SandboxWebViewPool.release(_poolToken);
    super.dispose();
  }

  Future<void> _ensureRendered(QiaoyueColors qy, Brightness brightness) async {
    if (!widget.payload.closed || !widget.payload.valid) return;
    if (!SandboxWebViewPool.isSupportedPlatform) return;
    if (_controller != null &&
        _loadedBrightness == brightness &&
        _loadedSource == widget.payload.source) {
      return;
    }
    if (_loading) return;
    _loading = true;
    try {
      final script = await MermaidAssetLoader.loadScript();
      if (!mounted) return;
      final ctrl = SandboxWebViewPool.acquire(
        ownerToken: _poolToken,
        onEvicted: () {
          if (mounted) {
            setState(() {
              _controller = null;
              _evicted = true;
            });
          }
        },
      );
      ctrl.addJavaScriptChannel(
        'PhaseMermaid',
        onMessageReceived: (msg) {
          if (!mounted) return;
          final raw = msg.message;
          if (raw.startsWith('height:')) {
            final h = double.tryParse(raw.substring(7));
            if (h != null && h.isFinite) {
              setState(() => _height = h.clamp(120.0, 520.0));
            }
          } else if (raw.startsWith('error:')) {
            setState(() => _renderError = raw.substring(6));
          }
        },
      );
      final html = _buildOfflineHtml(
        mermaidScript: script,
        source: widget.payload.source,
        qy: qy,
        dark: brightness == Brightness.dark,
      );
      await ctrl.loadHtmlString(html);
      if (!mounted) return;
      setState(() {
        _controller = ctrl;
        _evicted = false;
        _renderError = null;
        _loadedBrightness = brightness;
        _loadedSource = widget.payload.source;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _renderError = '离线 Mermaid 资源加载失败');
      }
    } finally {
      _loading = false;
    }
  }

  static String _hex(Color c) =>
      '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  static String _buildOfflineHtml({
    required String mermaidScript,
    required String source,
    required QiaoyueColors qy,
    required bool dark,
  }) {
    final encodedSource = jsonEncode(source);
    return '''<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=4,user-scalable=yes"/>
<style>
  html, body {
    margin: 0; padding: 10px;
    background: ${_hex(qy.surface)};
    color: ${_hex(qy.ink)};
    font-family: sans-serif;
    overflow: auto;
  }
  #out { display: flex; justify-content: center; align-items: center; min-height: 80px; }
  #out svg { max-width: 100%; height: auto; }
</style>
</head>
<body>
<div id="out"></div>
<script>$mermaidScript</script>
<script>
(async function() {
  try {
    mermaid.initialize({
      startOnLoad: false,
      securityLevel: 'strict',
      theme: 'base',
      themeVariables: {
        darkMode: ${dark ? 'true' : 'false'},
        background: '${_hex(qy.surface)}',
        primaryColor: '${_hex(qy.code)}',
        primaryTextColor: '${_hex(qy.ink)}',
        primaryBorderColor: '${_hex(qy.line)}',
        lineColor: '${_hex(qy.thread)}',
        secondaryColor: '${_hex(qy.tag)}',
        tertiaryColor: '${_hex(qy.bg)}',
        fontFamily: 'sans-serif'
      }
    });
    const src = $encodedSource;
    const { svg } = await mermaid.render('phase_mmd', src);
    const out = document.getElementById('out');
    out.innerHTML = svg;
    const h = Math.ceil(out.getBoundingClientRect().height + 24);
    if (window.PhaseMermaid) PhaseMermaid.postMessage('height:' + h);
  } catch (err) {
    if (window.PhaseMermaid) PhaseMermaid.postMessage('error:' + (err && err.message ? err.message : String(err)));
  }
})();
</script>
</body>
</html>''';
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

    if (p.closed &&
        p.valid &&
        !_showSource &&
        !_evicted &&
        SandboxWebViewPool.isSupportedPlatform &&
        (_controller == null ||
            _loadedBrightness != brightness ||
            _loadedSource != p.source)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_ensureRendered(qy, brightness));
      });
    }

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
                      Icon(LucideIcons.workflow, size: 15, color: qy.ink2),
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
                          icon: Icon(
                            _showSource ? LucideIcons.eye : LucideIcons.codeXml,
                            size: 15,
                            color: _showSource ? qy.accent : qy.ink2,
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
              if (!p.closed || _showSource || !p.valid || _renderError != null)
                _buildSourceFallback(qy, p)
              else if (_evicted)
                _buildEvictedPlaceholder(qy, brightness)
              else if (_controller != null)
                SizedBox(
                  height: _height,
                  child: WebViewWidget(controller: _controller!),
                )
              else
                _buildStaticPreview(qy, p),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEvictedPlaceholder(QiaoyueColors qy, Brightness brightness) {
    return SelectionContainer.disabled(
      child: InkWell(
        onTap: () {
          setState(() => _evicted = false);
          unawaited(_ensureRendered(qy, brightness));
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(LucideIcons.refreshCw, size: 15, color: qy.ink2),
              const SizedBox(width: 8),
              Text(
                '已回收离屏图表示例，点按恢复渲染',
                style: TextStyle(fontSize: 13, color: qy.ink2),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStaticPreview(QiaoyueColors qy, DiagramBlockPayload p) {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(LucideIcons.gitBranch, size: 14, color: qy.ink2),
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
                Icon(LucideIcons.circleAlert, size: 14, color: qy.err),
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
