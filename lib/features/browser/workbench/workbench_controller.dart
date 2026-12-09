import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:path/path.dart' as p;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../../tools/file_text.dart';
import '../../tools/tool.dart';
import '../../workspace/terminal/terminal_session_controller.dart';
import '../../workspace/workspace_file_access.dart';
import '../browser_api.g.dart';
import '../browser_driver.dart';
import '../browser_tool.dart';
import 'workbench_models.dart';

part 'workbench_controller.g.dart';

/// 前台 WebView 触发被动下载并尝试归档至会话工作区后的用户通知。
@immutable
class WorkbenchDownloadNotice {
  const WorkbenchDownloadNotice({
    required this.ownerId,
    required this.ok,
    required this.message,
    this.savedPath,
  });

  final String ownerId;
  final bool ok;
  final String message;
  final String? savedPath;
}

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
  static const int _maxRetainedSteps = 20;

  StreamSubscription<BrowserDriverEvent>? _eventSub;
  final _downloadNotices =
      StreamController<WorkbenchDownloadNotice>.broadcast();
  final Map<String, ({String? workspaceId, String? workingDirectory})>
  _workspaceBindings = {};
  final Map<String, Completer<bool>> _takeoverGates = {};
  final Map<String, Timer> _cueFadeTimers = {};
  final Map<String, Timer> _cueClearTimers = {};
  final Map<String, WorkbenchStepMarker> _lastMarkers = {};
  final Map<String, bool> _stepUsedAutoLabel = {};
  final Map<String, String> _localBindTargets = {};
  int _localTabSeq = 1;
  int _stepSeq = 1;

  Stream<WorkbenchDownloadNotice> downloadNoticeStream() =>
      _downloadNotices.stream;

  void bindWorkspace(
    String ownerId, {
    String? workspaceId,
    String? workingDirectory,
  }) {
    _workspaceBindings[ownerId] = (
      workspaceId: workspaceId?.trim(),
      workingDirectory: workingDirectory?.trim(),
    );
  }

  @override
  Map<String, OwnerWorkbenchState> build() {
    final driver = ref.read(browserDriverProvider);
    _eventSub?.cancel();
    _eventSub = driver.events.listen(_handleDriverEvent);
    ref.onDispose(() {
      unawaited(_eventSub?.cancel());
      _eventSub = null;
      unawaited(_downloadNotices.close());
      _workspaceBindings.clear();
      _localBindTargets.clear();
      for (final timer in _cueFadeTimers.values) {
        timer.cancel();
      }
      _cueFadeTimers.clear();
      for (final timer in _cueClearTimers.values) {
        timer.cancel();
      }
      _cueClearTimers.clear();
      _lastMarkers.clear();
      _stepUsedAutoLabel.clear();
      for (final gate in _takeoverGates.values) {
        if (!gate.isCompleted) gate.complete(false);
      }
      _takeoverGates.clear();
    });
    return const {};
  }

  void _cancelCueTimers(String ownerId) {
    _cueFadeTimers.remove(ownerId)?.cancel();
    _cueClearTimers.remove(ownerId)?.cancel();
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
      case BrowserDownloadFinishedEvent(:final ownerId, :final event):
        unawaited(_archivePassiveDownload(ownerId, event));
    }
  }

  Future<void> _archivePassiveDownload(
    String ownerId,
    BrowserDownloadEvent event,
  ) async {
    void emit(WorkbenchDownloadNotice notice) {
      if (!_downloadNotices.isClosed) _downloadNotices.add(notice);
    }

    final tempPath = event.tempFilePath;
    if (!event.ok || tempPath == null || tempPath.isEmpty) {
      emit(
        WorkbenchDownloadNotice(
          ownerId: ownerId,
          ok: false,
          message: event.errorMessage?.trim().isNotEmpty == true
              ? event.errorMessage!.trim()
              : '网页文件下载失败',
        ),
      );
      return;
    }

    final tempFile = File(tempPath);
    final fileName = event.fileName.trim().isNotEmpty
        ? event.fileName.trim()
        : 'download.bin';
    final binding = _workspaceBindings[ownerId];
    final workspaceId = binding?.workspaceId;
    final workingDirectory = binding?.workingDirectory;

    Future<void> cleanupTemp() async {
      try {
        if (await tempFile.exists()) await tempFile.delete();
      } on FileSystemException {
        // 忽略临时文件清理异常。
      }
    }

    try {
      if (workspaceId != null &&
          workspaceId.isNotEmpty &&
          workspaceId != 'custom') {
        final repo = await ref.read(workspaceRepositoryProvider.future);
        final lease = await repo.acquire(workspaceId);
        try {
          final files = repo.files(lease.snapshot);
          final targetPath = await _nextUniqueWorkspaceDownload(
            files,
            fileName,
          );
          await files.importPath(targetPath, tempPath, RunCancellation());
          await cleanupTemp();
          emit(
            WorkbenchDownloadNotice(
              ownerId: ownerId,
              ok: true,
              message: '已下载 $fileName 到工作区 $targetPath',
              savedPath: targetPath,
            ),
          );
          return;
        } finally {
          lease.close();
        }
      }
      if (workingDirectory != null && workingDirectory.isNotEmpty) {
        final dir = Directory(p.join(workingDirectory, 'downloads'));
        await dir.create(recursive: true);
        final target = await _nextUniqueLocalDownload(dir, fileName);
        await tempFile.copy(target.path);
        final rel = 'downloads/${p.basename(target.path)}';
        await cleanupTemp();
        emit(
          WorkbenchDownloadNotice(
            ownerId: ownerId,
            ok: true,
            message: '已下载 ${p.basename(target.path)} 到工作区 $rel',
            savedPath: rel,
          ),
        );
        return;
      }
      await cleanupTemp();
      emit(
        WorkbenchDownloadNotice(
          ownerId: ownerId,
          ok: false,
          message: '当前会话未绑定工作区，无法保存 $fileName',
        ),
      );
    } catch (error) {
      await cleanupTemp();
      emit(
        WorkbenchDownloadNotice(
          ownerId: ownerId,
          ok: false,
          message: error is Failure ? error.userMessage : '保存下载文件失败',
        ),
      );
    } finally {
      await cleanupTemp();
    }
  }

  Future<String> _nextUniqueWorkspaceDownload(
    WorkspaceFileAccess files,
    String fileName,
  ) async {
    final baseName = p.posix.basenameWithoutExtension(fileName);
    final ext = p.posix.extension(fileName);
    final cancel = RunCancellation();
    for (var i = 1; i <= 99; i++) {
      final candidateName = i == 1 ? fileName : '$baseName ($i)$ext';
      final candidate = 'downloads/$candidateName';
      try {
        final entry = await files.stat(candidate, cancel);
        if (entry.type == 'missing') return candidate;
      } on FileToolException {
        return candidate;
      } on Failure {
        return candidate;
      }
    }
    return 'downloads/${DateTime.now().millisecondsSinceEpoch}_$fileName';
  }

  Future<File> _nextUniqueLocalDownload(Directory dir, String fileName) async {
    final baseName = p.basenameWithoutExtension(fileName);
    final ext = p.extension(fileName);
    for (var i = 1; i <= 99; i++) {
      final candidate = File(
        p.join(dir.path, i == 1 ? fileName : '$baseName ($i)$ext'),
      );
      if (!await candidate.exists()) return candidate;
    }
    return File(
      p.join(dir.path, '${DateTime.now().millisecondsSinceEpoch}_$fileName'),
    );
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

  /// 同步原生宿主已存在的标签；仅做轻量内存查询，不为空白页提前初始化 WebView，
  /// 无已打开标签时保持空标签集以直接呈现工作台三入口启动页。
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
        }
      } catch (_) {
        // 非 Android 平台或宿主未就绪时保留当前工作台状态。
      }
    }
  }

  /// 从工作台首页或空白浏览器页启动指定能力；若指定了未使用的空白浏览器占位标签，
  /// 则在原位替换或关闭占位标签，避免堆积多余的「新标签页」。
  Future<WorkbenchTab> openFromLauncher(
    String ownerId,
    WorkbenchTabKind kind, {
    String? replaceBlankTabId,
  }) async {
    final current = stateFor(ownerId);
    final blankIdx = replaceBlankTabId == null
        ? -1
        : current.tabs.indexWhere(
            (t) =>
                t.id == replaceBlankTabId &&
                t.isBrowser &&
                t.nativeTabId == null &&
                t.url.trim().isEmpty,
          );

    if (kind == WorkbenchTabKind.files ||
        kind == WorkbenchTabKind.virtualDisplay) {
      final existingSingleton = current.tabs
          .where((t) => t.kind == kind)
          .firstOrNull;
      if (existingSingleton != null) {
        if (blankIdx >= 0) {
          final remaining = [...current.tabs]..removeAt(blankIdx);
          _updateOwner(
            ownerId,
            (c) =>
                c.copyWith(tabs: remaining, activeTabId: existingSingleton.id),
          );
        } else {
          await selectTab(ownerId, existingSingleton.id);
        }
        return existingSingleton;
      }
    }

    if (blankIdx >= 0) {
      if (kind == WorkbenchTabKind.browser) {
        final existing = current.tabs[blankIdx];
        _updateOwner(ownerId, (c) => c.copyWith(activeTabId: existing.id));
        return existing;
      }
      final replacement = _buildLocalTab(kind);
      final updated = [...current.tabs];
      updated[blankIdx] = replacement;
      _updateOwner(
        ownerId,
        (c) => c.copyWith(tabs: updated, activeTabId: replacement.id),
      );
      return replacement;
    }

    return addTab(ownerId, kind);
  }

  /// 将侧问标签绑定到已持久化侧问线程并同步底部标签标题；
  /// 若当前工作台已有其他标签打开同一侧问线程，则直接切换到该标签并移除当前空草稿标签，避免重复标签。
  void bindSideAskThread(
    String ownerId,
    String tabId,
    String threadId, {
    String? title,
  }) {
    _updateOwner(ownerId, (c) {
      final duplicate = c.tabs
          .where(
            (t) =>
                t.id != tabId &&
                t.kind == WorkbenchTabKind.sideAsk &&
                t.sideAskThreadId == threadId,
          )
          .firstOrNull;
      if (duplicate != null) {
        final remaining = c.tabs
            .where((t) => !(t.id == tabId && t.sideAskThreadId == null))
            .toList();
        return c.copyWith(tabs: remaining, activeTabId: duplicate.id);
      }
      final updated = [
        for (final tab in c.tabs)
          if (tab.id == tabId && tab.kind == WorkbenchTabKind.sideAsk)
            tab.copyWith(
              sideAskThreadId: threadId,
              title: title?.trim().isNotEmpty == true
                  ? title!.trim()
                  : tab.title,
            )
          else
            tab,
      ];
      return c.copyWith(tabs: updated);
    });
  }

  /// 关闭绑定了已删除侧问线程的标签。
  Future<void> closeTabsForSideAskThread(
    String ownerId,
    String threadId,
  ) async {
    final targets = stateFor(ownerId).tabs
        .where(
          (t) =>
              t.kind == WorkbenchTabKind.sideAsk &&
              t.sideAskThreadId == threadId,
        )
        .map((t) => t.id)
        .toList();
    for (final tabId in targets) {
      await closeTab(ownerId, tabId);
    }
  }

  /// 新建指定类型标签（浏览器 / 文件管理 / 终端 / 侧问）并设为当前活动标签。
  ///
  /// 空白浏览器标签延迟至首次实际导航时才分配原生 WebView，消除冷启动主线程卡顿。
  Future<WorkbenchTab> addTab(
    String ownerId,
    WorkbenchTabKind kind, {
    String? initialUrl,
  }) async {
    if (kind == WorkbenchTabKind.virtualDisplay) {
      final existing = stateFor(ownerId).tabs
          .where((t) => t.kind == WorkbenchTabKind.virtualDisplay)
          .firstOrNull;
      if (existing != null) {
        await selectTab(ownerId, existing.id);
        return existing;
      }
    }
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

  WorkbenchTab _buildLocalTab(WorkbenchTabKind kind, {String? initialUrl}) {
    final id = switch (kind) {
      WorkbenchTabKind.browser => 'local_browser_${_localTabSeq++}',
      WorkbenchTabKind.files => 'files_${_localTabSeq++}',
      WorkbenchTabKind.terminal => 'term_${_localTabSeq++}',
      WorkbenchTabKind.virtualDisplay => 'vdisp_${_localTabSeq++}',
      WorkbenchTabKind.sideAsk => 'sideask_${_localTabSeq++}',
    };
    return WorkbenchTab(
      id: id,
      kind: kind,
      title: switch (kind) {
        WorkbenchTabKind.browser => '新标签页',
        WorkbenchTabKind.files => '文件',
        WorkbenchTabKind.terminal => '终端',
        WorkbenchTabKind.virtualDisplay => '虚拟屏',
        WorkbenchTabKind.sideAsk => '侧问',
      },
      url: initialUrl ?? '',
    );
  }

  WorkbenchTab _insertLocalTab(
    String ownerId,
    WorkbenchTabKind kind, {
    String? initialUrl,
  }) {
    final tab = _buildLocalTab(kind, initialUrl: initialUrl);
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

  /// 聚焦或打开当前会话的「虚拟屏」标签页。
  Future<WorkbenchTab> focusOrOpenVirtualDisplayTab(String ownerId) =>
      openFromLauncher(ownerId, WorkbenchTabKind.virtualDisplay);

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
    if (closingAgentTab) {
      _cancelCueTimers(ownerId);
      _lastMarkers.remove(ownerId);
    }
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

    if (target.kind == WorkbenchTabKind.terminal) {
      await ref
          .read(terminalSessionControllerProvider.notifier)
          .closeSession(tabId);
    }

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
    _cancelCueTimers(ownerId);
    _lastMarkers.remove(ownerId);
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
    _cancelCueTimers(ownerId);
    _lastMarkers.remove(ownerId);
    _stepUsedAutoLabel.remove(ownerId);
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

  /// 删除会话时彻底释放该会话的工作台状态与全部关联终端进程。
  void releaseOwner(String ownerId) {
    final existing = state[ownerId];
    if (existing != null) {
      for (final tab in existing.tabs) {
        if (tab.kind == WorkbenchTabKind.terminal) {
          unawaited(
            ref
                .read(terminalSessionControllerProvider.notifier)
                .closeSession(tab.id),
          );
        }
      }
    }
    endAgentSession(ownerId);
    _workspaceBindings.remove(ownerId);
    _localBindTargets.remove(ownerId);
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

    _cancelCueTimers(ownerId);
    final now = DateTime.now();
    final requestedTabId = (arguments['tabId'] as String?)?.trim();
    final explicitDesc = (arguments['description'] as String?)?.trim();
    _stepUsedAutoLabel[ownerId] = explicitDesc == null || explicitDesc.isEmpty;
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
      final allSteps = [...current.steps, step];
      final boundedSteps = allSteps.length > _maxRetainedSteps
          ? allSteps.sublist(allSteps.length - _maxRetainedSteps)
          : allSteps;
      return current.copyWith(
        agentActing: true,
        agentTabId: targetTabId,
        sessionStartedAt: current.sessionStartedAt ?? now,
        steps: boundedSteps,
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
    BrowserActionAnchor? anchor,
    String? typedPreview,
    bool isPassword = false,
    String? selectedLabel,
    int? movedPx,
    bool? navigated,
    required bool ok,
    String? errorMessage,
  }) {
    final now = DateTime.now();
    final usedAutoLabel = _stepUsedAutoLabel.remove(ownerId) ?? false;
    var hasInteractiveCue = false;

    _updateOwner(ownerId, (current) {
      final updatedSteps = [...current.steps];
      final stepNumber = updatedSteps.isEmpty
          ? 1
          : updatedSteps.last.stepNumber;
      if (updatedSteps.isNotEmpty && updatedSteps.last.isRunning) {
        final last = updatedSteps.last;
        var refinedLabel = last.label;
        if (ok && usedAutoLabel) {
          final targetName = anchor?.targetName?.trim();
          if (action == 'click' &&
              targetName != null &&
              targetName.isNotEmpty) {
            refinedLabel = '点击「$targetName」';
          } else if (action == 'type' &&
              targetName != null &&
              targetName.isNotEmpty) {
            refinedLabel = '在「$targetName」中输入';
          } else if (action == 'select' &&
              selectedLabel != null &&
              selectedLabel.isNotEmpty) {
            refinedLabel = '选择「$selectedLabel」';
          }
        }
        updatedSteps[updatedSteps.length - 1] = last.copyWith(
          label: refinedLabel,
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
            action == 'screenshot' ||
            action == 'click' ||
            action == 'type' ||
            action == 'select' ||
            action == 'scroll') {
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

      // 根据原生返回的真实归一化坐标驱动工作台实时可视化叠加层。
      WorkbenchOperationCue? nextCue = current.activeCue;
      if (ok && resolvedTabId != null) {
        final rect = _rectFromAnchor(anchor);
        final point = _pointFromAnchor(anchor);
        switch (action) {
          case 'click':
          case 'select':
          case 'upload':
            if (point != null) {
              final prev = _lastMarkers[ownerId];
              nextCue = WorkbenchOperationCue(
                kind: WorkbenchCueKind.click,
                tabId: resolvedTabId,
                stepNumber: stepNumber,
                normalizedPoint: point,
                normalizedRect: rect,
                previousMarker: prev,
              );
              _lastMarkers[ownerId] = WorkbenchStepMarker(
                stepNumber: stepNumber,
                normalizedPoint: point,
                normalizedRect: rect,
              );
              hasInteractiveCue = true;
            }
          case 'type':
            if (point != null || rect != null) {
              final resolvedPoint = point ?? rect!.center;
              nextCue = WorkbenchOperationCue(
                kind: WorkbenchCueKind.type,
                tabId: resolvedTabId,
                stepNumber: stepNumber,
                normalizedPoint: resolvedPoint,
                normalizedRect: rect,
                typingPreview: typedPreview,
                isPassword: isPassword,
              );
              _lastMarkers[ownerId] = WorkbenchStepMarker(
                stepNumber: stepNumber,
                normalizedPoint: resolvedPoint,
                normalizedRect: rect,
              );
              hasInteractiveCue = true;
            }
          case 'scroll':
            final start = point ?? const Offset(0.84, 0.72);
            final end = (anchor?.normEndX != null && anchor?.normEndY != null)
                ? Offset(
                    anchor!.normEndX!.clamp(0.0, 1.0),
                    anchor.normEndY!.clamp(0.0, 1.0),
                  )
                : Offset(0.84, (movedPx ?? 1) >= 0 ? 0.26 : 0.74);
            nextCue = WorkbenchOperationCue(
              kind: WorkbenchCueKind.scroll,
              tabId: resolvedTabId,
              stepNumber: stepNumber,
              normalizedPoint: start,
              normalizedEndPoint: end,
            );
            hasInteractiveCue = true;
        }
      }

      return current.copyWith(
        tabs: updatedTabs,
        activeTabId: current.activeTabId ?? resolvedTabId,
        agentTabId: resolvedTabId,
        steps: updatedSteps,
        activeCue: nextCue,
        clearActiveCue: nextCue == null,
      );
    });

    // 短暂保留视觉反馈，随后平滑淡出（300ms）再清理叠加层。
    _cancelCueTimers(ownerId);
    final holdMs = hasInteractiveCue ? 520 : 420;
    _cueFadeTimers[ownerId] = Timer(Duration(milliseconds: holdMs), () {
      _cueFadeTimers.remove(ownerId);
      if (!ref.mounted || !state.containsKey(ownerId)) return;
      final cue = stateFor(ownerId).activeCue;
      if (cue == null) return;
      _updateOwner(
        ownerId,
        (c) => c.copyWith(activeCue: cue.copyWith(fadingOut: true)),
      );
      _cueClearTimers[ownerId] = Timer(const Duration(milliseconds: 300), () {
        _cueClearTimers.remove(ownerId);
        if (!ref.mounted || !state.containsKey(ownerId)) return;
        _updateOwner(ownerId, (c) => c.copyWith(clearActiveCue: true));
      });
    });
  }

  static Offset? _pointFromAnchor(BrowserActionAnchor? anchor) {
    final x = anchor?.normX;
    final y = anchor?.normY;
    if (x == null || y == null || !x.isFinite || !y.isFinite) return null;
    return Offset(x.clamp(0.0, 1.0), y.clamp(0.0, 1.0));
  }

  static Rect? _rectFromAnchor(BrowserActionAnchor? anchor) {
    final x = anchor?.normRectX;
    final y = anchor?.normRectY;
    final w = anchor?.normRectW;
    final h = anchor?.normRectH;
    if (x == null || y == null || w == null || h == null) return null;
    if (!x.isFinite || !y.isFinite || !w.isFinite || !h.isFinite) return null;
    if (w <= 0 || h <= 0) return null;
    return Rect.fromLTWH(
      x.clamp(0.0, 1.0),
      y.clamp(0.0, 1.0),
      w.clamp(0.0, 1.0),
      h.clamp(0.0, 1.0),
    );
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
      'click' => () {
        final ref = (args['ref'] as String?)?.trim();
        if (ref != null && ref.isNotEmpty) return '点击 $ref';
        final x = args['x'];
        final y = args['y'];
        if (x is num && y is num) {
          return '点击 (${x.round()}, ${y.round()})';
        }
        return '点击页面元素';
      }(),
      'type' => () {
        final ref = (args['ref'] as String?)?.trim();
        final submit = args['submit'] == true;
        final target = (ref != null && ref.isNotEmpty) ? ref : '输入框';
        return submit ? '在 $target 输入并提交' : '在 $target 输入内容';
      }(),
      'select' => () {
        final chosen = ((args['label'] ?? args['value']) as String?)?.trim();
        return (chosen != null && chosen.isNotEmpty) ? '选择「$chosen」' : '选择下拉项';
      }(),
      'scroll' => () {
        final deltaY = args['deltaY'];
        if (deltaY is int) {
          return deltaY >= 0 ? '向下滚动 ${deltaY}px' : '向上滚动 ${-deltaY}px';
        }
        return switch (args['direction']) {
          'up' => '向上滚动页面',
          'top' => '回到页面顶部',
          'bottom' => '滚动到页面底部',
          _ => '向下滚动页面',
        };
      }(),
      'wait' => () {
        final text = (args['text'] as String?)?.trim();
        if (text != null && text.isNotEmpty) {
          final clipped = text.length > 14 ? '${text.substring(0, 14)}…' : text;
          return '等待「$clipped」';
        }
        final sel = (args['selector'] as String?)?.trim();
        if (sel != null && sel.isNotEmpty) return '等待页面元素';
        final ms = args['ms'];
        if (ms is int) return '等待 ${ms}ms';
        return '等待页面就绪';
      }(),
      'console' => '查看控制台日志',
      'eval' => '执行页面脚本',
      'download' => '下载网页文件',
      'upload' => '上传本地文件',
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
