import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/utils/external_web_link.dart';
import '../../core/utils/logger.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_media_preview_panel.dart';
import '../../core/widgets/app_menu_anchor.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/attachment.dart';
import 'external_file_opener.dart';
import 'file_code_viewer.dart';
import 'local_web_preview_server.dart';

/// 供测试或非 Android 宿主替换 HTML 预览视口渲染的构建器签名。
typedef HtmlFilePreviewViewportBuilder = Widget Function(
  BuildContext context,
  Uri? previewUri,
  bool desktopMode,
);

@visibleForTesting
HtmlFilePreviewViewportBuilder? debugHtmlFilePreviewViewportBuilder;

/// 应用内本地 HTML / XHTML 文件渲染与源码查看页面。
///
/// 职责边界：
/// - 输入：待预览的本地 [attachment] 与可选同源静态资源根目录 [baseDirectory]；
/// - 输出：默认以 WebView 实时渲染页面效果（经仅限本机回环的 [LocalWebPreviewServer] 加载，
///   支持同目录 CSS / JS / ES Module / 图片 / 多页跳转，同时保持 `file://` 与 `content://` 禁用），
///   并支持一键切换「预览 / 源码」、刷新、返回上一页、移动/桌面视口切换、复制源码与用其他应用打开；
/// - 副作用：打开期间在 `127.0.0.1` 绑定临时端口并运行 WebView，退出时立即停止脚本并关闭监听。
class HtmlFilePreviewPage extends StatefulWidget {
  const HtmlFilePreviewPage({
    required this.attachment,
    this.baseDirectory,
    super.key,
  });

  final Attachment attachment;
  final String? baseDirectory;

  @override
  State<HtmlFilePreviewPage> createState() => _HtmlFilePreviewPageState();
}

class _HtmlFilePreviewPageState extends State<HtmlFilePreviewPage> {
  static const int _maxSourceBytes = 1024 * 1024;
  static const String _desktopUserAgent =
      'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  final MenuController _moreMenu = MenuController();
  AnimationStatus _moreMenuStatus = AnimationStatus.dismissed;

  LocalWebPreviewServer? _server;
  WebViewController? _controller;
  BuildContext? _panelContext;

  bool _opening = false;
  bool _loading = true;
  int _progress = 0;
  bool _showSource = false;
  bool _wrapLines = true;
  bool _desktopMode = false;
  bool _canGoBack = false;
  bool _unsupportedPlatform = false;
  String? _pageTitle;
  String? _webError;

  String? _sourceText;
  bool _sourceTruncated = false;
  bool _loadingSource = false;
  String? _sourceError;

