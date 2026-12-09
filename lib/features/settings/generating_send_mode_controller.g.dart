// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'generating_send_mode_controller.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 消息生成期间的发送按钮模式：默认单击排队、长按引导，持久化到 shared_preferences。

@ProviderFor(GeneratingSendModeController)
final generatingSendModeControllerProvider =
    GeneratingSendModeControllerProvider._();

/// 消息生成期间的发送按钮模式：默认单击排队、长按引导，持久化到 shared_preferences。
final class GeneratingSendModeControllerProvider
    extends
        $NotifierProvider<GeneratingSendModeController, GeneratingSendMode> {
  /// 消息生成期间的发送按钮模式：默认单击排队、长按引导，持久化到 shared_preferences。
  GeneratingSendModeControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'generatingSendModeControllerProvider',
        isAutoDispose: false,
        dependencies: <ProviderOrFamily>[settingsStorageProvider],
        $allTransitiveDependencies: <ProviderOrFamily>[
          GeneratingSendModeControllerProvider.$allTransitiveDependencies0,
          GeneratingSendModeControllerProvider.$allTransitiveDependencies1,
        ],
      );

  static final $allTransitiveDependencies0 = settingsStorageProvider;
  static final $allTransitiveDependencies1 =
      SettingsStorageProvider.$allTransitiveDependencies0;

  @override
  String debugGetCreateSourceHash() => _$generatingSendModeControllerHash();

  @$internal
  @override
  GeneratingSendModeController create() => GeneratingSendModeController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(GeneratingSendMode value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<GeneratingSendMode>(value),
    );
  }
}

String _$generatingSendModeControllerHash() =>
    r'2e71ba184052933d42f36870fe76dcf22937a3a7';

/// 消息生成期间的发送按钮模式：默认单击排队、长按引导，持久化到 shared_preferences。

abstract class _$GeneratingSendModeController
    extends $Notifier<GeneratingSendMode> {
  GeneratingSendMode build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<GeneratingSendMode, GeneratingSendMode>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<GeneratingSendMode, GeneratingSendMode>,
              GeneratingSendMode,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
