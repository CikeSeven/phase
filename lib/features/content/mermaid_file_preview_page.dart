import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import '../chat/rendering/mermaid_asset_loader.dart';
import '../chat/rendering/mermaid_render_engine.dart';
import '../chat/rendering/renderers/mermaid_fullscreen_viewer.dart';
import '../chat/rendering/sandbox_webview_pool.dart';
import 'external_file_opener.dart';
import 'file_code_viewer.dart';
import 'gallery_image_saver.dart';

/// 应用内本地 Mermaid 图表文件（`.mmd` / `.mermaid`）离线渲染与源码查看页面。
///
/// 职责边界：
/// - 输入：本地 Mermaid 图表 [attachment]；
/// - 输出：复用全局离线 [MermaidRenderEngine] 渲染高清图像并在 `InteractiveViewer` 中缩放查看
///   （含 `<foreignObject>` 时回落至锁定沙箱 WebView），支持保存 PNG 到相册、切换源码与复制。
class MermaidFilePreviewPage extends StatefulWidget {
  const MermaidFilePreviewPage({required this.attachment, super.key});

  final Attachment attachment;

  @override
  State<MermaidFilePreviewPage> createState() => _MermaidFilePreviewPageState();
}

class _MermaidFilePreviewPageState extends State<MermaidFilePreviewPage> {
  final TransformationController _transform = TransformationController();
  Size _viewportSize = Size.zero;
  Offset? _doubleTapLocal;

  bool _readingFile = true;
  bool _rendering = false;
  bool _showSource = false;
  String _source = '';
  String? _fileError;
  String? _renderError;
  MermaidRenderResult? _rendered;
  Brightness? _renderedBrightness;

  WebViewController? _webFallbackController;
  bool _webReady = false;
  bool _loadingWeb = false;

