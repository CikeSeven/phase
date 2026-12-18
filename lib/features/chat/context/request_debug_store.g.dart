// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'request_debug_store.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 纯内存请求调试与正文生命周期管理器。
///
/// 硬性不变量：
/// 1. `bodyCaptureEnabled` 默认 `false`，关闭状态下零正文驻内存；
/// 2. 开启后仅对后续发出的请求生效，单会话上限 5 条且全局上限 2 MiB（超限 LRU 淘汰）；
/// 3. 关闭开关、切换会话、删除数据、撤销权限/隐私切换、应用进入后台 5 类事件立即清零正文缓存。

@ProviderFor(RequestDebugStore)
final requestDebugStoreProvider = RequestDebugStoreProvider._();

/// 纯内存请求调试与正文生命周期管理器。
///
/// 硬性不变量：
/// 1. `bodyCaptureEnabled` 默认 `false`，关闭状态下零正文驻内存；
/// 2. 开启后仅对后续发出的请求生效，单会话上限 5 条且全局上限 2 MiB（超限 LRU 淘汰）；
/// 3. 关闭开关、切换会话、删除数据、撤销权限/隐私切换、应用进入后台 5 类事件立即清零正文缓存。
final class RequestDebugStoreProvider
    extends $NotifierProvider<RequestDebugStore, RequestDebugStoreState> {
  /// 纯内存请求调试与正文生命周期管理器。
  ///
  /// 硬性不变量：
  /// 1. `bodyCaptureEnabled` 默认 `false`，关闭状态下零正文驻内存；
  /// 2. 开启后仅对后续发出的请求生效，单会话上限 5 条且全局上限 2 MiB（超限 LRU 淘汰）；
  /// 3. 关闭开关、切换会话、删除数据、撤销权限/隐私切换、应用进入后台 5 类事件立即清零正文缓存。
  RequestDebugStoreProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'requestDebugStoreProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$requestDebugStoreHash();

  @$internal
  @override
  RequestDebugStore create() => RequestDebugStore();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(RequestDebugStoreState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<RequestDebugStoreState>(value),
    );
  }
}

String _$requestDebugStoreHash() => r'f7ab16e96357d8937770ce8f0ff8421350b8884f';

/// 纯内存请求调试与正文生命周期管理器。
///
/// 硬性不变量：
/// 1. `bodyCaptureEnabled` 默认 `false`，关闭状态下零正文驻内存；
/// 2. 开启后仅对后续发出的请求生效，单会话上限 5 条且全局上限 2 MiB（超限 LRU 淘汰）；
/// 3. 关闭开关、切换会话、删除数据、撤销权限/隐私切换、应用进入后台 5 类事件立即清零正文缓存。

abstract class _$RequestDebugStore extends $Notifier<RequestDebugStoreState> {
  RequestDebugStoreState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref as $Ref<RequestDebugStoreState, RequestDebugStoreState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<RequestDebugStoreState, RequestDebugStoreState>,
              RequestDebugStoreState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
