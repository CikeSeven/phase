// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'workbench_controller.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 按 `ownerId` 隔离管理右侧工作台状态、原生浏览器标签同步、操作线卡与人工接管闸门。
///
/// 职责边界：
/// - 输入：来自 `BrowserDriver.events` 的宿主实时事件、`BrowserTool` 的执行周期回调，
///   以及工作台 UI 的新建/切换/关闭/导航/接管操作；
/// - 输出：每个会话独立的 [OwnerWorkbenchState]；
/// - 副作用：驱动原生 `BrowserDriver` 创建/切换/导航/关闭标签并挂起/恢复人工接管闸门。

@ProviderFor(WorkbenchController)
final workbenchControllerProvider = WorkbenchControllerProvider._();

/// 按 `ownerId` 隔离管理右侧工作台状态、原生浏览器标签同步、操作线卡与人工接管闸门。
///
/// 职责边界：
/// - 输入：来自 `BrowserDriver.events` 的宿主实时事件、`BrowserTool` 的执行周期回调，
///   以及工作台 UI 的新建/切换/关闭/导航/接管操作；
/// - 输出：每个会话独立的 [OwnerWorkbenchState]；
/// - 副作用：驱动原生 `BrowserDriver` 创建/切换/导航/关闭标签并挂起/恢复人工接管闸门。
final class WorkbenchControllerProvider
    extends
        $NotifierProvider<
          WorkbenchController,
          Map<String, OwnerWorkbenchState>
        > {
  /// 按 `ownerId` 隔离管理右侧工作台状态、原生浏览器标签同步、操作线卡与人工接管闸门。
  ///
  /// 职责边界：
  /// - 输入：来自 `BrowserDriver.events` 的宿主实时事件、`BrowserTool` 的执行周期回调，
  ///   以及工作台 UI 的新建/切换/关闭/导航/接管操作；
  /// - 输出：每个会话独立的 [OwnerWorkbenchState]；
  /// - 副作用：驱动原生 `BrowserDriver` 创建/切换/导航/关闭标签并挂起/恢复人工接管闸门。
  WorkbenchControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'workbenchControllerProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$workbenchControllerHash();

  @$internal
  @override
  WorkbenchController create() => WorkbenchController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Map<String, OwnerWorkbenchState> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<Map<String, OwnerWorkbenchState>>(
        value,
      ),
    );
  }
}

String _$workbenchControllerHash() =>
    r'48ec5c85eaa3682293ee9ede74e645046b84e9da';

/// 按 `ownerId` 隔离管理右侧工作台状态、原生浏览器标签同步、操作线卡与人工接管闸门。
///
/// 职责边界：
/// - 输入：来自 `BrowserDriver.events` 的宿主实时事件、`BrowserTool` 的执行周期回调，
///   以及工作台 UI 的新建/切换/关闭/导航/接管操作；
/// - 输出：每个会话独立的 [OwnerWorkbenchState]；
/// - 副作用：驱动原生 `BrowserDriver` 创建/切换/导航/关闭标签并挂起/恢复人工接管闸门。

abstract class _$WorkbenchController
    extends $Notifier<Map<String, OwnerWorkbenchState>> {
  Map<String, OwnerWorkbenchState> build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref
            as $Ref<
              Map<String, OwnerWorkbenchState>,
              Map<String, OwnerWorkbenchState>
            >;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<
                Map<String, OwnerWorkbenchState>,
                Map<String, OwnerWorkbenchState>
              >,
              Map<String, OwnerWorkbenchState>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
