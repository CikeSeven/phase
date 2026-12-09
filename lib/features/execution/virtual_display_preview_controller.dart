import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../browser/workbench/workbench_models.dart';
import 'virtual_display_api.g.dart';
import 'virtual_display_driver.dart';

part 'virtual_display_preview_controller.g.dart';

/// 虚拟屏实时预览的不可变 Dart 状态切片（供工作台与顶栏按细粒度 selector 订阅）。
@immutable
class VirtualDisplayPreviewSnapshot {
  const VirtualDisplayPreviewSnapshot({
    this.active = false,
    this.available = false,
    this.agentControlled = false,
    this.floatingSupported = false,
    this.ownerId,
    this.backend,
    this.displayId,
    this.packageName,
    this.appName,
    this.width = 720,
    this.height = 1280,
    this.textureId,
    this.mode = VirtualDisplayPreviewMode.hidden,
    this.errorMessage,
    this.activeCue,
    this.busy = false,
  });

  factory VirtualDisplayPreviewSnapshot.fromNative(
    VirtualDisplayPreviewState raw, {
    WorkbenchOperationCue? activeCue,
    bool busy = false,
  }) => VirtualDisplayPreviewSnapshot(
    active: raw.active,
    available: raw.available,
    agentControlled: raw.agentControlled,
    floatingSupported: raw.floatingSupported,
    ownerId: raw.ownerId,
    backend: raw.backend,
    displayId: raw.displayId,
    packageName: raw.packageName,
    appName: raw.appName,
    width: raw.width > 0 ? raw.width : 720,
    height: raw.height > 0 ? raw.height : 1280,
    textureId: raw.textureId,
    mode: raw.mode,
    errorMessage: raw.errorMessage,
    activeCue: raw.active ? activeCue : null,
    busy: busy,
  );

  final bool active;
  final bool available;
  final bool agentControlled;
  final bool floatingSupported;
  final String? ownerId;
  final String? backend;
  final int? displayId;
  final String? packageName;
  final String? appName;
  final int width;
  final int height;
  final int? textureId;
  final VirtualDisplayPreviewMode mode;
  final String? errorMessage;
  final WorkbenchOperationCue? activeCue;
  final bool busy;

  bool get isFloating =>
      mode == VirtualDisplayPreviewMode.floating ||
      mode == VirtualDisplayPreviewMode.floatingMinimized;

  double get aspectRatio => height > 0 ? width / height : (720 / 1280);

  String get backendLabel => switch (backend) {
    'root' => 'Root 虚拟屏',
    'shizuku' => 'Shizuku 虚拟屏',
    _ => '虚拟屏',
  };

  String get displayTitle {
    final name = appName?.trim();
    if (name != null && name.isNotEmpty) return name;
    final pkg = packageName?.trim();
    if (pkg != null && pkg.isNotEmpty) {
      final tail = pkg.split('.').lastOrNull;
      if (tail != null && tail.isNotEmpty) return tail;
    }
    return '虚拟屏';
  }

  VirtualDisplayPreviewSnapshot copyWith({
    bool? active,
    bool? available,
    bool? agentControlled,
    bool? floatingSupported,
    String? ownerId,
    bool clearOwnerId = false,
    String? backend,
    bool clearBackend = false,
    int? displayId,
    bool clearDisplayId = false,
    String? packageName,
    bool clearPackageName = false,
    String? appName,
    bool clearAppName = false,
    int? width,
    int? height,
    int? textureId,
    bool clearTextureId = false,
    VirtualDisplayPreviewMode? mode,
    String? errorMessage,
    bool clearErrorMessage = false,
    WorkbenchOperationCue? activeCue,
    bool clearActiveCue = false,
    bool? busy,
  }) => VirtualDisplayPreviewSnapshot(
    active: active ?? this.active,
    available: available ?? this.available,
    agentControlled: agentControlled ?? this.agentControlled,
    floatingSupported: floatingSupported ?? this.floatingSupported,
    ownerId: clearOwnerId ? null : (ownerId ?? this.ownerId),
    backend: clearBackend ? null : (backend ?? this.backend),
    displayId: clearDisplayId ? null : (displayId ?? this.displayId),
    packageName: clearPackageName ? null : (packageName ?? this.packageName),
    appName: clearAppName ? null : (appName ?? this.appName),
    width: width ?? this.width,
    height: height ?? this.height,
    textureId: clearTextureId ? null : (textureId ?? this.textureId),
    mode: mode ?? this.mode,
    errorMessage: clearErrorMessage
        ? null
        : (errorMessage ?? this.errorMessage),
    activeCue: clearActiveCue ? null : (activeCue ?? this.activeCue),
    busy: busy ?? this.busy,
  );
}

