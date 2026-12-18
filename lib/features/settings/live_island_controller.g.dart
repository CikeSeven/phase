// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'live_island_controller.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 灵动岛（Android 16+ 实时动态）应用内开关：默认开启，变更后同步持久化与原生宿主。

@ProviderFor(LiveIslandController)
final liveIslandControllerProvider = LiveIslandControllerProvider._();

/// 灵动岛（Android 16+ 实时动态）应用内开关：默认开启，变更后同步持久化与原生宿主。
final class LiveIslandControllerProvider
    extends $NotifierProvider<LiveIslandController, bool> {
  /// 灵动岛（Android 16+ 实时动态）应用内开关：默认开启，变更后同步持久化与原生宿主。
  LiveIslandControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'liveIslandControllerProvider',
        isAutoDispose: false,
        dependencies: <ProviderOrFamily>[settingsStorageProvider],
        $allTransitiveDependencies: <ProviderOrFamily>[
          LiveIslandControllerProvider.$allTransitiveDependencies0,
          LiveIslandControllerProvider.$allTransitiveDependencies1,
        ],
      );

  static final $allTransitiveDependencies0 = settingsStorageProvider;
  static final $allTransitiveDependencies1 =
      SettingsStorageProvider.$allTransitiveDependencies0;

  @override
  String debugGetCreateSourceHash() => _$liveIslandControllerHash();

  @$internal
  @override
  LiveIslandController create() => LiveIslandController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(bool value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<bool>(value),
    );
  }
}

String _$liveIslandControllerHash() =>
    r'f84e5005963d4e672ddffb66de897cd3cacbe702';

/// 灵动岛（Android 16+ 实时动态）应用内开关：默认开启，变更后同步持久化与原生宿主。

abstract class _$LiveIslandController extends $Notifier<bool> {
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
