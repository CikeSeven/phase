// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'conversation_groups.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 侧栏会话分组折叠状态控制器。
///
/// 保持于应用内存生命周期内，关闭再重开侧栏或切换「聊天 / 项目」标签时保留用户已折叠的分组。

@ProviderFor(SidebarCollapsedGroupsController)
final sidebarCollapsedGroupsControllerProvider =
    SidebarCollapsedGroupsControllerProvider._();

/// 侧栏会话分组折叠状态控制器。
///
/// 保持于应用内存生命周期内，关闭再重开侧栏或切换「聊天 / 项目」标签时保留用户已折叠的分组。
final class SidebarCollapsedGroupsControllerProvider
    extends $NotifierProvider<SidebarCollapsedGroupsController, Set<String>> {
  /// 侧栏会话分组折叠状态控制器。
  ///
  /// 保持于应用内存生命周期内，关闭再重开侧栏或切换「聊天 / 项目」标签时保留用户已折叠的分组。
  SidebarCollapsedGroupsControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'sidebarCollapsedGroupsControllerProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$sidebarCollapsedGroupsControllerHash();

  @$internal
  @override
  SidebarCollapsedGroupsController create() =>
      SidebarCollapsedGroupsController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Set<String> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<Set<String>>(value),
    );
  }
}

String _$sidebarCollapsedGroupsControllerHash() =>
    r'f185fe93c186c230b2b07e5c7be2f8091a6914d6';

/// 侧栏会话分组折叠状态控制器。
///
/// 保持于应用内存生命周期内，关闭再重开侧栏或切换「聊天 / 项目」标签时保留用户已折叠的分组。

abstract class _$SidebarCollapsedGroupsController
    extends $Notifier<Set<String>> {
  Set<String> build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<Set<String>, Set<String>>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<Set<String>, Set<String>>,
              Set<String>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
