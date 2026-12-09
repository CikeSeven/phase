import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../tools/tool.dart';
import '../browser_api.g.dart';

/// 右侧工作台标签类型（浏览器、文件管理、终端、虚拟屏、侧问）。
enum WorkbenchTabKind { browser, files, terminal, virtualDisplay, sideAsk }

/// 底部标签状态（对齐设计稿 08 左列 4 种状态指示）。
enum WorkbenchTabStatus { idle, acting, awaitingUser, loading, failed }

/// 网页操作可视化类型（对齐设计稿 08 右列 4 种可视化）。
enum WorkbenchCueKind { click, type, scroll, readPage }

/// 单个工作台标签数据模型。
@immutable
class WorkbenchTab {
  const WorkbenchTab({
    required this.id,
    required this.kind,
    required this.title,
    this.url = '',
    this.canGoBack = false,
    this.canGoForward = false,
    this.loading = false,
    this.progress = 0.0,
    this.errorMessage,
    this.desktopMode = false,
    this.nativeTabId,
    this.sideAskThreadId,
  });

  final String id;
  final WorkbenchTabKind kind;
  final String title;
  final String url;
  final bool canGoBack;
  final bool canGoForward;
  final bool loading;
  final double progress;
  final String? errorMessage;
  final bool desktopMode;

  /// 原生 Android WebView 宿主的真实标签 ID；占位或未创建原生视图时为 null。
  final String? nativeTabId;

  /// 侧问标签当前绑定的侧问线程 ID；新建侧问尚未发消息时为 null（此时展示当前会话侧问列表）。
  final String? sideAskThreadId;

  bool get isBrowser => kind == WorkbenchTabKind.browser;

  bool get hasError => errorMessage != null && errorMessage!.trim().isNotEmpty;

  String get displayTitle {
    final trimmed = title.trim();
    if (trimmed.isNotEmpty) return trimmed;
    if (kind == WorkbenchTabKind.files) return '文件';
    if (kind == WorkbenchTabKind.terminal) return '终端';
    if (kind == WorkbenchTabKind.virtualDisplay) return '虚拟屏';
    if (kind == WorkbenchTabKind.sideAsk) return '侧问';
    final uri = Uri.tryParse(url.trim());
    if (uri != null && uri.host.isNotEmpty) return uri.host;
    return '新标签页';
  }

  WorkbenchTabStatus effectiveStatus({
    required bool isAgentActingTab,
    required bool isAwaitingUserTab,
  }) {
    if (isAwaitingUserTab) return WorkbenchTabStatus.awaitingUser;
    if (isAgentActingTab) return WorkbenchTabStatus.acting;
    if (hasError) return WorkbenchTabStatus.failed;
    if (loading) return WorkbenchTabStatus.loading;
    return WorkbenchTabStatus.idle;
  }

  WorkbenchTab copyWith({
    String? id,
    WorkbenchTabKind? kind,
    String? title,
    String? url,
    bool? canGoBack,
    bool? canGoForward,
    bool? loading,
    double? progress,
    String? errorMessage,
    bool clearError = false,
    bool? desktopMode,
    String? nativeTabId,
    bool clearNativeTabId = false,
    String? sideAskThreadId,
    bool clearSideAskThreadId = false,
  }) => WorkbenchTab(
    id: id ?? this.id,
    kind: kind ?? this.kind,
    title: title ?? this.title,
    url: url ?? this.url,
    canGoBack: canGoBack ?? this.canGoBack,
    canGoForward: canGoForward ?? this.canGoForward,
    loading: loading ?? this.loading,
    progress: progress ?? this.progress,
    errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    desktopMode: desktopMode ?? this.desktopMode,
    nativeTabId: clearNativeTabId ? null : (nativeTabId ?? this.nativeTabId),
    sideAskThreadId: clearSideAskThreadId
        ? null
        : (sideAskThreadId ?? this.sideAskThreadId),
  );
}

/// 上一步操作退为浅茜色序号标记（对齐设计稿 02 / 07 / 08 步骤 3 → 步骤 4）。
@immutable
class WorkbenchStepMarker {
  const WorkbenchStepMarker({
    required this.stepNumber,
    required this.normalizedPoint,
    this.normalizedRect,
  });

  final int stepNumber;
  final Offset normalizedPoint;
  final Rect? normalizedRect;
}

/// 叠加在网页视口之上的实时操作可视化信号。
@immutable
class WorkbenchOperationCue {
  const WorkbenchOperationCue({
    required this.kind,
    required this.tabId,
    required this.stepNumber,
    this.normalizedPoint,
    this.normalizedEndPoint,
    this.normalizedRect,
    this.typingPreview,
    this.isPassword = false,
    this.previousMarker,
    this.fadingOut = false,
  });

  final WorkbenchCueKind kind;
  final String tabId;
  final int stepNumber;
  final Offset? normalizedPoint;
  final Offset? normalizedEndPoint;
  final Rect? normalizedRect;
  final String? typingPreview;
  final bool isPassword;
  final WorkbenchStepMarker? previousMarker;
  final bool fadingOut;

  WorkbenchOperationCue copyWith({
    WorkbenchCueKind? kind,
    String? tabId,
    int? stepNumber,
    Offset? normalizedPoint,
    Offset? normalizedEndPoint,
    Rect? normalizedRect,
    String? typingPreview,
    bool? isPassword,
    WorkbenchStepMarker? previousMarker,
    bool? fadingOut,
  }) => WorkbenchOperationCue(
    kind: kind ?? this.kind,
    tabId: tabId ?? this.tabId,
    stepNumber: stepNumber ?? this.stepNumber,
    normalizedPoint: normalizedPoint ?? this.normalizedPoint,
    normalizedEndPoint: normalizedEndPoint ?? this.normalizedEndPoint,
    normalizedRect: normalizedRect ?? this.normalizedRect,
    typingPreview: typingPreview ?? this.typingPreview,
    isPassword: isPassword ?? this.isPassword,
    previousMarker: previousMarker ?? this.previousMarker,
    fadingOut: fadingOut ?? this.fadingOut,
  );
}

