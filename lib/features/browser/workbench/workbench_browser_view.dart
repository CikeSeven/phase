import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_menu_anchor.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../browser_tool.dart';
import 'workbench_action_line_card.dart';
import 'workbench_launcher_view.dart';
import 'workbench_models.dart';
import 'workbench_operation_overlay.dart';
import '../../../core/widgets/icons/icons.dart';

/// 供桌面端或测试覆盖原生 `AndroidView` 视口渲染的构建器签名。
typedef WorkbenchBrowserViewportBuilder = Widget Function(
  BuildContext context,
  String ownerId,
  WorkbenchTab tab,
);

/// 浏览器标签主视图（严格对齐设计稿 02 / 03 / 04 / 07）。
///
/// 结构自上而下：
/// - 56dp 浏览器顶栏：收起工作台 / 后退 / 前进 / 地址胶囊（锁图标 + 等宽网址 + 行内刷新/停止） / 更多菜单；
/// - 第三方网页内容视口（纯白底，不套巧月色）：挂载原生 Android WebView，叠加操作可视化层与悬浮操作线卡。
class WorkbenchBrowserView extends StatefulWidget {
  const WorkbenchBrowserView({
    required this.ownerId,
    required this.tab,
    required this.isActing,
    required this.isAwaitingUser,
    required this.lineCardCollapsed,
    required this.stepCount,
    required this.steps,
    required this.onCollapse,
    required this.onBack,
    required this.onForward,
    required this.onReloadOrStop,
    required this.onNavigateUrl,
    required this.onToggleDesktopMode,
    required this.onCloseTab,
    required this.onToggleLineCard,
    required this.onStopAgent,
    required this.onTakeOver,
    required this.onResumeAgent,
    this.onClearBrowserData,
    this.onOpenFiles,
    this.onOpenTerminal,
    this.onOpenVirtualDisplay,
    this.onOpenSideAsk,
    this.onNestedBackChanged,
    this.autoFocusAddressBar = false,
    this.activeCue,
    this.sessionStartedAt,
    this.pausedAt,
    this.awaitingPrompt,
    this.viewportBuilder,
    super.key,
  });

  final String ownerId;
  final WorkbenchTab tab;
  final bool isActing;
  final bool isAwaitingUser;
  final bool lineCardCollapsed;
  final int stepCount;
  final List<WorkbenchActionStep> steps;
  final WorkbenchOperationCue? activeCue;
  final DateTime? sessionStartedAt;
  final DateTime? pausedAt;
  final String? awaitingPrompt;
  final WorkbenchBrowserViewportBuilder? viewportBuilder;
  final VoidCallback onCollapse;
  final VoidCallback onBack;
  final VoidCallback onForward;
  final VoidCallback onReloadOrStop;
  final ValueChanged<String> onNavigateUrl;
  final VoidCallback onToggleDesktopMode;
  final VoidCallback onCloseTab;
  final VoidCallback onToggleLineCard;
  final VoidCallback onStopAgent;
  final VoidCallback onTakeOver;
  final VoidCallback onResumeAgent;
  final VoidCallback? onClearBrowserData;
  final VoidCallback? onOpenFiles;
  final VoidCallback? onOpenTerminal;
  final VoidCallback? onOpenVirtualDisplay;
  final VoidCallback? onOpenSideAsk;
  final ValueChanged<bool>? onNestedBackChanged;
  final bool autoFocusAddressBar;

  @override
  State<WorkbenchBrowserView> createState() => _WorkbenchBrowserViewState();
}

class _WorkbenchBrowserViewState extends State<WorkbenchBrowserView> {
  final MenuController _moreMenu = MenuController();
  final TextEditingController _urlController = TextEditingController();
  final FocusNode _urlFocus = FocusNode();
  bool _editingUrl = false;
  LocalHistoryEntry? _browserBackHistory;
  bool _reportedCanGoBack = false;

