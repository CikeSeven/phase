import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../tools/tool.dart';
import '../browser_api.g.dart';
import '../browser_driver.dart';
import '../browser_tool.dart';
import 'workbench_models.dart';

part 'workbench_controller.g.dart';

/// 临时草稿会话使用的工作台归属标识，避免尚未落库的新会话无法打开右侧工作台。
const String draftWorkbenchOwnerId = '_draft_workbench';

/// 按 `ownerId` 隔离管理右侧工作台状态、原生浏览器标签同步、操作线卡与人工接管闸门。
///
/// 职责边界：
/// - 输入：来自 `BrowserDriver.events` 的宿主实时事件、`BrowserTool` 的执行周期回调，
///   以及工作台 UI 的新建/切换/关闭/导航/接管操作；
/// - 输出：每个会话独立的 [OwnerWorkbenchState]；
/// - 副作用：驱动原生 `BrowserDriver` 创建/切换/导航/关闭标签并挂起/恢复人工接管闸门。
@Riverpod(keepAlive: true)
class WorkbenchController extends _$WorkbenchController
    implements BrowserWorkbenchObserver {
  static const _manualTakeoverPrompt =
      '你正在接管当前网页。完成后点「继续，让相月接管」，相月会接着当前页面继续操作。';

  StreamSubscription<BrowserDriverEvent>? _eventSub;
  final Map<String, Completer<bool>> _takeoverGates = {};
  final Map<String, Timer> _cueClearTimers = {};
  final Map<String, String> _localBindTargets = {};
  int _localTabSeq = 1;
  int _stepSeq = 1;

  @override
  Map<String, OwnerWorkbenchState> build() {
    final driver = ref.read(browserDriverProvider);
    _eventSub?.cancel();
    _eventSub = driver.events.listen(_handleDriverEvent);
    ref.onDispose(() {
      unawaited(_eventSub?.cancel());
      _eventSub = null;
      for (final timer in _cueClearTimers.values) {
        timer.cancel();
      }
      _cueClearTimers.clear();
      for (final gate in _takeoverGates.values) {
        if (!gate.isCompleted) gate.complete(false);
      }
      _takeoverGates.clear();
    });
    return const {};
  }

  OwnerWorkbenchState stateFor(String ownerId) =>
      state[ownerId] ?? OwnerWorkbenchState(ownerId: ownerId);

  void _updateOwner(
    String ownerId,
    OwnerWorkbenchState Function(OwnerWorkbenchState current) transform,
  ) {
    if (!ref.mounted) return;
    final current = stateFor(ownerId);
    final next = transform(current);
    state = {...state, ownerId: next};
  }

  void _handleDriverEvent(BrowserDriverEvent event) {
    if (!ref.mounted) return;
    switch (event) {
      case BrowserTabsChangedEvent(
        :final ownerId,
        :final tabs,
        :final activeTabId,
      ):
        _mergeNativeTabs(ownerId, tabs, activeTabId);
      case BrowserTabUpdatedEvent(:final ownerId, :final tab):
        _mergeSingleNativeTab(ownerId, tab);
    }
  }

  void _mergeNativeTabs(
    String ownerId,
    List<BrowserTabInfo> nativeTabs,
    String? nativeActiveId,
  ) {
    _updateOwner(ownerId, (current) {
      final nativeById = {for (final tab in nativeTabs) tab.tabId: tab};
      final bindTargetId = _localBindTargets[ownerId];
      final merged = <WorkbenchTab>[];
      final seenNative = <String>{};
      String? replacedActiveTarget;

      for (final existing in current.tabs) {
        if (!existing.isBrowser) {
          merged.add(existing);
          continue;
        }
        final key = existing.nativeTabId ?? existing.id;
        final updated = nativeById[key];
        if (updated != null) {
          seenNative.add(updated.tabId);
          merged.add(_tabFromNative(updated));
        } else if (existing.nativeTabId == null) {
          // 当正在将本地占位标签绑定到原生标签，或已有原生标签覆盖初始空白占位时，原地替换。
          final isBeingBound =
              bindTargetId != null && existing.id == bindTargetId;
          final isUnusedBlank =
              nativeTabs.isNotEmpty && existing.url.trim().isEmpty;
          if (isBeingBound || isUnusedBlank) {
            if (current.activeTabId == existing.id) {
              replacedActiveTarget =
                  nativeActiveId ??
                  (nativeTabs.isNotEmpty ? nativeTabs.last.tabId : null);
            }
            continue;
          }
          // 保留尚未绑定原生宿主的本地空白浏览器标签（如测试/非 Android 平台或懒创建空白页）。
          merged.add(existing);
        }
      }

      for (final info in nativeTabs) {
        if (seenNative.add(info.tabId)) {
          merged.add(_tabFromNative(info));
        }
      }

      String? nextActive = replacedActiveTarget ?? current.activeTabId;
      final activeExists =
          nextActive != null && merged.any((t) => t.id == nextActive);
      if (!activeExists) {
        if (nativeActiveId != null &&
            merged.any((t) => t.id == nativeActiveId)) {
          nextActive = nativeActiveId;
        } else {
          nextActive = merged.isEmpty ? null : merged.first.id;
        }
      }

      final agentTabStillExists =
          current.agentTabId != null &&
          merged.any((t) => t.id == current.agentTabId);

      return current.copyWith(
        tabs: merged,
        activeTabId: nextActive,
        clearActiveTabId: nextActive == null,
        agentTabId: agentTabStillExists ? current.agentTabId : nativeActiveId,
        clearAgentTabId: !agentTabStillExists && nativeActiveId == null,
      );
    });
  }

  void _mergeSingleNativeTab(String ownerId, BrowserTabInfo info) {
    _updateOwner(ownerId, (current) {
      final idx = current.tabs.indexWhere(
        (t) => t.id == info.tabId || t.nativeTabId == info.tabId,
      );
      final updated = _tabFromNative(info);
      final nextTabs = [...current.tabs];
      if (idx >= 0) {
        nextTabs[idx] = updated;
      } else {
        nextTabs.add(updated);
      }
      return current.copyWith(
        tabs: nextTabs,
        activeTabId: current.activeTabId ?? updated.id,
      );
    });
  }

  WorkbenchTab _tabFromNative(BrowserTabInfo info) => WorkbenchTab(
    id: info.tabId,
    kind: WorkbenchTabKind.browser,
    title: info.title,
    url: info.url,
    canGoBack: info.canGoBack,
    canGoForward: info.canGoForward,
    loading: info.loading,
    progress: info.progress.clamp(0.0, 1.0),
    errorMessage: info.errorMessage,
    desktopMode: info.desktopMode,
    nativeTabId: info.tabId,
  );

  /// 同步预置本地空白浏览器标签（不触发 Android WebView 冷启动），
  /// 使工作台首帧滑入即呈现完整浏览器界面，避免空态闪烁与主线程卡顿。
  void prepareInitialTab(String ownerId) {
    if (stateFor(ownerId).tabs.isNotEmpty) return;
    _insertLocalTab(ownerId, WorkbenchTabKind.browser);
  }

  /// 同步原生宿主已存在的标签；仅做轻量内存查询，不为空白页提前初始化 WebView。
  Future<void> ensureInitialized(String ownerId) async {
    final current = stateFor(ownerId);
    final hasNativeBrowser = current.tabs.any(
      (t) => t.isBrowser && t.nativeTabId != null,
    );
    if (!hasNativeBrowser) {
      try {
        final listed = await ref.read(browserDriverProvider).listTabs(ownerId);
        if (listed.ok && listed.tabs.isNotEmpty) {
          _mergeNativeTabs(ownerId, listed.tabs, listed.tab?.tabId);
          return;
        }
      } catch (_) {
        // 非 Android 平台或宿主未就绪时保留本地空白浏览器标签。
      }
    }
    if (stateFor(ownerId).tabs.isEmpty) {
      prepareInitialTab(ownerId);
    }
  }

  /// 新建指定类型标签（浏览器 / 文件管理 / 侧问）并设为当前活动标签。
  ///
  /// 空白浏览器标签延迟至首次实际导航时才分配原生 WebView，消除冷启动主线程卡顿。
  Future<WorkbenchTab> addTab(
    String ownerId,
    WorkbenchTabKind kind, {
    String? initialUrl,
  }) async {
    final cleanUrl = initialUrl?.trim();
    if (kind == WorkbenchTabKind.browser &&
        cleanUrl != null &&
        cleanUrl.isNotEmpty) {
      try {
        final result = await ref
            .read(browserDriverProvider)
            .createTab(
              BrowserCreateTabRequest(ownerId: ownerId, initialUrl: cleanUrl),
            );
        if (result.ok && result.tab != null) {
          final tab = _tabFromNative(result.tab!);
          _mergeNativeTabs(ownerId, result.tabs, tab.id);
          _updateOwner(ownerId, (c) => c.copyWith(activeTabId: tab.id));
          return tab;
        }
      } catch (_) {
        // 平台不支持原生 WebView 时创建纯 Dart 标签占位，便于桌面与测试验证 UI。
      }
    }
    return _insertLocalTab(ownerId, kind, initialUrl: cleanUrl);
  }

  WorkbenchTab _insertLocalTab(
    String ownerId,
    WorkbenchTabKind kind, {
    String? initialUrl,
  }) {
    final id = switch (kind) {
      WorkbenchTabKind.browser => 'local_browser_${_localTabSeq++}',
      WorkbenchTabKind.files => 'files_${_localTabSeq++}',
      WorkbenchTabKind.sideAsk => 'sideask_${_localTabSeq++}',
    };
    final tab = WorkbenchTab(
      id: id,
      kind: kind,
      title: switch (kind) {
        WorkbenchTabKind.browser => '新标签页',
        WorkbenchTabKind.files => '文件',
        WorkbenchTabKind.sideAsk => '侧问',
      },
      url: initialUrl ?? '',
    );
    _updateOwner(
      ownerId,
      (current) =>
          current.copyWith(tabs: [...current.tabs, tab], activeTabId: tab.id),
    );
    return tab;
  }

  /// 切换当前活动标签。
  Future<void> selectTab(String ownerId, String tabId) async {
    final current = stateFor(ownerId);
    final target = current.tabs.where((t) => t.id == tabId).firstOrNull;
    if (target == null) return;
    _updateOwner(ownerId, (c) => c.copyWith(activeTabId: tabId));
    if (target.isBrowser && target.nativeTabId != null) {
      try {
        await ref
            .read(browserDriverProvider)
            .selectTab(
              BrowserTabActionRequest(
                ownerId: ownerId,
                tabId: target.nativeTabId,
              ),
            );
      } catch (_) {
        // 忽略非支持平台错误。
      }
    }
  }

  /// 聚焦到相月正在操作（或最近操作）的浏览器标签；若不存在则自动定位首个浏览器标签。
  void focusAgentBrowserTab(String ownerId, {String? preferredTabId}) {
    final current = stateFor(ownerId);
    final candidateId =
        preferredTabId ??
        current.agentTabId ??
        current.tabs.where((t) => t.isBrowser).firstOrNull?.id;
    if (candidateId != null && current.tabs.any((t) => t.id == candidateId)) {
      unawaited(selectTab(ownerId, candidateId));
    }
  }

  /// 关闭单个标签；若为浏览器标签同步销毁原生 WebView。
  Future<void> closeTab(String ownerId, String tabId) async {
    final current = stateFor(ownerId);
    final idx = current.tabs.indexWhere((t) => t.id == tabId);
    if (idx < 0) return;
    final target = current.tabs[idx];

    final remaining = [...current.tabs]..removeAt(idx);
    String? nextActive = current.activeTabId;
    if (nextActive == tabId) {
      if (remaining.isEmpty) {
        nextActive = null;
      } else {
        final nextIdx = idx < remaining.length ? idx : remaining.length - 1;
        nextActive = remaining[nextIdx].id;
      }
    }
    final closingAgentTab = current.agentTabId == tabId;
    _updateOwner(
      ownerId,
      (c) => c.copyWith(
        tabs: remaining,
        activeTabId: nextActive,
        clearActiveTabId: nextActive == null,
        clearAgentTabId: closingAgentTab,
        agentActing: closingAgentTab ? false : c.agentActing,
        clearActiveCue: closingAgentTab,
      ),
    );

    if (target.isBrowser && target.nativeTabId != null) {
      try {
        await ref
            .read(browserDriverProvider)
            .close(
              BrowserCloseRequest(ownerId: ownerId, tabId: target.nativeTabId),
            );
      } catch (_) {
        // 忽略非支持平台错误。
      }
    }
  }

  /// 关闭除指定标签外的其他全部标签（非当前标签长按菜单项）。
  Future<void> closeOtherTabs(String ownerId, String keepTabId) async {
    final current = stateFor(ownerId);
    final toClose = current.tabs.where((t) => t.id != keepTabId).toList();
    for (final tab in toClose) {
      await closeTab(ownerId, tab.id);
    }
  }

  /// 在指定浏览器标签内导航到用户输入的网址（缺省协议自动补全 https://）。
  Future<void> navigateUrl(
    String ownerId,
    String tabId,
    String rawInput,
  ) async {
    final normalized = normalizeUserBrowserInput(rawInput);
    if (normalized == null) return;
    var tab = stateFor(ownerId).tabs.where((t) => t.id == tabId).firstOrNull;
    if (tab == null || !tab.isBrowser) return;

    _updateOwner(ownerId, (c) {
      final updated = [
        for (final t in c.tabs)
          if (t.id == tabId)
            t.copyWith(
              url: normalized,
              loading: true,
              progress: 0.1,
              clearError: true,
            )
          else
            t,
      ];
      return c.copyWith(tabs: updated);
    });

    if (tab.nativeTabId == null) {
      // 懒绑定：本地空白标签在首次真正访问网址时才创建原生 WebView 并原地替换。
      _localBindTargets[ownerId] = tabId;
      try {
        final created = await ref
            .read(browserDriverProvider)
            .createTab(
              BrowserCreateTabRequest(ownerId: ownerId, initialUrl: normalized),
            );
        if (created.ok && created.tab != null) {
          _mergeNativeTabs(ownerId, created.tabs, created.tab!.tabId);
          _updateOwner(
            ownerId,
            (c) => c.copyWith(activeTabId: created.tab!.tabId),
          );
        } else {
          _setTabError(ownerId, tabId, created.errorMessage ?? '网页加载失败');
        }
      } catch (error) {
        _setTabError(ownerId, tabId, error.toString());
      } finally {
        if (_localBindTargets[ownerId] == tabId) {
          _localBindTargets.remove(ownerId);
        }
      }
      return;
    }

    try {
      final result = await ref
          .read(browserDriverProvider)
          .navigate(
            BrowserNavigateRequest(
              ownerId: ownerId,
              tabId: tab.nativeTabId,
              url: normalized,
            ),
            RunCancellation(),
          );
      if (result.ok && result.tab != null) {
        _mergeSingleNativeTab(ownerId, result.tab!);
      } else if (!result.ok) {
        _setTabError(ownerId, tabId, result.errorMessage ?? '网页加载失败');
      }
    } catch (error) {
      _setTabError(ownerId, tabId, error.toString());
    }
  }

  Future<void> goBack(String ownerId, String tabId) =>
      _navigateDirection(ownerId, tabId, BrowserNavigationDirection.back);

  Future<void> goForward(String ownerId, String tabId) =>
      _navigateDirection(ownerId, tabId, BrowserNavigationDirection.forward);

  Future<void> reloadOrStop(String ownerId, String tabId) async {
    final tab = stateFor(ownerId).tabs.where((t) => t.id == tabId).firstOrNull;
    if (tab == null || !tab.isBrowser) return;
    if (tab.loading) {
      _updateOwner(ownerId, (c) {
        return c.copyWith(
          tabs: [
            for (final t in c.tabs)
              if (t.id == tabId) t.copyWith(loading: false) else t,
          ],
        );
      });
      if (tab.nativeTabId != null) {
        try {
          await ref
              .read(browserDriverProvider)
              .stopLoading(
                BrowserTabActionRequest(
                  ownerId: ownerId,
                  tabId: tab.nativeTabId,
                ),
              );
        } catch (_) {}
      }
      return;
    }
    await _navigateDirection(ownerId, tabId, BrowserNavigationDirection.reload);
  }

  Future<void> toggleDesktopMode(String ownerId, String tabId) async {
    final tab = stateFor(ownerId).tabs.where((t) => t.id == tabId).firstOrNull;
    if (tab == null || !tab.isBrowser) return;
    final nextDesktop = !tab.desktopMode;
    _updateOwner(ownerId, (c) {
      return c.copyWith(
        tabs: [
          for (final t in c.tabs)
            if (t.id == tabId) t.copyWith(desktopMode: nextDesktop) else t,
        ],
      );
    });
    if (tab.nativeTabId != null) {
      try {
        await ref
            .read(browserDriverProvider)
            .setDesktopMode(
              BrowserTabActionRequest(
                ownerId: ownerId,
                tabId: tab.nativeTabId,
                desktopMode: nextDesktop,
              ),
            );
      } catch (_) {}
    }
  }

  Future<void> _navigateDirection(
    String ownerId,
    String tabId,
    BrowserNavigationDirection direction,
  ) async {
    final tab = stateFor(ownerId).tabs.where((t) => t.id == tabId).firstOrNull;
    if (tab == null || !tab.isBrowser || tab.nativeTabId == null) return;
    try {
      final result = await ref
          .read(browserDriverProvider)
          .navigate(
            BrowserNavigateRequest(
              ownerId: ownerId,
              tabId: tab.nativeTabId,
              direction: direction,
            ),
            RunCancellation(),
          );
      if (result.ok && result.tab != null) {
        _mergeSingleNativeTab(ownerId, result.tab!);
      } else if (!result.ok && direction == BrowserNavigationDirection.reload) {
        _setTabError(ownerId, tabId, result.errorMessage ?? '刷新失败');
      }
    } catch (_) {
      // 忽略非支持平台错误。
    }
  }

  void _setTabError(String ownerId, String tabId, String message) {
    _updateOwner(ownerId, (c) {
      return c.copyWith(
        tabs: [
          for (final t in c.tabs)
            if (t.id == tabId)
              t.copyWith(loading: false, progress: 0.0, errorMessage: message)
            else
              t,
        ],
      );
    });
  }

  /// 用户点击「接管操作」：立即暂停相月，解除网页屏蔽，允许用户直接触控操作。
  void takeOver(String ownerId, {String? prompt}) {
    final current = stateFor(ownerId);
    final gate = _takeoverGates[ownerId];
    if (gate == null || gate.isCompleted) {
      _takeoverGates[ownerId] = Completer<bool>();
    }
    final activeBrowserId =
        current.agentTabId ??
        (current.activeTab?.isBrowser == true ? current.activeTab?.id : null);
    _updateOwner(
      ownerId,
      (c) => c.copyWith(
        agentActing: false,
        manualTakeover: true,
        awaitingUserPrompt: prompt ?? _manualTakeoverPrompt,
        pausedAt: c.pausedAt ?? DateTime.now(),
        agentTabId: activeBrowserId ?? c.agentTabId,
        clearActiveCue: true,
        lineCardCollapsed: false,
      ),
    );
  }

  /// 用户点击「继续，让相月接管」：恢复相月继续执行。
  void resumeAgent(String ownerId) {
    final gate = _takeoverGates.remove(ownerId);
    if (gate != null && !gate.isCompleted) {
      gate.complete(true);
    }
    _updateOwner(
      ownerId,
      (c) => c.copyWith(
        manualTakeover: false,
        clearAwaitingUserPrompt: true,
        clearPausedAt: true,
        agentActing: c.steps.isNotEmpty,
      ),
    );
  }

  /// 折叠或展开底部操作线卡。
  void toggleLineCardCollapsed(String ownerId) {
    _updateOwner(
      ownerId,
      (c) => c.copyWith(lineCardCollapsed: !c.lineCardCollapsed),
    );
  }

  /// 会话运行结束或停止时收口相月操作态（保留标签内容供用户继续浏览）。
  void endAgentSession(String ownerId) {
    _cueClearTimers.remove(ownerId)?.cancel();
    final gate = _takeoverGates.remove(ownerId);
    if (gate != null && !gate.isCompleted) {
      gate.complete(false);
    }
    if (!state.containsKey(ownerId)) return;
    _updateOwner(
      ownerId,
      (c) => c.copyWith(
        agentActing: false,
        manualTakeover: false,
        clearAwaitingUserPrompt: true,
        clearPausedAt: true,
        clearActiveCue: true,
        clearSessionStartedAt: true,
        steps: const [],
      ),
    );
  }

  /// 删除会话时彻底释放该会话的工作台状态。
  void releaseOwner(String ownerId) {
    endAgentSession(ownerId);
    if (!ref.mounted || !state.containsKey(ownerId)) return;
    final next = {...state}..remove(ownerId);
    state = next;
  }

  @override
  Future<void> beforeBrowserAction({
    required String ownerId,
    required String action,
    required Map<String, dynamic> arguments,
    required RunCancellation cancellation,
  }) async {
    cancellation.throwIfCancelled();

    // 若用户正处于人工接管暂停态，等待用户点「继续，让相月接管」或取消运行。
    final gate = _takeoverGates[ownerId];
    if (gate != null && !gate.isCompleted) {
      final resumed = await Future.any<bool>([
        gate.future,
        cancellation.whenCancelled.then((_) => false),
      ]);
      cancellation.throwIfCancelled();
      if (!resumed) throw const ToolCancelled();
    }

    _cueClearTimers.remove(ownerId)?.cancel();
    final now = DateTime.now();
    final requestedTabId = (arguments['tabId'] as String?)?.trim();
    final stepLabel = _formatStepLabel(action, arguments);

    _updateOwner(ownerId, (current) {
      final nextStepNumber = current.steps.isEmpty
          ? 1
          : current.steps.last.stepNumber + 1;
      final step = WorkbenchActionStep(
        id: 'wb_step_${_stepSeq++}',
        stepNumber: nextStepNumber,
        label: stepLabel,
        startedAt: now,
      );
      final targetTabId =
          requestedTabId ??
          current.agentTabId ??
          current.tabs.where((t) => t.isBrowser).firstOrNull?.id;
      final cue = (action == 'snapshot' || action == 'screenshot')
          ? WorkbenchOperationCue(
              kind: WorkbenchCueKind.readPage,
              tabId: targetTabId ?? '',
              stepNumber: nextStepNumber,
            )
          : null;
      return current.copyWith(
        agentActing: true,
        agentTabId: targetTabId,
        sessionStartedAt: current.sessionStartedAt ?? now,
        steps: [...current.steps, step],
        activeCue: cue,
        clearActiveCue: cue == null,
      );
    });
  }

  @override
  void afterBrowserAction({
    required String ownerId,
    required String action,
    String? tabId,
    String? url,
    String? title,
    bool? canGoBack,
    bool? canGoForward,
    required bool ok,
    String? errorMessage,
  }) {
    final now = DateTime.now();
    _updateOwner(ownerId, (current) {
      final updatedSteps = [...current.steps];
      if (updatedSteps.isNotEmpty && updatedSteps.last.isRunning) {
        final last = updatedSteps.last;
        updatedSteps[updatedSteps.length - 1] = last.copyWith(
          durationMs: now
              .difference(last.startedAt)
              .inMilliseconds
              .clamp(0, 3600000),
          succeeded: ok,
        );
      }

      var updatedTabs = [...current.tabs];
      String? resolvedTabId = tabId?.trim().isNotEmpty == true
          ? tabId!.trim()
          : current.agentTabId;
      if (resolvedTabId != null && action != 'close') {
        final idx = updatedTabs.indexWhere(
          (t) => t.id == resolvedTabId || t.nativeTabId == resolvedTabId,
        );
        if (idx >= 0) {
          final existing = updatedTabs[idx];
          updatedTabs[idx] = existing.copyWith(
            url: (url != null && url.isNotEmpty) ? url : existing.url,
            title: (title != null && title.isNotEmpty) ? title : existing.title,
            canGoBack: canGoBack ?? existing.canGoBack,
            canGoForward: canGoForward ?? existing.canGoForward,
            loading: false,
            progress: ok ? 1.0 : 0.0,
            errorMessage: ok ? null : errorMessage,
            clearError: ok,
            nativeTabId: resolvedTabId,
          );
        } else if (action == 'navigate' ||
            action == 'snapshot' ||
            action == 'screenshot') {
          updatedTabs.add(
            WorkbenchTab(
              id: resolvedTabId,
              kind: WorkbenchTabKind.browser,
              title: title ?? '',
              url: url ?? '',
              canGoBack: canGoBack ?? false,
              canGoForward: canGoForward ?? false,
              loading: false,
              progress: ok ? 1.0 : 0.0,
              errorMessage: ok ? null : errorMessage,
              nativeTabId: resolvedTabId,
            ),
          );
        }
      }

      return current.copyWith(
        tabs: updatedTabs,
        activeTabId: current.activeTabId ?? resolvedTabId,
        agentTabId: resolvedTabId,
        steps: updatedSteps,
      );
    });

    // 短暂保留读取页面取景角标以便用户感知，随后自动收起。
    _cueClearTimers.remove(ownerId)?.cancel();
    _cueClearTimers[ownerId] = Timer(const Duration(milliseconds: 420), () {
      _cueClearTimers.remove(ownerId);
      if (!ref.mounted || !state.containsKey(ownerId)) return;
      _updateOwner(ownerId, (c) => c.copyWith(clearActiveCue: true));
    });
  }

  /// 供测试注入任意状态与可视化信号。
  @visibleForTesting
  void debugSetOwnerState(String ownerId, OwnerWorkbenchState next) {
    state = {...state, ownerId: next};
  }

  static String _formatStepLabel(String action, Map<String, dynamic> args) {
    final description = (args['description'] as String?)?.trim();
    if (description != null && description.isNotEmpty) return description;
    return switch (action) {
      'navigate' => switch (args['direction']) {
        'back' => '返回上一页',
        'forward' => '前进到下一页',
        'reload' => '刷新当前页面',
        _ => () {
          final compact = compactBrowserUrlForDisplay(args['url'] as String?);
          return compact.isEmpty ? '打开网页' : '打开 $compact';
        }(),
      },
      'snapshot' => '读取页面',
      'screenshot' => '读取页面',
      'tabs' => '查看标签页',
      'close' => args['all'] == true ? '关闭全部标签' : '关闭标签',
      _ => '操作浏览器',
    };
  }
}

/// 将地址栏用户输入标准化为可访问的 http/https URL。
String? normalizeUserBrowserInput(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.contains('\u0000') ||
      trimmed.contains('\r') ||
      trimmed.contains('\n')) {
    return null;
  }
  final hasScheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(trimmed);
  final candidate = hasScheme ? trimmed : 'https://$trimmed';
  final uri = Uri.tryParse(candidate);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return candidate;
}
