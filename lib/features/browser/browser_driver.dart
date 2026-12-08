import 'dart:async';

import 'package:flutter/services.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../tools/tool.dart';
import 'browser_api.g.dart';

part 'browser_driver.g.dart';

/// 宿主实时推送的浏览器标签变更事件。
sealed class BrowserDriverEvent {
  const BrowserDriverEvent();
}

final class BrowserTabsChangedEvent extends BrowserDriverEvent {
  const BrowserTabsChangedEvent({
    required this.ownerId,
    required this.tabs,
    required this.activeTabId,
  });

  final String ownerId;
  final List<BrowserTabInfo> tabs;
  final String? activeTabId;
}

final class BrowserTabUpdatedEvent extends BrowserDriverEvent {
  const BrowserTabUpdatedEvent({required this.ownerId, required this.tab});

  final String ownerId;
  final BrowserTabInfo tab;
}

final class BrowserDownloadFinishedEvent extends BrowserDriverEvent {
  const BrowserDownloadFinishedEvent({
    required this.ownerId,
    required this.event,
  });

  final String ownerId;
  final BrowserDownloadEvent event;
}

/// Dart 侧内置浏览器原生宿主访问接口；便于单测注入内存桩实现。
abstract interface class BrowserDriver {
  Stream<BrowserDriverEvent> get events;

  Future<BrowserResult> navigate(
    BrowserNavigateRequest request,
    RunCancellation cancellation,
  );
  Future<BrowserResult> snapshot(
    BrowserSnapshotRequest request,
    RunCancellation cancellation,
  );
  Future<BrowserResult> screenshot(
    BrowserScreenshotRequest request,
    RunCancellation cancellation,
  );
  Future<BrowserResult> click(
    BrowserClickRequest request,
    RunCancellation cancellation,
  );
  Future<BrowserResult> type(
    BrowserTypeRequest request,
    RunCancellation cancellation,
  );
  Future<BrowserResult> select(
    BrowserSelectRequest request,
    RunCancellation cancellation,
  );
  Future<BrowserResult> scroll(
    BrowserScrollRequest request,
    RunCancellation cancellation,
  );
  Future<BrowserResult> wait(
    BrowserWaitRequest request,
    RunCancellation cancellation,
  );
  Future<BrowserResult> console(BrowserConsoleRequest request);
  Future<BrowserResult> eval(
    BrowserEvalRequest request,
    RunCancellation cancellation,
  );
  Future<BrowserResult> download(
    BrowserDownloadRequest request,
    RunCancellation cancellation,
  );
  Future<BrowserResult> upload(
    BrowserUploadRequest request,
    RunCancellation cancellation,
  );
  Future<BrowserResult> clearData(BrowserClearDataRequest request);
  Future<BrowserResult> listTabs(String ownerId);
  Future<BrowserResult> createTab(BrowserCreateTabRequest request);
  Future<BrowserResult> selectTab(BrowserTabActionRequest request);
  Future<BrowserResult> stopLoading(BrowserTabActionRequest request);
  Future<BrowserResult> setDesktopMode(BrowserTabActionRequest request);
  Future<BrowserResult> close(BrowserCloseRequest request);
  Future<void> releaseOwner(String ownerId);
}

/// 基于 Pigeon [BrowserHostApi] 与 [BrowserFlutterApi] 的 Android 浏览器桥接驱动。
///
/// 将取消信号透传至原生宿主停止加载，并将平台通信异常统一映射为 [OperationFailure]。
class PlatformBrowserDriver implements BrowserDriver, BrowserFlutterApi {
  PlatformBrowserDriver({BrowserHostApi? host, bool bindFlutterApi = true})
    : _host = host ?? BrowserHostApi() {
    if (bindFlutterApi) {
      try {
        BrowserFlutterApi.setUp(this);
        _flutterApiBound = true;
      } on Error {
        // 纯 Dart 单测无 Flutter ServicesBinding 时跳过原生回调通道绑定。
      }
    }
  }

  final BrowserHostApi _host;
  final _events = StreamController<BrowserDriverEvent>.broadcast();
  bool _flutterApiBound = false;

  @override
  Stream<BrowserDriverEvent> get events => _events.stream;

  @override
  void onTabsChanged(
    String ownerId,
    List<BrowserTabInfo> tabs,
    String? activeTabId,
  ) {
    if (_events.isClosed) return;
    _events.add(
      BrowserTabsChangedEvent(
        ownerId: ownerId,
        tabs: tabs,
        activeTabId: activeTabId,
      ),
    );
  }

  @override
  void onTabUpdated(String ownerId, BrowserTabInfo tab) {
    if (_events.isClosed) return;
    _events.add(BrowserTabUpdatedEvent(ownerId: ownerId, tab: tab));
  }

  @override
  void onDownloadFinished(String ownerId, BrowserDownloadEvent event) {
    if (_events.isClosed) return;
    _events.add(BrowserDownloadFinishedEvent(ownerId: ownerId, event: event));
  }

  void dispose() {
    if (_flutterApiBound) {
      _flutterApiBound = false;
      try {
        BrowserFlutterApi.setUp(null);
      } on Error {
        // 释放阶段忽略绑定已解绑状态。
      }
    }
    unawaited(_events.close());
  }

