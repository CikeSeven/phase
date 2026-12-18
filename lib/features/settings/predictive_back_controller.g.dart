// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'predictive_back_controller.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 设置与助手页预测性返回预览开关：默认关闭（保持松手后水平退出），
/// 开启后恢复跟手缩略预览与向右滑出，修改后持久化到 shared_preferences。

@ProviderFor(SettingsPredictiveBackController)
final settingsPredictiveBackControllerProvider =
    SettingsPredictiveBackControllerProvider._();

/// 设置与助手页预测性返回预览开关：默认关闭（保持松手后水平退出），
/// 开启后恢复跟手缩略预览与向右滑出，修改后持久化到 shared_preferences。
final class SettingsPredictiveBackControllerProvider
    extends $NotifierProvider<SettingsPredictiveBackController, bool> {
  /// 设置与助手页预测性返回预览开关：默认关闭（保持松手后水平退出），
  /// 开启后恢复跟手缩略预览与向右滑出，修改后持久化到 shared_preferences。
  SettingsPredictiveBackControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'settingsPredictiveBackControllerProvider',
        isAutoDispose: false,
        dependencies: <ProviderOrFamily>[settingsStorageProvider],
        $allTransitiveDependencies: <ProviderOrFamily>[
          SettingsPredictiveBackControllerProvider.$allTransitiveDependencies0,
          SettingsPredictiveBackControllerProvider.$allTransitiveDependencies1,
        ],
      );

  static final $allTransitiveDependencies0 = settingsStorageProvider;
  static final $allTransitiveDependencies1 =
      SettingsStorageProvider.$allTransitiveDependencies0;

  @override
  String debugGetCreateSourceHash() => _$settingsPredictiveBackControllerHash();

  @$internal
  @override
  SettingsPredictiveBackController create() =>
      SettingsPredictiveBackController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(bool value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<bool>(value),
    );
  }
}

String _$settingsPredictiveBackControllerHash() =>
    r'c0959b9755e4387406e700ced3e4af2a65a14f08';

/// 设置与助手页预测性返回预览开关：默认关闭（保持松手后水平退出），
/// 开启后恢复跟手缩略预览与向右滑出，修改后持久化到 shared_preferences。

abstract class _$SettingsPredictiveBackController extends $Notifier<bool> {
  bool build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<bool, bool>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<bool, bool>,
              bool,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