  bool _copied = false;
  Timer? _copyTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_loadFile());
  }

  @override
  void dispose() {
    _copyTimer?.cancel();
    _transform.dispose();
    final ctrl = _webFallbackController;
    _webFallbackController = null;
    if (ctrl != null) {
      SandboxWebViewPool.disposeModalController(ctrl);
    }
    super.dispose();
  }

  Future<void> _loadFile() async {
    setState(() {
      _readingFile = true;
      _fileError = null;
      _renderError = null;
      _rendered = null;
      _renderedBrightness = null;
    });
    try {
      final content = await File(widget.attachment.localPath).readAsString();
      if (!mounted) return;
      setState(() {
        _source = content;
        _readingFile = false;
      });
    } on FileSystemException {
      if (mounted) {
        setState(() {
          _fileError = '读取 Mermaid 文件失败';
          _readingFile = false;
        });
      }
    } on FormatException {
      if (mounted) {
        setState(() {
          _fileError = 'Mermaid 文件编码无效';
          _readingFile = false;
        });
      }
    }
  }

  void _scheduleRenderIfNeeded(QiaoyueColors qy, Brightness brightness) {
    if (_readingFile || _fileError != null || _showSource) return;
    if (_source.trim().isEmpty) return;

    final cached = MermaidRenderEngine.getCached(_source, brightness);
    if (cached != null) {
      if (!identical(_rendered, cached) || _renderedBrightness != brightness) {
        _rendered = cached;
        _renderedBrightness = brightness;
        _renderError = null;
        _rendering = false;
        if (!cached.hasImage &&
            cached.rawSvg != null &&
            SandboxWebViewPool.isSupportedPlatform) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(_ensureWebFallback(qy, brightness));
          });
        }
      }
      return;
    }

    if (!MermaidRenderEngine.isAvailable) return;
    if (_rendering && _renderedBrightness == brightness) return;
    if (_renderError != null && _renderedBrightness == brightness) return;

    _rendering = true;
    _renderedBrightness = brightness;
    _renderError = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_runRender(qy, brightness));
    });
  }

  Future<void> _runRender(QiaoyueColors qy, Brightness brightness) async {
    try {
      final result = await MermaidRenderEngine.render(
        source: _source,
        qy: qy,
        brightness: brightness,
      );
      if (!mounted || _renderedBrightness != brightness) return;
      setState(() {
        _rendered = result;
        _rendering = false;
        _renderError = null;
      });
      if (!result.hasImage &&
          result.rawSvg != null &&
          SandboxWebViewPool.isSupportedPlatform) {
        await _ensureWebFallback(qy, brightness);
      }
    } catch (e) {
      if (!mounted || _renderedBrightness != brightness) return;
      setState(() {
        _rendering = false;
        _renderError = e is FormatException ? e.message : '离线 Mermaid 渲染失败';
      });
    }
  }

  Future<void> _ensureWebFallback(
    QiaoyueColors qy,
    Brightness brightness,
  ) async {
    if (_loadingWeb || !SandboxWebViewPool.isSupportedPlatform) return;
    _loadingWeb = true;
    try {
      final rawSvg = _rendered?.rawSvg;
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
              setState(() => _webReady = true);
            } else if (msg.message.startsWith('error:')) {
              setState(() {
                _webReady = true;
                _renderError = msg.message.substring(6);
              });
            }
          },
        );
      }
      final html = buildMermaidFullscreenHtml(
        preRenderedSvg: hasSvg ? rawSvg : null,
        mermaidScript: script,
        source: _source,
        qy: qy,
        dark: brightness == Brightness.dark,
      );
      await ctrl.loadHtmlString(html, baseUrl: 'https://phase.local/');
      if (!mounted) return;
      setState(() => _webFallbackController = ctrl);
    } catch (_) {
      if (mounted) {
        setState(() {
          _webReady = true;
          _renderError = '离线 Mermaid 资源加载失败';
        });
      }
    } finally {
      _loadingWeb = false;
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

  Future<bool> _saveToGallery(BuildContext panelContext, QiaoyueColors qy) {
    final stem = p.basenameWithoutExtension(widget.attachment.name);
    final fileName = '${stem.isEmpty ? 'mermaid' : stem}.png';
    return saveImageToGalleryWithFeedback(
      panelContext,
      save: () async {
        Uint8List? bytes = _rendered?.pngBytes;
        if ((bytes == null || bytes.isEmpty) &&
            _rendered?.rawSvg != null &&
            _rendered!.rawSvg!.isNotEmpty) {
          bytes = await rasterizeSvgToPng(
            _rendered!.rawSvg!,
            backgroundColor: qy.bg,
          );
        }
        if (bytes == null || bytes.isEmpty) {
          return const GalleryImageSaveOutcome(
            status: GalleryImageSaveStatus.failed,
            message: '当前图表尚未生成可保存的图像',
          );
        }
        return saveBytesToGallery(bytes: bytes, fileName: fileName);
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

    _scheduleRenderIfNeeded(qy, brightness);

    final canSave =
        !_readingFile &&
        _fileError == null &&
        _rendered != null &&
        (_rendered!.hasImage || (_rendered!.rawSvg?.isNotEmpty ?? false));

    return AppMediaPreviewPanel(
      title: widget.attachment.name,
      subtitle: _showSource ? 'Mermaid 源码 · $size' : 'Mermaid 图表 · $size',
      onSaveImage: canSave
          ? (panelContext) => _saveToGallery(panelContext, qy)
          : null,
      actions: [
        IconButton(
          key: const ValueKey('mermaid-preview-toggle-mode'),
          tooltip: _showSource ? '查看图表' : '查看源码',
          onPressed: _readingFile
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
              key: const ValueKey('mermaid-preview-copy'),
              tooltip: _copied ? '已复制源码' : '复制源码',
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
        else
          IconButton(
            tooltip: '重置视图',
            onPressed: _resetView,
            icon: QiaoyueIcon(QiaoyueIcons.resetView, size: 18, color: qy.ink2),
          ),
        Builder(
          builder: (panelContext) => IconButton(
            key: const ValueKey('mermaid-preview-open-external'),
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
    if (_readingFile) {
      return const Center(
        child: AppLoadingIndicator(semanticsLabel: '正在读取 Mermaid 文件'),
      );
    }
    if (_fileError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: QiaoyueStatusBanner(
            icon: QiaoyueIcons.error,
            title: _fileError!,
            tone: QiaoyuePillTone.warning,
            action: OutlinedButton(
              onPressed: () => unawaited(_loadFile()),
              child: const Text('重试'),
            ),
          ),
        ),
      );
    }
    if (_showSource) {
      return FileCodeViewer(
        key: const ValueKey('mermaid-source-viewer'),
        code: _source,
        fileName: widget.attachment.name,
      );
    }
    if (_source.trim().isEmpty) {
      return Center(
        child: Text('（空白图表）', style: TextStyle(fontSize: 14, color: qy.ink2)),
      );
    }
    if (_renderError != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.l,
              AppSpacing.m,
              AppSpacing.l,
              0,
            ),
            child: QiaoyueStatusBanner(
              icon: QiaoyueIcons.error,
              title: 'Mermaid 图表渲染失败',
              message: _renderError,
              tone: QiaoyuePillTone.warning,
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          Expanded(
            child: FileCodeViewer(
              code: _source,
              fileName: widget.attachment.name,
            ),
          ),
        ],
      );
    }

    final pngBytes = _rendered?.pngBytes;
    if (pngBytes != null && pngBytes.isNotEmpty) {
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
      );
    }

    if (_webFallbackController != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          WebViewWidget(controller: _webFallbackController!),
          if (!_webReady)
            const Center(
              child: AppLoadingIndicator(semanticsLabel: '正在渲染 Mermaid 图表'),
            ),
        ],
      );
    }

    if (_rendering) {
      return const Center(
        child: AppLoadingIndicator(semanticsLabel: '正在渲染 Mermaid 图表'),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.l,
            AppSpacing.m,
            AppSpacing.l,
            0,
          ),
          child: QiaoyueStatusBanner(
            icon: QiaoyueIcons.diagram,
            title: '当前平台暂不支持离线 Mermaid 渲染',
            message: '已自动展示图表源码。',
            tone: QiaoyuePillTone.neutral,
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        Expanded(
          child: FileCodeViewer(
            code: _source,
            fileName: widget.attachment.name,
          ),
        ),
      ],
    );
  }
}
