// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'generation_speed_display_controller.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 聊天输入框生成速度（tok/s）展示开关：默认开启，修改后持久化到 shared_preferences。

@ProviderFor(GenerationSpeedDisplayController)
final generationSpeedDisplayControllerProvider =
    GenerationSpeedDisplayControllerProvider._();

/// 聊天输入框生成速度（tok/s）展示开关：默认开启，修改后持久化到 shared_preferences。
final class GenerationSpeedDisplayControllerProvider
    extends $NotifierProvider<GenerationSpeedDisplayController, bool> {
  /// 聊天输入框生成速度（tok/s）展示开关：默认开启，修改后持久化到 shared_preferences。
  GenerationSpeedDisplayControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'generationSpeedDisplayControllerProvider',
        isAutoDispose: false,
        dependencies: <ProviderOrFamily>[settingsStorageProvider],
        $allTransitiveDependencies: <ProviderOrFamily>[
          GenerationSpeedDisplayControllerProvider.$allTransitiveDependencies0,
          GenerationSpeedDisplayControllerProvider.$allTransitiveDependencies1,
        ],
      );

  static final $allTransitiveDependencies0 = settingsStorageProvider;
  static final $allTransitiveDependencies1 =
      SettingsStorageProvider.$allTransitiveDependencies0;

  @override
  String debugGetCreateSourceHash() => _$generationSpeedDisplayControllerHash();

  @$internal
  @override
  GenerationSpeedDisplayController create() =>
      GenerationSpeedDisplayController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(bool value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<bool>(value),
    );
  }
}

String _$generationSpeedDisplayControllerHash() =>
    r'a0cb3c19ca64631777e3a3a94ad68097380a4aa8';

/// 聊天输入框生成速度（tok/s）展示开关：默认开启，修改后持久化到 shared_preferences。

abstract class _$GenerationSpeedDisplayController extends $Notifier<bool> {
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
