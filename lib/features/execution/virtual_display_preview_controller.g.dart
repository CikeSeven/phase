// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'virtual_display_preview_controller.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 管理虚拟屏实时预览状态、悬浮窗切换、应用启动、操作可视化叠加与触控节流直通。
///
/// 职责边界：
/// - 输入：工作台虚拟屏页生命周期与手势事件、以及原生 [VirtualDisplayDriver.events]；
/// - 输出：[VirtualDisplayPreviewSnapshot] 与「回到工作台」唤醒流 [returnToWorkbenchStream]；
/// - 副作用：驱动原生零拷贝纹理挂载/解绑、系统悬浮窗显隐及节流后的异步触控注入。

@ProviderFor(VirtualDisplayPreviewController)
final virtualDisplayPreviewControllerProvider =
    VirtualDisplayPreviewControllerProvider._();

/// 管理虚拟屏实时预览状态、悬浮窗切换、应用启动、操作可视化叠加与触控节流直通。
///
/// 职责边界：
/// - 输入：工作台虚拟屏页生命周期与手势事件、以及原生 [VirtualDisplayDriver.events]；
/// - 输出：[VirtualDisplayPreviewSnapshot] 与「回到工作台」唤醒流 [returnToWorkbenchStream]；
/// - 副作用：驱动原生零拷贝纹理挂载/解绑、系统悬浮窗显隐及节流后的异步触控注入。
final class VirtualDisplayPreviewControllerProvider
    extends
        $NotifierProvider<
          VirtualDisplayPreviewController,
          VirtualDisplayPreviewSnapshot
        > {
  /// 管理虚拟屏实时预览状态、悬浮窗切换、应用启动、操作可视化叠加与触控节流直通。
  ///
  /// 职责边界：
  /// - 输入：工作台虚拟屏页生命周期与手势事件、以及原生 [VirtualDisplayDriver.events]；
  /// - 输出：[VirtualDisplayPreviewSnapshot] 与「回到工作台」唤醒流 [returnToWorkbenchStream]；
  /// - 副作用：驱动原生零拷贝纹理挂载/解绑、系统悬浮窗显隐及节流后的异步触控注入。
  VirtualDisplayPreviewControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'virtualDisplayPreviewControllerProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$virtualDisplayPreviewControllerHash();

  @$internal
  @override
  VirtualDisplayPreviewController create() => VirtualDisplayPreviewController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(VirtualDisplayPreviewSnapshot value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<VirtualDisplayPreviewSnapshot>(
        value,
      ),
    );
  }
}

String _$virtualDisplayPreviewControllerHash() =>
    r'181aadfef8c65f95dd71f4f502f4dc2ff849b8f9';

/// 管理虚拟屏实时预览状态、悬浮窗切换、应用启动、操作可视化叠加与触控节流直通。
///
/// 职责边界：
/// - 输入：工作台虚拟屏页生命周期与手势事件、以及原生 [VirtualDisplayDriver.events]；
/// - 输出：[VirtualDisplayPreviewSnapshot] 与「回到工作台」唤醒流 [returnToWorkbenchStream]；
/// - 副作用：驱动原生零拷贝纹理挂载/解绑、系统悬浮窗显隐及节流后的异步触控注入。

abstract class _$VirtualDisplayPreviewController
    extends $Notifier<VirtualDisplayPreviewSnapshot> {
  VirtualDisplayPreviewSnapshot build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref
            as $Ref<
              VirtualDisplayPreviewSnapshot,
              VirtualDisplayPreviewSnapshot
            >;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<
                VirtualDisplayPreviewSnapshot,
                VirtualDisplayPreviewSnapshot
              >,
              VirtualDisplayPreviewSnapshot,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
