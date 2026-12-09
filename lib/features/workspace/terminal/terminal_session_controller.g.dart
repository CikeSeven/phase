// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'terminal_session_controller.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(terminalBackendResolver)
final terminalBackendResolverProvider = TerminalBackendResolverProvider._();

final class TerminalBackendResolverProvider
    extends
        $FunctionalProvider<
          TerminalBackendResolver,
          TerminalBackendResolver,
          TerminalBackendResolver
        >
    with $Provider<TerminalBackendResolver> {
  TerminalBackendResolverProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'terminalBackendResolverProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$terminalBackendResolverHash();

  @$internal
  @override
  $ProviderElement<TerminalBackendResolver> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  TerminalBackendResolver create(Ref ref) {
    return terminalBackendResolver(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(TerminalBackendResolver value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<TerminalBackendResolver>(value),
    );
  }
}

String _$terminalBackendResolverHash() =>
    r'fda3cf89ec33c97cd9ba4121b46258628d1f6753';

/// 全局终端会话注册表（`keepAlive`）。
///
/// 切换工作台标签或收起工作台抽屉时保留底层 PTY 进程与滚动缓冲；
/// 仅当用户显式关闭终端标签页或应用退出时才终止对应进程组并释放环境租约。

@ProviderFor(TerminalSessionController)
final terminalSessionControllerProvider = TerminalSessionControllerProvider._();

/// 全局终端会话注册表（`keepAlive`）。
///
/// 切换工作台标签或收起工作台抽屉时保留底层 PTY 进程与滚动缓冲；
/// 仅当用户显式关闭终端标签页或应用退出时才终止对应进程组并释放环境租约。
final class TerminalSessionControllerProvider
    extends
        $NotifierProvider<
          TerminalSessionController,
          Map<String, TerminalSessionSnapshot>
        > {
  /// 全局终端会话注册表（`keepAlive`）。
  ///
  /// 切换工作台标签或收起工作台抽屉时保留底层 PTY 进程与滚动缓冲；
  /// 仅当用户显式关闭终端标签页或应用退出时才终止对应进程组并释放环境租约。
  TerminalSessionControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'terminalSessionControllerProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$terminalSessionControllerHash();

  @$internal
  @override
  TerminalSessionController create() => TerminalSessionController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Map<String, TerminalSessionSnapshot> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride:
          $SyncValueProvider<Map<String, TerminalSessionSnapshot>>(value),
    );
  }
}

String _$terminalSessionControllerHash() =>
    r'03d3832078605eb05f2fdc66b4b520695c7ebd8c';

/// 全局终端会话注册表（`keepAlive`）。
///
/// 切换工作台标签或收起工作台抽屉时保留底层 PTY 进程与滚动缓冲；
/// 仅当用户显式关闭终端标签页或应用退出时才终止对应进程组并释放环境租约。

abstract class _$TerminalSessionController
    extends $Notifier<Map<String, TerminalSessionSnapshot>> {
  Map<String, TerminalSessionSnapshot> build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref
            as $Ref<
              Map<String, TerminalSessionSnapshot>,
              Map<String, TerminalSessionSnapshot>
            >;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<
                Map<String, TerminalSessionSnapshot>,
                Map<String, TerminalSessionSnapshot>
              >,
              Map<String, TerminalSessionSnapshot>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
