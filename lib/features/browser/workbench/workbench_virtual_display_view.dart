import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../execution/execution_api.g.dart';
import '../../execution/execution_setup_controller.dart';
import '../../execution/virtual_display_api.g.dart';
import '../../execution/virtual_display_preview_controller.dart';
import 'workbench_operation_overlay.dart';
import 'workbench_placeholder_tabs.dart';
import 'workbench_virtual_display_app_picker.dart';
import '../../../core/widgets/icons/icons.dart';

/// 供测试或非 Android 平台覆盖原生零拷贝 `Texture` 视口的构建器。
typedef WorkbenchVirtualDisplayViewportBuilder = Widget Function(
  BuildContext context,
  VirtualDisplayPreviewSnapshot snapshot,
);

/// 侧栏工作台「虚拟屏」标签主视图：
/// - 职责边界：
///   - 输入：会话 [ownerId]、外层抽屉可见性通知 [visibleListenable]、以及可选 [viewportBuilder]；
///   - 输出：56dp 巧月顶栏 + 零拷贝 `Texture` 实时预览区（含触控映射与相月操作叠加层）+ 悬浮窗一键切换；
///   - 副作用：仅在面板可见且挂载时激活原生零拷贝纹理，收起抽屉、切换标签或离场时立刻挂起停帧零能耗。
class WorkbenchVirtualDisplayView extends ConsumerStatefulWidget {
  const WorkbenchVirtualDisplayView({
    required this.ownerId,
    required this.onCollapse,
    this.visibleListenable,
    this.viewportBuilder,
    this.appsLoader,
    super.key,
  });

  final String ownerId;
  final VoidCallback onCollapse;
  final ValueListenable<bool>? visibleListenable;
  final WorkbenchVirtualDisplayViewportBuilder? viewportBuilder;
  final Future<List<InstalledApplication>> Function()? appsLoader;

  @override
  ConsumerState<WorkbenchVirtualDisplayView> createState() =>
      _WorkbenchVirtualDisplayViewState();
}