  @override
  Future<BrowserResult> navigate(
    BrowserNavigateRequest request,
    RunCancellation cancellation,
  ) => _runCancellable(
    request.ownerId,
    cancellation,
    () => _host.navigate(request),
  );

  @override
  Future<BrowserResult> snapshot(
    BrowserSnapshotRequest request,
    RunCancellation cancellation,
  ) => _runCancellable(
    request.ownerId,
    cancellation,
    () => _host.snapshot(request),
  );

  @override
  Future<BrowserResult> screenshot(
    BrowserScreenshotRequest request,
    RunCancellation cancellation,
  ) => _runCancellable(
    request.ownerId,
    cancellation,
    () => _host.screenshot(request),
  );

  @override
  Future<BrowserResult> click(
    BrowserClickRequest request,
    RunCancellation cancellation,
  ) => _runCancellable(
    request.ownerId,
    cancellation,
    () => _host.click(request),
  );

  @override
  Future<BrowserResult> type(
    BrowserTypeRequest request,
    RunCancellation cancellation,
  ) =>
      _runCancellable(request.ownerId, cancellation, () => _host.type(request));

  @override
  Future<BrowserResult> select(
    BrowserSelectRequest request,
    RunCancellation cancellation,
  ) => _runCancellable(
    request.ownerId,
    cancellation,
    () => _host.select(request),
  );

  @override
  Future<BrowserResult> scroll(
    BrowserScrollRequest request,
    RunCancellation cancellation,
  ) => _runCancellable(
    request.ownerId,
    cancellation,
    () => _host.scroll(request),
  );

  @override
  Future<BrowserResult> wait(
    BrowserWaitRequest request,
    RunCancellation cancellation,
  ) =>
      _runCancellable(request.ownerId, cancellation, () => _host.wait(request));

  @override
  Future<BrowserResult> console(BrowserConsoleRequest request) =>
      _runBoundary(() => _host.console(request));

  @override
  Future<BrowserResult> eval(
    BrowserEvalRequest request,
    RunCancellation cancellation,
  ) =>
      _runCancellable(request.ownerId, cancellation, () => _host.eval(request));

  @override
  Future<BrowserResult> download(
    BrowserDownloadRequest request,
    RunCancellation cancellation,
  ) => _runCancellable(
    request.ownerId,
    cancellation,
    () => _host.download(request),
  );

  @override
  Future<BrowserResult> upload(
    BrowserUploadRequest request,
    RunCancellation cancellation,
  ) => _runCancellable(
    request.ownerId,
    cancellation,
    () => _host.upload(request),
  );

  @override
  Future<BrowserResult> clearData(BrowserClearDataRequest request) =>
      _runBoundary(() => _host.clearData(request));

  @override
  Future<BrowserResult> listTabs(String ownerId) =>
      _runBoundary(() => _host.listTabs(ownerId));

  @override
  Future<BrowserResult> createTab(BrowserCreateTabRequest request) =>
      _runBoundary(() => _host.createTab(request));

  @override
  Future<BrowserResult> selectTab(BrowserTabActionRequest request) =>
      _runBoundary(() => _host.selectTab(request));

  @override
  Future<BrowserResult> stopLoading(BrowserTabActionRequest request) =>
      _runBoundary(() => _host.stopLoading(request));

  @override
  Future<BrowserResult> setDesktopMode(BrowserTabActionRequest request) =>
      _runBoundary(() => _host.setDesktopMode(request));

  @override
  Future<BrowserResult> close(BrowserCloseRequest request) =>
      _runBoundary(() => _host.close(request));

  @override
  Future<void> releaseOwner(String ownerId) async {
    try {
      await _host.releaseOwner(ownerId);
    } on PlatformException {
      // 释放阶段忽略底层桥接不可用。
    } on MissingPluginException {
      // 非支持平台静默跳过。
    }
  }

  Future<BrowserResult> _runCancellable(
    String ownerId,
    RunCancellation cancellation,
    Future<BrowserResult> Function() call,
  ) async {
    cancellation.throwIfCancelled();
    var finished = false;
    unawaited(
      cancellation.whenCancelled.then((_) {
        if (!finished) {
          unawaited(_cancelQuietly(ownerId));
        }
      }),
    );
    try {
      final result = await _runBoundary(call);
      cancellation.throwIfCancelled();
      if (!result.ok && result.errorCode == 'cancelled') {
        throw const ToolCancelled();
      }
      return result;
    } finally {
      finished = true;
    }
  }

  Future<T> _runBoundary<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on PlatformException catch (error) {
      throw OperationFailure(error.message ?? '内置浏览器调用失败');
    } on MissingPluginException {
      throw const OperationFailure('当前平台不支持内置浏览器');
    }
  }

  Future<void> _cancelQuietly(String ownerId) async {
    try {
      await _host.cancel(ownerId);
    } on PlatformException {
      // 取消回调仅尽力通知宿主。
    } on MissingPluginException {
      // 非支持平台静默忽略。
    }
  }
}

@Riverpod(keepAlive: true)
BrowserDriver browserDriver(Ref ref) {
  final driver = PlatformBrowserDriver();
  ref.onDispose(driver.dispose);
  return driver;
}
