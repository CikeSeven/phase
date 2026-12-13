import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:path/path.dart' as p;
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_media_preview_panel.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/attachment.dart';
import '../chat/rendering/sandbox_webview_pool.dart';
import 'external_file_opener.dart';
import 'file_code_viewer.dart';
import 'gallery_image_saver.dart';

/// 判断 SVG 源码是否包含 `flutter_svg` 无法完整支持的网页级特性（如 `<foreignObject>`、`<style>`、动画或脚本）。
bool svgRequiresWebViewRenderer(String source) =>
    _webOnlySvgPattern.hasMatch(source);

final RegExp _webOnlySvgPattern = RegExp(
  r'<\s*(?:foreignObject|script|style|animate|animateTransform|animateMotion|set)\b',
  caseSensitive: false,
);

/// 应用内本地 SVG 矢量图预览与源码查看页面。
///
/// 职责边界：
/// - 输入：本地 `.svg` [attachment]；
/// - 输出：常规矢量图使用原生 `SvgPicture` 实现 120Hz 双指缩放与保存 PNG 到相册；
///   含 `<foreignObject>` / `<style>` / 动画的复杂 SVG 在 Android 上自动使用锁定沙箱 WebView 完整渲染；
///   同时支持「预览 / 源码」切换、复制源码与用其他应用打开。
class SvgFilePreviewPage extends StatefulWidget {
  const SvgFilePreviewPage({required this.attachment, super.key});

  final Attachment attachment;

  @override
  State<SvgFilePreviewPage> createState() => _SvgFilePreviewPageState();
}

class _SvgFilePreviewPageState extends State<SvgFilePreviewPage> {
  final TransformationController _transform = TransformationController();
  Size _viewportSize = Size.zero;
  Offset? _doubleTapLocal;

  bool _loading = true;
  bool _showSource = false;
  String _source = '';
  String? _error;

  bool _preferWebView = false;
  WebViewController? _webController;
  Brightness? _webBrightness;

  bool _copied = false;
  Timer? _copyTimer;

  static const int _syncReadLimitBytes = 2 * 1024 * 1024;

  @override
  void initState() {
    super.initState();
    if (!_tryLoadSync()) {
      unawaited(_load());
    }
  }

  /// 常见矢量文件体积较小，首帧同步读取可消除打开瞬间闪烁加载圈。
  bool _tryLoadSync() {
    try {
      final file = File(widget.attachment.localPath);
      if (!file.existsSync() || file.lengthSync() > _syncReadLimitBytes) {
        return false;
      }
      final raw = file.readAsStringSync();
      _source = raw;
      _preferWebView =
          svgRequiresWebViewRenderer(raw) &&
          SandboxWebViewPool.isSupportedPlatform;
      _loading = false;
      return true;
    } on Object {
      return false;
    }
  }

  @override
  void dispose() {
    _copyTimer?.cancel();
    _transform.dispose();
    final ctrl = _webController;
    _webController = null;
    if (ctrl != null) {
      SandboxWebViewPool.disposeModalController(ctrl);
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final raw = await File(widget.attachment.localPath).readAsString();
      if (!mounted) return;
      final needsWeb =
          svgRequiresWebViewRenderer(raw) &&
          SandboxWebViewPool.isSupportedPlatform;
      setState(() {
        _source = raw;
        _preferWebView = needsWeb;
        _loading = false;
      });
    } on FileSystemException {
      if (mounted) {
        setState(() {
          _error = '读取 SVG 文件失败';
          _loading = false;
        });
      }
    } on FormatException {
      if (mounted) {
        setState(() {
          _error = 'SVG 文件编码无效，无法解析';
          _loading = false;
        });
      }
    }
  }

  void _ensureWebRenderer(QiaoyueColors qy, Brightness brightness) {
    if (!_preferWebView || !SandboxWebViewPool.isSupportedPlatform) return;
    if (_webController != null && _webBrightness == brightness) return;
    final ctrl = _webController ?? SandboxWebViewPool.createModalController();
    unawaited(ctrl.enableZoom(true));
    final html = _buildSvgWebHtml(_source, qy);
    unawaited(ctrl.loadHtmlString(html));
    _webController = ctrl;
    _webBrightness = brightness;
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
    return saveImageToGalleryWithFeedback(
      panelContext,
      save: () async {
        final pngBytes = await rasterizeSvgToPng(
          _source,
          backgroundColor: qy.bg,
        );
        final stem = p.basenameWithoutExtension(widget.attachment.name);
        final name = '${stem.isEmpty ? 'image' : stem}.png';
        return saveBytesToGallery(bytes: pngBytes, fileName: name);
      },
    );
  }

