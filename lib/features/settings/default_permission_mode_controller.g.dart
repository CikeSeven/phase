// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'default_permission_mode_controller.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 新建会话的默认权限模式：默认审批，修改后持久化到 shared_preferences。

@ProviderFor(DefaultPermissionModeController)
final defaultPermissionModeControllerProvider =
    DefaultPermissionModeControllerProvider._();

/// 新建会话的默认权限模式：默认审批，修改后持久化到 shared_preferences。
final class DefaultPermissionModeControllerProvider
    extends $NotifierProvider<DefaultPermissionModeController, PermissionMode> {
  /// 新建会话的默认权限模式：默认审批，修改后持久化到 shared_preferences。
  DefaultPermissionModeControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'defaultPermissionModeControllerProvider',
        isAutoDispose: false,
        dependencies: <ProviderOrFamily>[settingsStorageProvider],
        $allTransitiveDependencies: <ProviderOrFamily>[
          DefaultPermissionModeControllerProvider.$allTransitiveDependencies0,
          DefaultPermissionModeControllerProvider.$allTransitiveDependencies1,
        ],
      );

  static final $allTransitiveDependencies0 = settingsStorageProvider;
  static final $allTransitiveDependencies1 =
      SettingsStorageProvider.$allTransitiveDependencies0;

  @override
  String debugGetCreateSourceHash() => _$defaultPermissionModeControllerHash();

  @$internal
  @override
  DefaultPermissionModeController create() => DefaultPermissionModeController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(PermissionMode value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<PermissionMode>(value),
    );
  }
}

String _$defaultPermissionModeControllerHash() =>
    r'473e00b47b51914b32182e23c3c0da0e90366eac';

/// 新建会话的默认权限模式：默认审批，修改后持久化到 shared_preferences。

abstract class _$DefaultPermissionModeController
    extends $Notifier<PermissionMode> {
  PermissionMode build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<PermissionMode, PermissionMode>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<PermissionMode, PermissionMode>,
              PermissionMode,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