/// 管理虚拟屏实时预览状态、悬浮窗切换、应用启动、操作可视化叠加与触控节流直通。
///
/// 职责边界：
/// - 输入：工作台虚拟屏页生命周期与手势事件、以及原生 [VirtualDisplayDriver.events]；
/// - 输出：[VirtualDisplayPreviewSnapshot] 与「回到工作台」唤醒流 [returnToWorkbenchStream]；
/// - 副作用：驱动原生零拷贝纹理挂载/解绑、系统悬浮窗显隐及节流后的异步触控注入。
@Riverpod(keepAlive: true)
class VirtualDisplayPreviewController
    extends _$VirtualDisplayPreviewController {
  static const int _moveThrottleMs = 12;

  StreamSubscription<VirtualDisplayDriverEvent>? _eventSub;
  final _returnToWorkbench = StreamController<void>.broadcast();
  Timer? _cueFadeTimer;
  Timer? _cueClearTimer;
  Timer? _moveFlushTimer;
  WorkbenchStepMarker? _lastMarker;

  bool? _lastSentWorkbenchVisible;
  bool? _lastSentDarkTheme;
  int _lastMoveSentAtMs = 0;
  ({double x, double y})? _pendingMove;

  Stream<void> returnToWorkbenchStream() => _returnToWorkbench.stream;

  @override
  VirtualDisplayPreviewSnapshot build() {
    final driver = ref.read(virtualDisplayDriverProvider);
    _eventSub?.cancel();
    _eventSub = driver.events.listen(_handleDriverEvent);
    unawaited(refresh());
    ref.onDispose(() {
      unawaited(_eventSub?.cancel());
      _eventSub = null;
      _cancelCueTimers();
      _moveFlushTimer?.cancel();
      _moveFlushTimer = null;
      _pendingMove = null;
      unawaited(_returnToWorkbench.close());
    });
    return const VirtualDisplayPreviewSnapshot();
  }

  void _cancelCueTimers() {
    _cueFadeTimer?.cancel();
    _cueFadeTimer = null;
    _cueClearTimer?.cancel();
    _cueClearTimer = null;
  }

  void _handleDriverEvent(VirtualDisplayDriverEvent event) {
    if (!ref.mounted) return;
    switch (event) {
      case VirtualDisplayStateChangedEvent(:final state):
        if (!state.active) {
          _cancelCueTimers();
          _lastMarker = null;
        }
        this.state = VirtualDisplayPreviewSnapshot.fromNative(
          state,
          activeCue: state.active ? this.state.activeCue : null,
          busy: this.state.busy,
        );
      case VirtualDisplayActionCueEvent(:final cue):
        _applyActionCue(cue);
      case VirtualDisplayReturnToWorkbenchEvent():
        if (!_returnToWorkbench.isClosed) {
          _returnToWorkbench.add(null);
        }
    }
  }

  void _applyActionCue(VirtualDisplayActionCue raw) {
    if (!ref.mounted || !state.active) return;
    final cue = _mapNativeCue(raw);
    if (cue == null) return;
    _cancelCueTimers();
    state = state.copyWith(activeCue: cue);
    final holdMs = cue.kind == WorkbenchCueKind.readPage ? 380 : 520;
    _cueFadeTimer = Timer(Duration(milliseconds: holdMs), () {
      _cueFadeTimer = null;
      if (!ref.mounted || state.activeCue == null) return;
      state = state.copyWith(
        activeCue: state.activeCue!.copyWith(fadingOut: true),
      );
      _cueClearTimer = Timer(const Duration(milliseconds: 300), () {
        _cueClearTimer = null;
        if (!ref.mounted) return;
        state = state.copyWith(clearActiveCue: true);
      });
    });
  }

  WorkbenchOperationCue? _mapNativeCue(VirtualDisplayActionCue raw) {
    final point = (raw.normX != null && raw.normY != null)
        ? Offset(raw.normX!.clamp(0.0, 1.0), raw.normY!.clamp(0.0, 1.0))
        : null;
    switch (raw.action) {
      case 'tap':
        if (point == null) return null;
        final prev = _lastMarker;
        _lastMarker = WorkbenchStepMarker(
          stepNumber: raw.stepNumber,
          normalizedPoint: point,
        );
        return WorkbenchOperationCue(
          kind: WorkbenchCueKind.click,
          tabId: raw.ownerId,
          stepNumber: raw.stepNumber,
          normalizedPoint: point,
          previousMarker: prev,
        );
      case 'swipe':
        final start = point ?? const Offset(0.5, 0.72);
        final end = (raw.normEndX != null && raw.normEndY != null)
            ? Offset(
                raw.normEndX!.clamp(0.0, 1.0),
                raw.normEndY!.clamp(0.0, 1.0),
              )
            : const Offset(0.5, 0.28);
        return WorkbenchOperationCue(
          kind: WorkbenchCueKind.scroll,
          tabId: raw.ownerId,
          stepNumber: raw.stepNumber,
          normalizedPoint: start,
          normalizedEndPoint: end,
        );
      case 'text':
        return WorkbenchOperationCue(
          kind: WorkbenchCueKind.type,
          tabId: raw.ownerId,
          stepNumber: raw.stepNumber,
          normalizedPoint: point ?? const Offset(0.5, 0.25),
          typingPreview: raw.textPreview,
        );
      case 'capture':
        return WorkbenchOperationCue(
          kind: WorkbenchCueKind.readPage,
          tabId: raw.ownerId,
          stepNumber: raw.stepNumber,
        );
      default:
        return null;
    }
  }

  /// 主动拉取原生侧最新状态。
  Future<void> refresh() async {
    final latest = await ref.read(virtualDisplayDriverProvider).getState();
    if (!ref.mounted) return;
    state = VirtualDisplayPreviewSnapshot.fromNative(
      latest,
      activeCue: latest.active ? state.activeCue : null,
      busy: state.busy,
    );
  }

  /// 同步侧栏工作台虚拟屏视口可见性与主题；做严格去重避免无意义跨端通信。
  Future<void> setWorkbenchVisible({
    required bool visible,
    required bool darkTheme,
  }) async {
    if (_lastSentWorkbenchVisible == visible &&
        _lastSentDarkTheme == darkTheme) {
      return;
    }
    _lastSentWorkbenchVisible = visible;
    _lastSentDarkTheme = darkTheme;
    final reply = await ref
        .read(virtualDisplayDriverProvider)
        .setWorkbenchVisible(visible: visible, darkTheme: darkTheme);
    if (!ref.mounted) return;
    if (reply.state case final updated?) {
      state = VirtualDisplayPreviewSnapshot.fromNative(
        updated,
        activeCue: updated.active ? state.activeCue : null,
        busy: state.busy,
      );
    }
  }

  /// 实时同步深浅色主题给系统悬浮虚拟屏窗口。
  void syncTheme({required bool darkTheme}) {
    if (_lastSentDarkTheme == darkTheme) return;
    _lastSentDarkTheme = darkTheme;
    ref.read(virtualDisplayDriverProvider).setTheme(darkTheme: darkTheme);
  }

  /// 转为系统悬浮虚拟屏窗口。
  Future<VirtualDisplayReply> enterFloating({required bool darkTheme}) async {
    _lastSentDarkTheme = darkTheme;
    state = state.copyWith(busy: true, clearErrorMessage: true);
    final reply = await ref
        .read(virtualDisplayDriverProvider)
        .enterFloating(darkTheme: darkTheme);
    if (!ref.mounted) return reply;
    if (reply.ok) {
      _lastSentWorkbenchVisible = false;
    }
    if (reply.state case final updated?) {
      state = VirtualDisplayPreviewSnapshot.fromNative(
        updated,
        activeCue: updated.active ? state.activeCue : null,
        busy: false,
      );
    } else {
      state = state.copyWith(
        busy: false,
        errorMessage: reply.ok ? null : reply.message,
      );
    }
    return reply;
  }

  /// 关闭系统悬浮虚拟屏窗口；当 [returnToWorkbench] 为真时无缝切回侧栏工作台预览。
  Future<VirtualDisplayReply> exitFloating({
    bool returnToWorkbench = false,
  }) async {
    state = state.copyWith(busy: true, clearErrorMessage: true);
    final reply = await ref
        .read(virtualDisplayDriverProvider)
        .exitFloating(returnToWorkbench: returnToWorkbench);
    if (!ref.mounted) return reply;
    if (returnToWorkbench && reply.ok) {
      _lastSentWorkbenchVisible = true;
    }
    if (reply.state case final updated?) {
      state = VirtualDisplayPreviewSnapshot.fromNative(
        updated,
        activeCue: updated.active ? state.activeCue : null,
        busy: false,
      );
    } else {
      state = state.copyWith(busy: false);
    }
    return reply;
  }

  /// 在独立互动虚拟屏中启动或切换指定应用。
  Future<VirtualDisplayReply> launchApp({
    required String ownerId,
    required String packageName,
  }) async {
    state = state.copyWith(busy: true, clearErrorMessage: true);
    final reply = await ref
        .read(virtualDisplayDriverProvider)
        .launchApp(ownerId: ownerId, packageName: packageName);
    if (!ref.mounted) return reply;
    if (reply.state case final updated?) {
      state = VirtualDisplayPreviewSnapshot.fromNative(
        updated,
        activeCue: updated.active ? state.activeCue : null,
        busy: false,
      );
    } else {
      state = state.copyWith(
        busy: false,
        errorMessage: reply.ok ? null : reply.message,
      );
    }
    return reply;
  }

  /// 释放用户主动创建的独立虚拟屏。
  Future<VirtualDisplayReply> closeInteractive({String? ownerId}) async {
    state = state.copyWith(busy: true, clearErrorMessage: true);
    final reply = await ref
        .read(virtualDisplayDriverProvider)
        .closeInteractive(ownerId: ownerId);
    if (!ref.mounted) return reply;
    if (reply.state case final updated?) {
      state = VirtualDisplayPreviewSnapshot.fromNative(
        updated,
        activeCue: updated.active ? state.activeCue : null,
        busy: false,
      );
    } else {
      state = state.copyWith(busy: false);
    }
    return reply;
  }

  /// 注入虚拟屏触控事件：DOWN / UP / CANCEL 零延迟直发，MOVE 按 12ms 帧合并节流防止通道拥塞。
  void sendTouch({required int action, required double x, required double y}) {
    if (!state.active || state.agentControlled) return;
    final driver = ref.read(virtualDisplayDriverProvider);
    // Android MotionEvent: 0=DOWN, 1=UP, 2=MOVE, 3=CANCEL
    if (action != 2) {
      _moveFlushTimer?.cancel();
      _moveFlushTimer = null;
      _pendingMove = null;
      _lastMoveSentAtMs = 0;
      driver.injectTouch(action: action, x: x, y: y);
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final elapsed = now - _lastMoveSentAtMs;
    if (elapsed >= _moveThrottleMs) {
      _moveFlushTimer?.cancel();
      _moveFlushTimer = null;
      _pendingMove = null;
      _lastMoveSentAtMs = now;
      driver.injectTouch(action: 2, x: x, y: y);
      return;
    }
    _pendingMove = (x: x, y: y);
    _moveFlushTimer ??= Timer(
      Duration(milliseconds: _moveThrottleMs - elapsed),
      () {
        _moveFlushTimer = null;
        final pending = _pendingMove;
        _pendingMove = null;
        if (pending == null ||
            !ref.mounted ||
            !state.active ||
            state.agentControlled) {
          return;
        }
        _lastMoveSentAtMs = DateTime.now().millisecondsSinceEpoch;
        ref
            .read(virtualDisplayDriverProvider)
            .injectTouch(action: 2, x: pending.x, y: pending.y);
      },
    );
  }

  /// 注入虚拟屏导航按键（back / home / recents / enter / delete）。
  void sendKey(String key) {
    if (!state.active || state.agentControlled) return;
    ref.read(virtualDisplayDriverProvider).injectKey(key);
  }

  @visibleForTesting
  void debugSetSnapshot(VirtualDisplayPreviewSnapshot snapshot) {
    state = snapshot;
  }
}
