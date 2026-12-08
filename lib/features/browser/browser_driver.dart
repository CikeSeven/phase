import 'dart:async';

import 'package:flutter/services.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../tools/tool.dart';
import 'browser_api.g.dart';

part 'browser_driver.g.dart';

/// Dart 侧内置浏览器原生宿主访问接口；便于单测注入内存桩实现。
abstract interface class BrowserDriver {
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
  Future<BrowserResult> listTabs(String ownerId);
  Future<BrowserResult> close(BrowserCloseRequest request);
  Future<void> releaseOwner(String ownerId);
}

/// 基于 Pigeon [BrowserHostApi] 的 Android 浏览器桥接驱动。
///
/// 将取消信号透传至原生宿主停止加载，并将平台通信异常统一映射为 [OperationFailure]。
class PlatformBrowserDriver implements BrowserDriver {
  PlatformBrowserDriver({BrowserHostApi? host})
    : _host = host ?? BrowserHostApi();

  final BrowserHostApi _host;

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
  Future<BrowserResult> listTabs(String ownerId) =>
      _runBoundary(() => _host.listTabs(ownerId));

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
BrowserDriver browserDriver(Ref ref) => PlatformBrowserDriver();