  bool _copied = false;
  Timer? _copyTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_openPreview());
  }

  @override
  void dispose() {
    _copyTimer?.cancel();
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      unawaited(_stopController(controller));
    }
    final server = _server;
    _server = null;
    if (server != null) {
      unawaited(server.close());
    }
    super.dispose();
  }

  Future<void> _openPreview() async {
    if (_opening) return;
    _opening = true;

    final previousController = _controller;
    final previousServer = _server;
    setState(() {
      _controller = null;
      _server = null;
      _loading = true;
      _progress = 0;
      _webError = null;
      _canGoBack = false;
      _unsupportedPlatform = false;
    });

    LocalWebPreviewServer? startedServer;
    WebViewController? createdController;

    try {
      if (previousController != null) await _stopController(previousController);
      if (previousServer != null) await previousServer.close();
      if (!mounted) return;

      final file = File(widget.attachment.localPath);
      if (!await file.exists()) {
        if (mounted) {
          setState(() {
            _loading = false;
            _webError = 'HTML 文件不存在，可能已被移动或删除';
          });
        }
        return;
      }

      try {
        startedServer = await LocalWebPreviewServer.start(
          entryFile: file,
          baseDirectory: widget.baseDirectory,
        );
      } catch (_) {
        AppLogger.warning('Local HTML preview server start failed.');
        startedServer = null;
      }

      if (!mounted) {
        await startedServer?.close();
        return;
      }

      if (debugHtmlFilePreviewViewportBuilder != null) {
        setState(() {
          _server = startedServer;
          _loading = false;
          _progress = 100;
        });
        return;
      }

      if (WebViewPlatform.instance == null) {
        setState(() {
          _server = startedServer;
          _loading = false;
          _unsupportedPlatform = true;
        });
        return;
      }

      final preview = WebViewController();
      createdController = preview;
      final platform = preview.platform;
      if (platform is AndroidWebViewController) {
        await platform.setAllowFileAccess(false);
        await platform.setAllowContentAccess(false);
        await platform.setGeolocationEnabled(false);
        await platform.setMediaPlaybackRequiresUserGesture(true);
        await platform.setUseWideViewPort(true);
        await platform.setGeolocationPermissionsPromptCallbacks(
          onShowPrompt: (_) async =>
              const GeolocationPermissionsResponse(allow: false, retain: false),
        );
      }
      await preview.enableZoom(true);
      await preview.setOnConsoleMessage((_) {});
      await preview.setBackgroundColor(Colors.white);
      await preview.setJavaScriptMode(JavaScriptMode.unrestricted);
      if (_desktopMode) {
        await preview.setUserAgent(_desktopUserAgent);
      }
      await preview.setNavigationDelegate(
        NavigationDelegate(
          onProgress: (value) {
            if (!mounted || _controller != preview) return;
            setState(() => _progress = value.clamp(0, 100));
          },
          onNavigationRequest: (request) =>
              _handleNavigationRequest(preview, startedServer, request),
          onPageFinished: (_) => unawaited(_handlePageFinished(preview)),
          onWebResourceError: (error) {
            if (!mounted ||
                _controller != preview ||
                error.isForMainFrame != true) {
              return;
            }
            setState(() {
              _webError = '页面加载失败，可重试或切换查看源码';
              _loading = false;
            });
          },
        ),
      );

      if (!mounted) return;
      setState(() {
        _server = startedServer;
        _controller = preview;
      });

      if (startedServer != null) {
        await preview.loadRequest(startedServer.initialUri);
      } else {
        final html = await _readBoundedText(file);
        if (!mounted || _controller != preview) return;
        await preview.loadHtmlString(html.text);
      }
    } catch (_) {
      AppLogger.warning('HTML file preview could not be opened.');
      if (mounted) {
        setState(() {
          _controller = null;
          _webError = '无法打开 HTML 预览，请检查系统 WebView 后重试';
          _loading = false;
        });
      }
    } finally {
      if (createdController != null &&
          (!mounted || _controller != createdController)) {
        await _stopController(createdController);
      }
      if (startedServer != null && (!mounted || _server != startedServer)) {
        await startedServer.close();
      }
      _opening = false;
    }
  }

  NavigationDecision _handleNavigationRequest(
    WebViewController preview,
    LocalWebPreviewServer? server,
    NavigationRequest request,
  ) {
    if (!mounted || _controller != preview) {
      return NavigationDecision.prevent;
    }
    final uri = Uri.tryParse(request.url);
    if (uri == null) return NavigationDecision.prevent;
    if (request.url == 'about:blank' ||
        uri.scheme == 'data' ||
        uri.scheme == 'blob') {
      return NavigationDecision.navigate;
    }
    if (server != null && server.isSameOrigin(uri)) {
      return NavigationDecision.navigate;
    }
    if (request.isMainFrame &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty) {
      final ctx = _panelContext;
      if (ctx != null && ctx.mounted) {
        ScaffoldMessenger.maybeOf(ctx)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            buildAppSnackBar(
              content: Text('外部链接：${uri.host}'),
              action: SnackBarAction(
                label: '在浏览器打开',
                onPressed: () =>
                    unawaited(openExternalWebLink(ctx, request.url)),
              ),
            ),
          );
      }
    }
    return NavigationDecision.prevent;
  }

  Future<void> _handlePageFinished(WebViewController preview) async {
    if (!mounted || _controller != preview) return;
    if (_desktopMode) {
      try {
        await preview.runJavaScript(
          '(function(){'
          'var m=document.querySelector(\'meta[name="viewport"]\');'
          'if(!m){m=document.createElement("meta");m.name="viewport";'
          'if(document.head)document.head.appendChild(m);}'
          'if(m)m.content="width=1024, initial-scale=0.4, maximum-scale=5, user-scalable=yes";'
          '})();',
        );
      } catch (_) {}
    }
    bool canGoBack = false;
    String? title;
    try {
      canGoBack = await preview.canGoBack();
      title = await preview.getTitle();
    } catch (_) {}
    if (!mounted || _controller != preview) return;
    final cleanTitle = title?.trim();
    setState(() {
      _loading = false;
      _progress = 100;
      _canGoBack = canGoBack;
      if (cleanTitle != null &&
          cleanTitle.isNotEmpty &&
          !cleanTitle.startsWith('http://127.0.0.1') &&
          cleanTitle != 'about:blank') {
        _pageTitle = cleanTitle;
      }
    });
  }

  Future<void> _stopController(WebViewController controller) async {
    try {
      await controller.setJavaScriptMode(JavaScriptMode.disabled);
      await controller.loadHtmlString('');
    } catch (_) {
      AppLogger.warning('HTML file preview cleanup failed.');
    }
  }

  Future<({String text, bool truncated})> _readBoundedText(File file) async {
    final length = await file.length();
    final readLen = length > _maxSourceBytes ? _maxSourceBytes : length;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in file.openRead(0, readLen)) {
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    var end = bytes.length;
    if (length > _maxSourceBytes) {
      while (end > 0 && (bytes[end - 1] & 0xc0) == 0x80) {
        end--;
      }
      if (end > 0 && (bytes[end - 1] & 0x80) != 0) {
        end--;
      }
    }
    return (
      text: utf8.decode(bytes.sublist(0, end), allowMalformed: true),
      truncated: length > _maxSourceBytes,
    );
  }

  Future<void> _ensureSourceLoaded() async {
    if (_sourceText != null || _loadingSource) return;
    setState(() {
      _loadingSource = true;
      _sourceError = null;
    });
    try {
      final result = await _readBoundedText(File(widget.attachment.localPath));
      if (!mounted) return;
      setState(() {
        _sourceText = result.text;
        _sourceTruncated = result.truncated;
        _loadingSource = false;
      });
    } on FileSystemException {
      if (mounted) {
        setState(() {
          _sourceError = '读取 HTML 源码失败';
          _loadingSource = false;
        });
      }
    }
  }

  void _toggleMode() {
    final nextShowSource = !_showSource;
    setState(() => _showSource = nextShowSource);
    if (nextShowSource) {
      unawaited(_ensureSourceLoaded());
    }
  }

  Future<void> _reload() async {
    if (_webError != null || _controller == null) {
      await _openPreview();
      return;
    }
    setState(() {
      _loading = true;
      _progress = 0;
    });
    try {
      await _controller!.reload();
    } catch (_) {
      await _openPreview();
    }
  }

  Future<void> _goBack() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      if (await controller.canGoBack()) {
        await controller.goBack();
        final stillCanBack = await controller.canGoBack();
        if (mounted) setState(() => _canGoBack = stillCanBack);
      }
    } catch (_) {}
  }

  Future<void> _toggleDesktopMode() async {
    final next = !_desktopMode;
    setState(() => _desktopMode = next);
    final controller = _controller;
    if (controller == null) return;
    try {
      await controller.setUserAgent(next ? _desktopUserAgent : null);
      if (mounted) {
        setState(() {
          _loading = true;
          _progress = 0;
        });
      }
      await controller.reload();
    } catch (_) {
      await _openPreview();
    }
  }

  Future<void> _copySource(BuildContext panelContext) async {
    await _ensureSourceLoaded();
    final source = _sourceText;
    if (source == null) {
      if (!panelContext.mounted) return;
      ScaffoldMessenger.maybeOf(panelContext)
        ?..hideCurrentSnackBar()
        ..showSnackBar(buildAppSnackBar(content: const Text('无法读取源码内容')));
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: source));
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

  String _subtitleLabel() {
    final size = formatPreviewFileSize(widget.attachment.size);
    if (_showSource) return 'HTML 源码 · $size';
    if (_pageTitle != null &&
        _pageTitle!.isNotEmpty &&
        _pageTitle != widget.attachment.name) {
      return '$_pageTitle · $size';
    }
    return 'HTML 预览 · $size';
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return PopScope<void>(
      canPop: _showSource || !_canGoBack,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_showSource && _canGoBack) {
          unawaited(_goBack());
        }
      },
      child: AppMediaPreviewPanel(
        title: widget.attachment.name,
        subtitle: _subtitleLabel(),
        actions: [
          if (!_showSource && _canGoBack)
            IconButton(
              key: const ValueKey('html-preview-back'),
              tooltip: '返回上一页',
              onPressed: () => unawaited(_goBack()),
              icon: QiaoyueIcon(
                QiaoyueIcons.chevronLeft,
                size: 18,
                color: qy.ink2,
              ),
            ),
          IconButton(
            key: const ValueKey('html-preview-toggle-mode'),
            tooltip: _showSource ? '查看预览效果' : '查看源码',
            onPressed: _toggleMode,
            icon: QiaoyueIcon(
              _showSource ? QiaoyueIcons.preview : QiaoyueIcons.code,
              size: 18,
              color: _showSource ? qy.accent : qy.ink2,
            ),
          ),
          if (_showSource)
            Builder(
              builder: (panelContext) => IconButton(
                key: const ValueKey('html-preview-copy'),
                tooltip: _copied ? '已复制源码' : '复制源码',
                onPressed: () => unawaited(_copySource(panelContext)),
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
              key: const ValueKey('html-preview-refresh'),
              tooltip: '刷新页面',
              onPressed: () => unawaited(_reload()),
              icon: QiaoyueIcon(QiaoyueIcons.refresh, size: 18, color: qy.ink2),
            ),
          Builder(builder: (panelContext) => _buildMoreMenu(panelContext, qy)),
        ],
        body: Builder(
          builder: (panelContext) {
            _panelContext = panelContext;
            if (_showSource) {
              return _buildSourceBody(qy);
            }
            return _buildPreviewBody(panelContext, qy);
          },
        ),
      ),
    );
  }

  Widget _buildMoreMenu(BuildContext panelContext, QiaoyueColors qy) {
    const menuWidth = 176.0;
    return AppMenuAnchor(
      controller: _moreMenu,
      onAnimationStatusChanged: (status) => _moreMenuStatus = status,
      alignmentOffset: const Offset(-menuWidth, AppSpacing.xs),
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(qy.surface),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        side: WidgetStatePropertyAll(BorderSide(color: qy.line)),
        alignment: AlignmentDirectional.bottomEnd,
        minimumSize: const WidgetStatePropertyAll(Size(menuWidth, 0)),
        maximumSize: const WidgetStatePropertyAll(
          Size(menuWidth, double.infinity),
        ),
      ),
      menuChildren: [
        if (!_showSource)
          AppMenuItemButton(
            key: const ValueKey('html-preview-toggle-desktop'),
            leadingIcon: QiaoyueIcon(
              _desktopMode ? QiaoyueIcons.phone : QiaoyueIcons.monitor,
              size: 16,
              color: qy.ink,
            ),
            onPressed: () => unawaited(_toggleDesktopMode()),
            child: Text(_desktopMode ? '切换移动视口' : '切换桌面视口'),
          )
        else
          AppMenuItemButton(
            key: const ValueKey('html-preview-toggle-wrap'),
            leadingIcon: QiaoyueIcon(
              _wrapLines ? QiaoyueIcons.noWrap : QiaoyueIcons.wrap,
              size: 16,
              color: qy.ink,
            ),
            onPressed: () => setState(() => _wrapLines = !_wrapLines),
            child: Text(_wrapLines ? '单行横滚' : '自动折行'),
          ),
        if (!_showSource)
          AppMenuItemButton(
            leadingIcon: QiaoyueIcon(
              QiaoyueIcons.copy,
              size: 16,
              color: qy.ink,
            ),
            onPressed: () => unawaited(_copySource(panelContext)),
            child: const Text('复制源码'),
          ),
        AppMenuItemButton(
          key: const ValueKey('html-preview-open-external'),
          leadingIcon: QiaoyueIcon(
            QiaoyueIcons.externalOpen,
            size: 16,
            color: qy.ink,
          ),
          onPressed: () => unawaited(
            openFileExternallyWithFeedback(panelContext, widget.attachment),
          ),
          child: const Text('用其他应用打开'),
        ),
      ],
      builder: (context, controller, _) => IconButton(
        key: const ValueKey('html-preview-more'),
        tooltip: '更多操作',
        onPressed: () {
          if (controller.isOpen && _moreMenuStatus.isForwardOrCompleted) {
            controller.close();
          } else {
            controller.open();
          }
        },
        icon: QiaoyueIcon(QiaoyueIcons.moreVertical, size: 18, color: qy.ink2),
      ),
    );
  }

  Widget _buildPreviewBody(BuildContext panelContext, QiaoyueColors qy) {
    final testViewport = debugHtmlFilePreviewViewportBuilder;
    if (testViewport != null) {
      return testViewport(panelContext, _server?.initialUri, _desktopMode);
    }

    if (_unsupportedPlatform) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: QiaoyueStatusBanner(
              icon: QiaoyueIcons.fileWeb,
              title: '当前平台暂不支持内置网页渲染',
              message: '可切换查看带语法高亮的 HTML 源码，或使用系统浏览器打开预览效果。',
              tone: QiaoyuePillTone.neutral,
              action: Wrap(
                spacing: AppSpacing.s,
                runSpacing: AppSpacing.s,
                children: [
                  OutlinedButton(
                    onPressed: _toggleMode,
                    child: const Text('查看源码'),
                  ),
                  OutlinedButton(
                    onPressed: () => unawaited(
                      openFileExternallyWithFeedback(
                        panelContext,
                        widget.attachment,
                      ),
                    ),
                    child: const Text('用其他应用打开'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (_webError != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: QiaoyueStatusBanner(
              icon: QiaoyueIcons.error,
              title: _webError!,
              tone: QiaoyuePillTone.warning,
              action: Wrap(
                spacing: AppSpacing.s,
                runSpacing: AppSpacing.s,
                children: [
                  OutlinedButton(
                    onPressed: _opening
                        ? null
                        : () => unawaited(_openPreview()),
                    child: const Text('重试'),
                  ),
                  OutlinedButton(
                    onPressed: _toggleMode,
                    child: const Text('查看源码'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return ColoredBox(
      color: Colors.white,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_controller case final controller?)
            WebViewWidget(controller: controller),
          if (_loading && _progress > 0 && _progress < 100)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: LinearProgressIndicator(
                value: _progress / 100,
                minHeight: 2,
                color: qy.accent,
                backgroundColor: qy.track,
              ),
            ),
          if (_loading && _progress < 25)
            const IgnorePointer(
              child: Center(
                child: AppLoadingIndicator(semanticsLabel: '正在加载 HTML 预览'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSourceBody(QiaoyueColors qy) {
    if (_loadingSource) {
      return const Center(child: AppLoadingIndicator(semanticsLabel: '正在读取源码'));
    }
    if (_sourceError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: QiaoyueStatusBanner(
            icon: QiaoyueIcons.error,
            title: _sourceError!,
            tone: QiaoyuePillTone.warning,
            action: OutlinedButton(
              onPressed: () {
                _sourceText = null;
                unawaited(_ensureSourceLoaded());
              },
              child: const Text('重试'),
            ),
          ),
        ),
      );
    }
    final code = _sourceText ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_sourceTruncated)
          Container(
            color: qy.track,
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.l,
              vertical: AppSpacing.s,
            ),
            child: Text(
              '文件超过 1 MiB，源码视图仅展示前 1 MiB 内容。',
              style: TextStyle(fontSize: 12, color: qy.ink2),
            ),
          ),
        Expanded(
          child: FileCodeViewer(
            key: const ValueKey('html-source-viewer'),
            code: code,
            fileName: widget.attachment.name,
            language: 'html',
            wrapLines: _wrapLines,
          ),
        ),
      ],
    );
  }
}