class _WorkbenchVirtualDisplayViewState
    extends ConsumerState<WorkbenchVirtualDisplayView> {
  VirtualDisplayPreviewController? _controller;
  bool _lastDark = false;
  bool _hasSyncedOnce = false;

  bool get _effectivelyVisible => widget.visibleListenable?.value ?? true;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(virtualDisplayPreviewControllerProvider.notifier);
    widget.visibleListenable?.addListener(_onVisibilityChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncNativeVisibility();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (_hasSyncedOnce && _lastDark != isDark) {
      _lastDark = isDark;
      _controller?.syncTheme(darkTheme: isDark);
    } else {
      _lastDark = isDark;
    }
  }

  @override
  void didUpdateWidget(covariant WorkbenchVirtualDisplayView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.visibleListenable, widget.visibleListenable)) {
      oldWidget.visibleListenable?.removeListener(_onVisibilityChanged);
      widget.visibleListenable?.addListener(_onVisibilityChanged);
      _syncNativeVisibility();
    }
  }

  @override
  void dispose() {
    widget.visibleListenable?.removeListener(_onVisibilityChanged);
    // 离开虚拟屏标签时立刻通知原生停止向工作台纹理推流，做到零 GPU 合成耗电。
    final ctrl = _controller;
    if (ctrl != null) {
      unawaited(ctrl.setWorkbenchVisible(visible: false, darkTheme: _lastDark));
    }
    super.dispose();
  }

  void _onVisibilityChanged() {
    if (!mounted) return;
    _syncNativeVisibility();
  }

  void _syncNativeVisibility() {
    _hasSyncedOnce = true;
    final dark = Theme.of(context).brightness == Brightness.dark;
    _lastDark = dark;
    unawaited(
      ref
          .read(virtualDisplayPreviewControllerProvider.notifier)
          .setWorkbenchVisible(visible: _effectivelyVisible, darkTheme: dark),
    );
  }

  Future<void> _handleEnterFloating() async {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final reply = await ref
        .read(virtualDisplayPreviewControllerProvider.notifier)
        .enterFloating(darkTheme: dark);
    if (!mounted) return;
    if (reply.ok) {
      // 无缝切入悬浮虚拟屏窗口后自动收起侧栏工作台，方便用户边聊边看或切往其他应用。
      widget.onCollapse();
      return;
    }
    if (reply.errorCode == 'overlayPermissionRequired') {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(reply.message ?? '需要悬浮窗权限才能转为悬浮虚拟屏窗口'),
            action: SnackBarAction(
              label: '去授权',
              onPressed: () => unawaited(
                ref
                    .read(executionSetupApiProvider)
                    .openPermissionSettings(PermissionScreen.overlay),
              ),
            ),
          ),
        );
      return;
    }
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        buildAppSnackBar(content: Text(reply.message ?? '无法打开悬浮虚拟屏窗口')),
      );
  }

  Future<void> _handleReturnFromFloating() async {
    await ref
        .read(virtualDisplayPreviewControllerProvider.notifier)
        .exitFloating(returnToWorkbench: true);
  }

  Future<void> _handleDismissFloating() async {
    await ref
        .read(virtualDisplayPreviewControllerProvider.notifier)
        .exitFloating(returnToWorkbench: false);
  }

  Future<void> _handlePickAndLaunchApp(String? currentPkg) async {
    final selected = await showVirtualDisplayAppPickerSheet(
      context,
      currentPackageName: currentPkg,
    );
    if (selected == null || !mounted) return;
    await _launchPackage(selected.packageName);
  }

  Future<void> _launchPackage(String packageName) async {
    final reply = await ref
        .read(virtualDisplayPreviewControllerProvider.notifier)
        .launchApp(ownerId: widget.ownerId, packageName: packageName);
    if (!mounted || reply.ok) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        buildAppSnackBar(content: Text(reply.message ?? '启动虚拟屏应用失败')),
      );
  }

  Future<void> _handleCloseInteractive() async {
    final reply = await ref
        .read(virtualDisplayPreviewControllerProvider.notifier)
        .closeInteractive(ownerId: widget.ownerId);
    if (!mounted || reply.ok) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        buildAppSnackBar(content: Text(reply.message ?? '关闭虚拟屏失败')),
      );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final snap = ref.watch(virtualDisplayPreviewControllerProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildTopBar(context, qy, snap),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: qy.bg,
              border: Border(top: BorderSide(color: qy.line)),
            ),
            child: _buildBody(context, qy, snap),
          ),
        ),
      ],
    );
  }

  Widget _buildTopBar(
    BuildContext context,
    QiaoyueColors qy,
    VirtualDisplayPreviewSnapshot snap,
  ) {
    final statusColor = !snap.active
        ? qy.outline
        : (snap.agentControlled ? qy.accent : qy.ready);
    final subtitle = snap.active
        ? '${snap.backendLabel} · ${snap.width}×${snap.height}'
        : (snap.available ? '${snap.backendLabel} · 就绪' : '未启用特权通道');

    return SizedBox(
      height: 56,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          children: [
            WorkbenchCollapseIconButton(onPressed: widget.onCollapse),
            const SizedBox(width: 4),
            ExcludeSemantics(
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: statusColor,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    snap.active ? snap.displayTitle : '虚拟屏',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.serif(
                      fontSize: 17,
                      height: 22,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 15,
                      color: qy.ink2,
                    ),
                  ),
                ],
              ),
            ),
            if (snap.active && !snap.agentControlled)
              _TopIconAction(
                key: const ValueKey('vdisp-switch-app-button'),
                tooltip: '切换应用',
                icon: QiaoyueIcons.listApps,
                color: qy.ink,
                onPressed: snap.busy
                    ? null
                    : () =>
                          unawaited(_handlePickAndLaunchApp(snap.packageName)),
              ),
            if (snap.active && !snap.isFloating)
              _TopIconAction(
                key: const ValueKey('vdisp-enter-floating-button'),
                tooltip: '转为悬浮虚拟屏窗口',
                icon: QiaoyueIcons.floatingCard,
                color: qy.ink,
                onPressed: snap.busy
                    ? null
                    : () => unawaited(_handleEnterFloating()),
              ),
            if (snap.active && snap.isFloating)
              _TopIconAction(
                key: const ValueKey('vdisp-return-from-floating-top'),
                tooltip: '收回到工作台',
                icon: QiaoyueIcons.exitFullscreen,
                color: qy.accent,
                onPressed: snap.busy
                    ? null
                    : () => unawaited(_handleReturnFromFloating()),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    QiaoyueColors qy,
    VirtualDisplayPreviewSnapshot snap,
  ) {
    if (!snap.available && !snap.active) {
      return _buildUnavailableState(context, qy);
    }
    if (!snap.active) {
      return _buildIdleLauncher(context, qy, snap);
    }
    if (snap.isFloating) {
      return _buildFloatingActiveState(context, qy, snap);
    }
    return _buildLiveWorkbenchStage(context, qy, snap);
  }

  Widget _buildUnavailableState(BuildContext context, QiaoyueColors qy) {
    return Center(
      key: const ValueKey('vdisp-unavailable-state'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              WorkbenchSilkThreadIllustration(
                threadColor: qy.thread,
                accentColor: qy.accent,
                bgColor: qy.bg,
                hollowNode: true,
              ),
              const SizedBox(height: 16),
              Text(
                '虚拟屏实时预览未就绪',
                style: QiaoyueTypography.serif(
                  fontSize: 20,
                  height: 28,
                  fontWeight: FontWeight.w600,
                  color: qy.ink,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '独立虚拟屏需要 Android 11 及以上系统，并在「执行与权限」中启用 Root 或 Shizuku 通道。',
                style: TextStyle(fontSize: 14, height: 22 / 14, color: qy.ink2),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                key: const ValueKey('vdisp-open-execution-settings'),
                style: AppControlStyle.inkPrimary(context),
                onPressed: () {
                  widget.onCollapse();
                  context.push('/settings/execution');
                },
                icon: const QiaoyueIcon(QiaoyueIcons.execution, size: 16),
                label: const Text('前往执行与权限'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildIdleLauncher(
    BuildContext context,
    QiaoyueColors qy,
    VirtualDisplayPreviewSnapshot snap,
  ) {
    return Column(
      key: const ValueKey('vdisp-idle-launcher'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: qy.surface,
              borderRadius: AppRadius.cardAll,
              border: Border.all(color: qy.line),
            ),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: qy.track,
                    borderRadius: AppRadius.innerAll,
                  ),
                  alignment: Alignment.center,
                  child: QiaoyueIcon(
                    QiaoyueIcons.virtualDisplay,
                    size: 18,
                    color: qy.ink,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '启动独立虚拟屏',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '选择下方应用立即开始零拷贝实时预览，也可随时转为悬浮窗口。',
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 18 / 12.5,
                          color: qy.ink2,
                        ),
                      ),
                    ],
                  ),
                ),
                if (snap.busy)
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: qy.accent,
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (snap.errorMessage != null && snap.errorMessage!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: qy.errBg,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.errBorder),
              ),
              child: Row(
                children: [
                  QiaoyueIcon(QiaoyueIcons.error, size: 15, color: qy.err),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      snap.errorMessage!,
                      style: TextStyle(fontSize: 12.5, color: qy.err),
                    ),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: VirtualDisplayAppPickerBody(
            appsLoader: widget.appsLoader,
            onSelect: (app) {
              if (!snap.busy) unawaited(_launchPackage(app.packageName));
            },
          ),
        ),
      ],
    );
  }

  Widget _buildFloatingActiveState(
    BuildContext context,
    QiaoyueColors qy,
    VirtualDisplayPreviewSnapshot snap,
  ) {
    final isMinimized =
        snap.mode == VirtualDisplayPreviewMode.floatingMinimized;
    return Center(
      key: const ValueKey('vdisp-floating-active-state'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: qy.surface,
              borderRadius: AppRadius.panelAll,
              border: Border.all(color: qy.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    QiaoyueStatusPill(
                      label: isMinimized ? '悬浮窗已收起' : '悬浮窗实时预览中',
                      tone: snap.agentControlled
                          ? QiaoyuePillTone.progress
                          : QiaoyuePillTone.ready,
                    ),
                    const Spacer(),
                    Text(
                      '${snap.width}×${snap.height}',
                      style: QiaoyueTypography.mono(
                        fontSize: 11.5,
                        height: 16,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  snap.displayTitle,
                  style: QiaoyueTypography.serif(
                    fontSize: 20,
                    height: 28,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '当前画面由系统悬浮窗零拷贝直出，工作台端已自动暂停纹理消耗。',
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 21 / 13.5,
                    color: qy.ink2,
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        key: const ValueKey('vdisp-dock-back-button'),
                        style: AppControlStyle.inkPrimary(context),
                        onPressed: snap.busy
                            ? null
                            : () => unawaited(_handleReturnFromFloating()),
                        icon: const QiaoyueIcon(
                          QiaoyueIcons.workbench,
                          size: 16,
                        ),
                        label: const Text('收回到工作台'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton(
                      key: const ValueKey('vdisp-dismiss-floating-button'),
                      style: AppControlStyle.medium.copyWith(
                        foregroundColor: WidgetStatePropertyAll(qy.ink),
                        side: WidgetStatePropertyAll(
                          BorderSide(color: qy.outline),
                        ),
                      ),
                      onPressed: snap.busy
                          ? null
                          : () => unawaited(_handleDismissFloating()),
                      child: const Text('关闭浮窗'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLiveWorkbenchStage(
    BuildContext context,
    QiaoyueColors qy,
    VirtualDisplayPreviewSnapshot snap,
  ) {
    final controller = ref.read(
      virtualDisplayPreviewControllerProvider.notifier,
    );
    return Column(
      key: const ValueKey('vdisp-live-stage'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            child: Center(
              child: AspectRatio(
                aspectRatio: snap.aspectRatio,
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.black,
                    borderRadius: AppRadius.panelAll,
                    border: Border.all(
                      color: snap.agentControlled ? qy.accent : qy.line,
                      width: snap.agentControlled ? 1.5 : 1,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: qy.shadow,
                        blurRadius: 18,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final vw = constraints.maxWidth;
                      final vh = constraints.maxHeight;
                      void dispatchPointer(int action, Offset local) {
                        if (vw <= 0 || vh <= 0) return;
                        final dx =
                            (local.dx / vw).clamp(0.0, 1.0) *
                            (snap.width - 1).clamp(0, snap.width);
                        final dy =
                            (local.dy / vh).clamp(0.0, 1.0) *
                            (snap.height - 1).clamp(0, snap.height);
                        controller.sendTouch(action: action, x: dx, y: dy);
                      }

                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          Listener(
                            key: const ValueKey('vdisp-touch-surface'),
                            behavior: HitTestBehavior.opaque,
                            onPointerDown: snap.agentControlled
                                ? null
                                : (e) => dispatchPointer(0, e.localPosition),
                            onPointerMove: snap.agentControlled
                                ? null
                                : (e) => dispatchPointer(2, e.localPosition),
                            onPointerUp: snap.agentControlled
                                ? null
                                : (e) => dispatchPointer(1, e.localPosition),
                            onPointerCancel: snap.agentControlled
                                ? null
                                : (e) => dispatchPointer(3, e.localPosition),
                            child: RepaintBoundary(
                              child: _buildViewportSurface(context, qy, snap),
                            ),
                          ),
                          if (snap.activeCue case final cue?)
                            Positioned.fill(
                              child: WorkbenchOperationOverlay(cue: cue),
                            ),
                          if (snap.agentControlled)
                            Positioned(
                              left: 10,
                              bottom: 10,
                              child: IgnorePointer(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: qy.surface.withValues(alpha: 0.94),
                                    borderRadius: AppRadius.smallAll,
                                    border: Border.all(color: qy.accent),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 6,
                                        height: 6,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: qy.accent,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        '相月操作中 · 只读观看',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          color: qy.accent,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
        _buildControlBar(context, qy, snap, controller),
      ],
    );
  }

  Widget _buildViewportSurface(
    BuildContext context,
    QiaoyueColors qy,
    VirtualDisplayPreviewSnapshot snap,
  ) {
    final custom = widget.viewportBuilder;
    if (custom != null) {
      return custom(context, snap);
    }
    final textureId = snap.textureId;
    if (textureId != null) {
      return Texture(
        key: ValueKey('vdisp-texture-$textureId'),
        textureId: textureId,
        filterQuality: FilterQuality.medium,
      );
    }
    return ColoredBox(
      color: qy.term,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: qy.termPrompt,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '正在连接虚拟屏画面…',
              style: TextStyle(fontSize: 12.5, color: qy.termDim),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildControlBar(
    BuildContext context,
    QiaoyueColors qy,
    VirtualDisplayPreviewSnapshot snap,
    VirtualDisplayPreviewController controller,
  ) {
    final interactiveEnabled = !snap.agentControlled && !snap.busy;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
      child: Container(
        height: 46,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: qy.surface,
          borderRadius: AppRadius.controlAll,
          border: Border.all(color: qy.line),
        ),
        child: Row(
          children: [
            _BarIconButton(
              key: const ValueKey('vdisp-key-back'),
              tooltip: '返回',
              icon: QiaoyueIcons.back,
              color: interactiveEnabled ? qy.ink : qy.disFg,
              onPressed: interactiveEnabled
                  ? () => controller.sendKey('back')
                  : null,
            ),
            _BarIconButton(
              key: const ValueKey('vdisp-key-home'),
              tooltip: '主页',
              icon: QiaoyueIcons.home,
              color: interactiveEnabled ? qy.ink : qy.disFg,
              onPressed: interactiveEnabled
                  ? () => controller.sendKey('home')
                  : null,
            ),
            if (!snap.agentControlled)
              _BarIconButton(
                key: const ValueKey('vdisp-key-apps'),
                tooltip: '切换应用',
                icon: QiaoyueIcons.listApps,
                color: interactiveEnabled ? qy.ink : qy.disFg,
                onPressed: interactiveEnabled
                    ? () => unawaited(_handlePickAndLaunchApp(snap.packageName))
                    : null,
              ),
            const Spacer(),
            FilledButton.icon(
              key: const ValueKey('vdisp-float-pill-button'),
              style: AppControlStyle.inkPrimary(context, compact: true),
              onPressed: snap.busy
                  ? null
                  : () => unawaited(_handleEnterFloating()),
              icon: const QiaoyueIcon(QiaoyueIcons.floatingCard, size: 15),
              label: const Text('悬浮窗'),
            ),
            if (!snap.agentControlled) ...[
              const SizedBox(width: 6),
              _BarIconButton(
                key: const ValueKey('vdisp-close-interactive'),
                tooltip: '关闭虚拟屏',
                icon: QiaoyueIcons.power,
                color: qy.err,
                onPressed: snap.busy
                    ? null
                    : () => unawaited(_handleCloseInteractive()),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TopIconAction extends StatelessWidget {
  const _TopIconAction({
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onPressed,
    super.key,
  });

  final String tooltip;
  final QiaoyueIconData icon;
  final Color color;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onPressed,
          child: SizedBox(
            width: 40,
            height: 44,
            child: Center(child: QiaoyueIcon(icon, size: 19, color: color)),
          ),
        ),
      ),
    );
  }
}

class _BarIconButton extends StatelessWidget {
  const _BarIconButton({
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onPressed,
    super.key,
  });

  final String tooltip;
  final QiaoyueIconData icon;
  final Color color;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onPressed,
          child: SizedBox(
            width: 38,
            height: 38,
            child: Center(child: QiaoyueIcon(icon, size: 18, color: color)),
          ),
        ),
      ),
    );
  }
}