  Future<void> _copy(BuildContext panelContext) async {
    try {
      await Clipboard.setData(ClipboardData(text: _source));
      if (!mounted) return;
      _copyTimer?.cancel();
      setState(() => _copied = true);
      _copyTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _copied = false);
      });
    } on PlatformException {
      if (!panelContext.mounted) return;
      ScaffoldMessenger.maybeOf(panelContext)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('复制失败，请重试')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final brightness = Theme.of(context).brightness;
    final size = formatPreviewFileSize(widget.attachment.size);

    if (!_loading && _error == null && !_showSource && _preferWebView) {
      _ensureWebRenderer(qy, brightness);
    }

    return AppMediaPreviewPanel(
      title: widget.attachment.name,
      subtitle: _showSource ? 'SVG 源码 · $size' : 'SVG 矢量图 · $size',
      onSaveImage: !_loading && _error == null && !_preferWebView
          ? (panelContext) => _saveToGallery(panelContext, qy)
          : null,
      actions: [
        IconButton(
          key: const ValueKey('svg-preview-toggle-mode'),
          tooltip: _showSource ? '查看图形' : '查看源码',
          onPressed: _loading
              ? null
              : () => setState(() => _showSource = !_showSource),
          icon: QiaoyueIcon(
            _showSource ? QiaoyueIcons.preview : QiaoyueIcons.code,
            size: 18,
            color: _showSource ? qy.accent : qy.ink2,
          ),
        ),
        if (_showSource)
          Builder(
            builder: (panelContext) => IconButton(
              key: const ValueKey('svg-preview-copy'),
              tooltip: _copied ? '已复制源码' : '复制 SVG 源码',
              onPressed: () => unawaited(_copy(panelContext)),
              icon: QiaoyueAnimatedIcon.trigger(
                QiaoyueMotions.copy,
                trigger: _copied ? true : null,
                icon: _copied ? QiaoyueIcons.confirm : QiaoyueIcons.copy,
                size: 18,
                color: _copied ? qy.ready : qy.ink2,
              ),
            ),
          )
        else if (!_preferWebView)
          IconButton(
            tooltip: '重置视图',
            onPressed: () => _transform.value = Matrix4.identity(),
            icon: QiaoyueIcon(QiaoyueIcons.resetView, size: 18, color: qy.ink2),
          ),
        Builder(
          builder: (panelContext) => IconButton(
            key: const ValueKey('svg-preview-open-external'),
            tooltip: '用其他应用打开',
            onPressed: () => unawaited(
              openFileExternallyWithFeedback(panelContext, widget.attachment),
            ),
            icon: QiaoyueIcon(
              QiaoyueIcons.externalOpen,
              size: 18,
              color: qy.ink2,
            ),
          ),
        ),
      ],
      body: _buildBody(qy),
    );
  }

  Widget _buildBody(QiaoyueColors qy) {
    if (_loading) {
      return const Center(
        child: AppLoadingIndicator(semanticsLabel: '正在加载 SVG 预览'),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: QiaoyueStatusBanner(
            icon: QiaoyueIcons.error,
            title: _error!,
            tone: QiaoyuePillTone.warning,
            action: OutlinedButton(
              onPressed: () => unawaited(_load()),
              child: const Text('重试'),
            ),
          ),
        ),
      );
    }
    if (_showSource) {
      return FileCodeViewer(
        key: const ValueKey('svg-source-viewer'),
        code: _source,
        fileName: widget.attachment.name,
        language: 'html',
      );
    }
    if (_preferWebView && _webController != null) {
      return WebViewWidget(controller: _webController!);
    }

    return LayoutBuilder(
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
                padding: const EdgeInsets.all(AppSpacing.l),
                child: SvgPicture.string(
                  _source,
                  width: double.infinity,
                  height: double.infinity,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => QiaoyueStatusBanner(
                    icon: QiaoyueIcons.error,
                    title: 'SVG 矢量图无法直接解析',
                    message: '可切换查看源码，或使用其他应用打开。',
                    tone: QiaoyuePillTone.warning,
                    action: OutlinedButton(
                      onPressed: () => setState(() => _showSource = true),
                      child: const Text('查看源码'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  static String _hexColor(Color c) =>
      '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  static String _buildSvgWebHtml(String svgSource, QiaoyueColors qy) {
    final encodedSvg = jsonEncode(svgSource);
    return '''<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=5,user-scalable=yes"/>
<style>
  html, body {
    margin: 0;
    padding: 0;
    width: 100%;
    height: 100%;
    background: ${_hexColor(qy.bg)};
    display: flex;
    align-items: center;
    justify-content: center;
    overflow: auto;
  }
  #stage {
    padding: 16px;
    box-sizing: border-box;
    max-width: 100%;
    max-height: 100%;
    display: flex;
    align-items: center;
    justify-content: center;
  }
  #stage svg {
    max-width: 100%;
    max-height: 100%;
    height: auto;
    display: block;
  }
</style>
</head>
<body>
<div id="stage"></div>
<script>
  document.getElementById('stage').innerHTML = $encodedSvg;
</script>
</body>
</html>''';
  }
}