/// 操作线卡中的单条操作步骤。
@immutable
class WorkbenchActionStep {
  const WorkbenchActionStep({
    required this.id,
    required this.stepNumber,
    required this.label,
    required this.startedAt,
    this.durationMs,
    this.succeeded = true,
  });

  final String id;
  final int stepNumber;
  final String label;
  final DateTime startedAt;
  final int? durationMs;
  final bool succeeded;

  bool get isRunning => durationMs == null;

  WorkbenchActionStep copyWith({
    String? label,
    int? durationMs,
    bool? succeeded,
  }) => WorkbenchActionStep(
    id: id,
    stepNumber: stepNumber,
    label: label ?? this.label,
    startedAt: startedAt,
    durationMs: durationMs ?? this.durationMs,
    succeeded: succeeded ?? this.succeeded,
  );
}

/// 单个会话（按 `ownerId` 隔离）的工作台完整状态。
@immutable
class OwnerWorkbenchState {
  const OwnerWorkbenchState({
    required this.ownerId,
    this.tabs = const [],
    this.activeTabId,
    this.agentTabId,
    this.agentActing = false,
    this.manualTakeover = false,
    this.awaitingUserPrompt,
    this.sessionStartedAt,
    this.pausedAt,
    this.steps = const [],
    this.activeCue,
    this.lineCardCollapsed = false,
  });

  final String ownerId;
  final List<WorkbenchTab> tabs;
  final String? activeTabId;
  final String? agentTabId;
  final bool agentActing;
  final bool manualTakeover;
  final String? awaitingUserPrompt;
  final DateTime? sessionStartedAt;
  final DateTime? pausedAt;
  final List<WorkbenchActionStep> steps;
  final WorkbenchOperationCue? activeCue;
  final bool lineCardCollapsed;

  WorkbenchTab? get activeTab {
    if (tabs.isEmpty) return null;
    if (activeTabId != null) {
      for (final tab in tabs) {
        if (tab.id == activeTabId) return tab;
      }
    }
    return tabs.first;
  }

  /// 是否需要在对话顶栏工作台入口亮起茜色状态点。
  bool get hasAttention =>
      agentActing || manualTakeover || awaitingUserPrompt != null;

  /// 是否处于等待用户操作（主动接管或 `wait_for_user`）。
  bool get isAwaitingUser => manualTakeover || awaitingUserPrompt != null;

  int get stepCount => steps.isEmpty ? 0 : steps.last.stepNumber;

  bool isAgentOperatingTab(String tabId) =>
      agentActing && !isAwaitingUser && agentTabId == tabId;

  bool isAwaitingUserOnTab(String tabId) =>
      isAwaitingUser &&
      (agentTabId == tabId || (agentTabId == null && activeTabId == tabId));

  OwnerWorkbenchState copyWith({
    List<WorkbenchTab>? tabs,
    String? activeTabId,
    bool clearActiveTabId = false,
    String? agentTabId,
    bool clearAgentTabId = false,
    bool? agentActing,
    bool? manualTakeover,
    String? awaitingUserPrompt,
    bool clearAwaitingUserPrompt = false,
    DateTime? sessionStartedAt,
    bool clearSessionStartedAt = false,
    DateTime? pausedAt,
    bool clearPausedAt = false,
    List<WorkbenchActionStep>? steps,
    WorkbenchOperationCue? activeCue,
    bool clearActiveCue = false,
    bool? lineCardCollapsed,
  }) => OwnerWorkbenchState(
    ownerId: ownerId,
    tabs: tabs ?? this.tabs,
    activeTabId: clearActiveTabId ? null : (activeTabId ?? this.activeTabId),
    agentTabId: clearAgentTabId ? null : (agentTabId ?? this.agentTabId),
    agentActing: agentActing ?? this.agentActing,
    manualTakeover: manualTakeover ?? this.manualTakeover,
    awaitingUserPrompt: clearAwaitingUserPrompt
        ? null
        : (awaitingUserPrompt ?? this.awaitingUserPrompt),
    sessionStartedAt: clearSessionStartedAt
        ? null
        : (sessionStartedAt ?? this.sessionStartedAt),
    pausedAt: clearPausedAt ? null : (pausedAt ?? this.pausedAt),
    steps: steps ?? this.steps,
    activeCue: clearActiveCue ? null : (activeCue ?? this.activeCue),
    lineCardCollapsed: lineCardCollapsed ?? this.lineCardCollapsed,
  );
}

/// 供 `BrowserTool` 上报执行进度与响应人工接管暂停的观察者契约。
abstract interface class BrowserWorkbenchObserver {
  Future<void> beforeBrowserAction({
    required String ownerId,
    required String action,
    required Map<String, dynamic> arguments,
    required RunCancellation cancellation,
  });

  void afterBrowserAction({
    required String ownerId,
    required String action,
    String? tabId,
    String? url,
    String? title,
    bool? canGoBack,
    bool? canGoForward,
    BrowserActionAnchor? anchor,
    String? typedPreview,
    bool isPassword = false,
    String? selectedLabel,
    int? movedPx,
    bool? navigated,
    required bool ok,
    String? errorMessage,
  });
}