  @override
  void initState() {
    super.initState();
    _urlFocus.addListener(_onUrlFocusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncBrowserBackState();
    });
    if (widget.autoFocusAddressBar &&
        widget.tab.url.trim().isEmpty &&
        !widget.isActing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_editingUrl && widget.tab.url.trim().isEmpty) {
          _beginEditUrl();
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant WorkbenchBrowserView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tab.id != widget.tab.id || widget.isActing) {
      if (_editingUrl) {
        _editingUrl = false;
        _urlFocus.unfocus();
      }
    }
    if (oldWidget.tab.canGoBack != widget.tab.canGoBack ||
        oldWidget.isActing != widget.isActing ||
        oldWidget.tab.id != widget.tab.id) {
      _syncBrowserBackState();
    }
    if (!oldWidget.autoFocusAddressBar &&
        widget.autoFocusAddressBar &&
        widget.tab.url.trim().isEmpty &&
        !widget.isActing &&
        !_editingUrl) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_editingUrl && widget.tab.url.trim().isEmpty) {
          _beginEditUrl();
        }
      });
    }
  }

  void _syncBrowserBackState() {
    final canNestedBack = widget.tab.canGoBack && !widget.isActing;
    if (canNestedBack && _browserBackHistory == null) {
      final route = ModalRoute.of(context);
      if (route != null) {
        late final LocalHistoryEntry entry;
        entry = LocalHistoryEntry(
          impliesAppBarDismissal: false,
          onRemove: () {
            if (_browserBackHistory == entry) {
              _browserBackHistory = null;
              if (mounted && widget.tab.canGoBack && !widget.isActing) {
                widget.onBack();
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _syncBrowserBackState();
                });
              }
            }
          },
        );
        _browserBackHistory = entry;
        route.addLocalHistoryEntry(entry);
      }
    } else if (!canNestedBack && _browserBackHistory != null) {
      final entry = _browserBackHistory;
      _browserBackHistory = null;
      entry?.remove();
    }
    if (_reportedCanGoBack != canNestedBack) {
      _reportedCanGoBack = canNestedBack;
      widget.onNestedBackChanged?.call(canNestedBack);
    }
  }

  @override
  void dispose() {
    final entry = _browserBackHistory;
    _browserBackHistory = null;
    entry?.remove();
    if (_reportedCanGoBack) {
      _reportedCanGoBack = false;
      widget.onNestedBackChanged?.call(false);
    }
    _urlFocus.removeListener(_onUrlFocusChanged);
    _urlFocus.dispose();
    _urlController.dispose();
    super.dispose();
  }

  void _onUrlFocusChanged() {
    if (!_urlFocus.hasFocus && _editingUrl && mounted) {
      setState(() => _editingUrl = false);
    }
  }

  void _beginEditUrl() {
    if (widget.isActing) return;
    _urlController.text = widget.tab.url;
    _urlController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _urlController.text.length,
    );
    setState(() => _editingUrl = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _urlFocus.requestFocus();
    });
  }

  void _submitUrl(String raw) {
    final trimmed = raw.trim();
    setState(() => _editingUrl = false);
    _urlFocus.unfocus();
    if (trimmed.isEmpty) return;
    widget.onNavigateUrl(trimmed);
  }

  Future<void> _copyUrl() async {
    final clean = sanitizeBrowserUrlForDisplay(widget.tab.url);
    final text = clean.isNotEmpty ? clean : widget.tab.url.trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(buildAppSnackBar(content: const Text('已复制网址')));
  }

  Future<void> _openInSystemBrowser() async {
    final uri = Uri.tryParse(widget.tab.url.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final tab = widget.tab;
    final showLineCard = widget.isActing || widget.isAwaitingUser;
    final cue = widget.activeCue;
    final showCue =
        cue != null &&
        !widget.isAwaitingUser &&
        (cue.tabId.isEmpty ||
            cue.tabId == tab.id ||
            cue.tabId == tab.nativeTabId);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildTopBar(context, qy),
        Expanded(
          child: Container(
            // 第三方网页内容区始终白底，顶部仅 1dp 巧月分隔线（对齐设计稿 02 / 07）。
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: qy.line)),
            ),
            clipBehavior: Clip.hardEdge,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 相月操作期间阻止误触网页；点击「接管操作」后立刻放开直接触控。
                IgnorePointer(
                  ignoring: widget.isActing && !widget.isAwaitingUser,
                  child: _buildViewport(context, tab),
                ),
                if (tab.url.trim().isEmpty && !tab.loading && !tab.hasError)
                  WorkbenchLauncherBody(
                    browserSubtitle: '点此或上方地址栏输入网址访问',
                    onOpenBrowser: _beginEditUrl,
                    onOpenFiles: widget.onOpenFiles ?? () {},
                    onOpenTerminal: widget.onOpenTerminal ?? () {},
                    onOpenVirtualDisplay: widget.onOpenVirtualDisplay,
                    onOpenSideAsk: widget.onOpenSideAsk ?? () {},
                  ),
                if (tab.hasError)
                  _BrowserErrorOverlay(
                    message: tab.errorMessage!,
                    onRetry: widget.onReloadOrStop,
                  ),
                if (showCue)
                  Positioned.fill(child: WorkbenchOperationOverlay(cue: cue)),
                if (showLineCard)
                  Positioned(
                    left: 12,
                    right: 12,
                    bottom: 12,
                    child: WorkbenchActionLineCard(
                      isAwaitingUser: widget.isAwaitingUser,
                      collapsed: widget.lineCardCollapsed,
                      stepCount: widget.stepCount,
                      steps: widget.steps,
                      sessionStartedAt: widget.sessionStartedAt,
                      pausedAt: widget.pausedAt,
                      awaitingPrompt: widget.awaitingPrompt,
                      onToggleCollapsed: widget.onToggleLineCard,
                      onStop: widget.onStopAgent,
                      onTakeOver: widget.onTakeOver,
                      onResume: widget.onResumeAgent,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildViewport(BuildContext context, WorkbenchTab tab) {
    final builder = widget.viewportBuilder;
    if (builder != null) {
      return builder(context, widget.ownerId, tab);
    }
    if (defaultTargetPlatform == TargetPlatform.android &&
        tab.nativeTabId != null) {
      return AndroidView(
        key: ValueKey('browser-pv-${widget.ownerId}-${tab.nativeTabId}'),
        viewType: 'phase/browser_view',
        creationParams: <String, Object>{
          'ownerId': widget.ownerId,
          'tabId': tab.nativeTabId!,
        },
        creationParamsCodec: const StandardMessageCodec(),
      );
    }
    return const SizedBox.expand(child: ColoredBox(color: Colors.white));
  }

  Widget _buildTopBar(BuildContext context, QiaoyueColors qy) {
    final tab = widget.tab;
    final canBack = tab.canGoBack && !widget.isActing;
    final canForward = tab.canGoForward && !widget.isActing;
    final canReload = !widget.isActing && tab.url.trim().isNotEmpty;
    final isHttps = tab.url.trim().toLowerCase().startsWith('https://');
    final displayUrl = compactBrowserUrlForDisplay(tab.url);

    return SizedBox(
      height: 56,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          children: [
            _TopBarActionButton(
              key: const ValueKey('workbench-collapse-button'),
              width: 40,
              tooltip: '收起工作台',
              icon: QiaoyueIcons.workbenchClose,
              color: qy.ink,
              onPressed: widget.onCollapse,
            ),
            const SizedBox(width: 2),
            _TopBarActionButton(
              key: const ValueKey('workbench-browser-back'),
              width: 36,
              tooltip: '后退',
              icon: QiaoyueIcons.chevronLeft,
              color: canBack ? qy.ink : qy.disFg,
              onPressed: canBack ? widget.onBack : null,
            ),
            const SizedBox(width: 2),
            _TopBarActionButton(
              key: const ValueKey('workbench-browser-forward'),
              width: 36,
              tooltip: '前进',
              icon: QiaoyueIcons.chevronRight,
              color: canForward ? qy.ink : qy.disFg,
              onPressed: canForward ? widget.onForward : null,
            ),
            const SizedBox(width: 2),
            Expanded(
              // 与设置页搜索框（QiaoyueSearchBar）保持同一胶囊结构：
              // track 底、圆角 12、内置无框 TextField 且不关闭联想避免 Android 弹出密码键盘。
              child: Container(
                height: 44,
                padding: const EdgeInsets.only(left: 12, right: 6),
                decoration: BoxDecoration(
                  color: qy.track,
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: Alignment.center,
                child: Row(
                  children: [
                    QiaoyueIcon(
                      isHttps ? QiaoyueIcons.lock : QiaoyueIcons.globe,
                      size: 16,
                      color: qy.ink2,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _editingUrl
                          ? TextField(
                              key: const ValueKey(
                                'workbench-address-text-field',
                              ),
                              controller: _urlController,
                              focusNode: _urlFocus,
                              textInputAction: TextInputAction.go,
                              onChanged: (_) => setState(() {}),
                              onSubmitted: _submitUrl,
                              style: TextStyle(fontSize: 14, color: qy.ink),
                              decoration: InputDecoration(
                                isDense: true,
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                disabledBorder: InputBorder.none,
                                errorBorder: InputBorder.none,
                                focusedErrorBorder: InputBorder.none,
                                contentPadding: EdgeInsets.zero,
                                hintText: '输入网址',
                                hintStyle: TextStyle(
                                  fontSize: 14,
                                  color: qy.ink2,
                                ),
                              ),
                            )
                          : GestureDetector(
                              key: const ValueKey('workbench-address-pill'),
                              behavior: HitTestBehavior.opaque,
                              onTap: widget.isActing ? null : _beginEditUrl,
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  displayUrl.isNotEmpty ? displayUrl : '输入网址',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: displayUrl.isNotEmpty
                                      ? QiaoyueTypography.mono(
                                          fontSize: 12.5,
                                          height: 18,
                                          color: qy.ink3,
                                        )
                                      : TextStyle(fontSize: 14, color: qy.ink2),
                                ),
                              ),
                            ),
                    ),
                    if (_editingUrl) ...[
                      if (_urlController.text.isNotEmpty)
                        Semantics(
                          button: true,
                          label: '清除网址',
                          child: Tooltip(
                            message: '清除网址',
                            child: GestureDetector(
                              key: const ValueKey('workbench-address-clear'),
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                _urlController.clear();
                                setState(() {});
                              },
                              child: SizedBox(
                                width: 30,
                                height: 30,
                                child: Center(
                                  child: QiaoyueIcon(
                                    QiaoyueIcons.close,
                                    size: 16,
                                    color: qy.ink2,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ] else
                      Semantics(
                        button: true,
                        enabled: canReload,
                        label: tab.loading ? '停止加载' : '刷新',
                        child: Tooltip(
                          message: tab.loading ? '停止加载' : '刷新',
                          child: GestureDetector(
                            key: const ValueKey('workbench-browser-reload'),
                            behavior: HitTestBehavior.opaque,
                            onTap: canReload ? widget.onReloadOrStop : null,
                            child: SizedBox(
                              width: 30,
                              height: 30,
                              child: Center(
                                child: QiaoyueIcon(
                                  tab.loading
                                      ? QiaoyueIcons.close
                                      : QiaoyueIcons.refresh,
                                  size: 16,
                                  color: canReload ? qy.ink : qy.disFg,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 2),
            _buildMoreMenuButton(qy, canReload),
          ],
        ),
      ),
    );
  }

  Widget _buildMoreMenuButton(QiaoyueColors qy, bool canReload) {
    const menuWidth = 176.0;
    final hasUrl = widget.tab.url.trim().isNotEmpty;
    final itemStyle = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(menuWidth - 12, 44)),
      maximumSize: const WidgetStatePropertyAll(Size(menuWidth - 12, 44)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 12),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      foregroundColor: WidgetStatePropertyAll(qy.ink),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 14, height: 21 / 14),
      ),
    );

    return AppMenuAnchor(
      controller: _moreMenu,
      alignmentOffset: const Offset(-menuWidth, 4),
      style: MenuStyle(
        alignment: AlignmentDirectional.bottomEnd,
        backgroundColor: WidgetStatePropertyAll(qy.surface),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shadowColor: WidgetStatePropertyAll(qy.shadow),
        elevation: const WidgetStatePropertyAll(6),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
        minimumSize: const WidgetStatePropertyAll(Size(menuWidth, 0)),
        maximumSize: const WidgetStatePropertyAll(Size(menuWidth, 320)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: qy.line),
          ),
        ),
      ),
      menuChildren: [
        AppMenuItemButton(
          style: itemStyle,
          leadingIcon: QiaoyueIcon(QiaoyueIcons.copy, size: 16, color: qy.ink2),
          onPressed: hasUrl ? () => unawaited(_copyUrl()) : null,
          child: const Text('复制网址'),
        ),
        AppMenuItemButton(
          style: itemStyle,
          leadingIcon: QiaoyueIcon(
            QiaoyueIcons.refresh,
            size: 16,
            color: qy.ink2,
          ),
          onPressed: canReload ? widget.onReloadOrStop : null,
          child: const Text('刷新页面'),
        ),
        AppMenuItemButton(
          style: itemStyle,
          leadingIcon: QiaoyueIcon(
            widget.tab.desktopMode ? QiaoyueIcons.phone : QiaoyueIcons.monitor,
            size: 16,
            color: qy.ink2,
          ),
          onPressed: widget.isActing ? null : widget.onToggleDesktopMode,
          child: Text(widget.tab.desktopMode ? '移动版网页' : '桌面版网页'),
        ),
        AppMenuItemButton(
          style: itemStyle,
          leadingIcon: QiaoyueIcon(
            QiaoyueIcons.externalOpen,
            size: 16,
            color: qy.ink2,
          ),
          onPressed: hasUrl ? () => unawaited(_openInSystemBrowser()) : null,
          child: const Text('在系统浏览器打开'),
        ),
        if (widget.onClearBrowserData != null)
          AppMenuItemButton(
            key: const ValueKey('workbench-browser-clear-data'),
            style: itemStyle,
            leadingIcon: QiaoyueIcon(
              QiaoyueIcons.eraser,
              size: 16,
              color: qy.ink2,
            ),
            onPressed: widget.isActing ? null : widget.onClearBrowserData,
            child: const Text('清理浏览数据'),
          ),
        AppMenuItemButton(
          style: itemStyle,
          leadingIcon: QiaoyueIcon(
            QiaoyueIcons.close,
            size: 16,
            color: qy.ink2,
          ),
          onPressed: widget.onCloseTab,
          child: const Text('关闭标签'),
        ),
      ],
      builder: (context, controller, _) => _TopBarActionButton(
        key: const ValueKey('workbench-browser-more'),
        width: 40,
        tooltip: '更多',
        icon: QiaoyueIcons.more,
        color: qy.ink,
        onPressed: () {
          if (controller.isOpen) {
            controller.close();
          } else {
            controller.open();
          }
        },
      ),
    );
  }
}

class _TopBarActionButton extends StatelessWidget {
  const _TopBarActionButton({
    required this.width,
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onPressed,
    super.key,
  });

  final double width;
  final String tooltip;
  final QiaoyueIconData icon;
  final Color color;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onPressed,
          child: SizedBox(
            width: width,
            height: 44,
            child: Center(child: QiaoyueIcon(icon, size: 20, color: color)),
          ),
        ),
      ),
    );
  }
}

class _BrowserErrorOverlay extends StatelessWidget {
  const _BrowserErrorOverlay({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      color: qy.bg,
      alignment: Alignment.topLeft,
      padding: const EdgeInsets.fromLTRB(32, 72, 32, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          QiaoyueIcon(QiaoyueIcons.error, size: 28, color: qy.err),
          const SizedBox(height: 16),
          Text(
            '无法打开此网页',
            style: QiaoyueTypography.serif(
              fontSize: 20,
              height: 28,
              fontWeight: FontWeight.w600,
              color: qy.ink,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            style: TextStyle(fontSize: 14, height: 22 / 14, color: qy.ink2),
          ),
          const SizedBox(height: 20),
          SizedBox(
            height: 40,
            child: OutlinedButton(
              onPressed: onRetry,
              style: OutlinedButton.styleFrom(
                foregroundColor: qy.ink,
                side: BorderSide(color: qy.outline),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                textStyle: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: const Text('重新加载'),
            ),
          ),
        ],
      ),
    );
  }
}
