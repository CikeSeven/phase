// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'input_text_animation_controller.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 聊天输入框文字输入与删除动效开关：默认开启，修改后持久化到 shared_preferences。

@ProviderFor(InputTextAnimationController)
final inputTextAnimationControllerProvider =
    InputTextAnimationControllerProvider._();

/// 聊天输入框文字输入与删除动效开关：默认开启，修改后持久化到 shared_preferences。
final class InputTextAnimationControllerProvider
    extends $NotifierProvider<InputTextAnimationController, bool> {
  /// 聊天输入框文字输入与删除动效开关：默认开启，修改后持久化到 shared_preferences。
  InputTextAnimationControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'inputTextAnimationControllerProvider',
        isAutoDispose: false,
        dependencies: <ProviderOrFamily>[settingsStorageProvider],
        $allTransitiveDependencies: <ProviderOrFamily>[
          InputTextAnimationControllerProvider.$allTransitiveDependencies0,
          InputTextAnimationControllerProvider.$allTransitiveDependencies1,
        ],
      );

  static final $allTransitiveDependencies0 = settingsStorageProvider;
  static final $allTransitiveDependencies1 =
      SettingsStorageProvider.$allTransitiveDependencies0;

  @override
  String debugGetCreateSourceHash() => _$inputTextAnimationControllerHash();

  @$internal
  @override
  InputTextAnimationController create() => InputTextAnimationController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(bool value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<bool>(value),
    );
  }
}

String _$inputTextAnimationControllerHash() =>
    r'eb08f6e96d76bb067107607d1ba07093a2a66bbf';

/// 聊天输入框文字输入与删除动效开关：默认开启，修改后持久化到 shared_preferences。

abstract class _$InputTextAnimationController extends $Notifier<bool> {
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
