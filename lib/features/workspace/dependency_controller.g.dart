// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'dependency_controller.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(DependencyController)
final dependencyControllerProvider = DependencyControllerProvider._();

final class DependencyControllerProvider
    extends $NotifierProvider<DependencyController, DependencyOperation> {
  DependencyControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'dependencyControllerProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$dependencyControllerHash();

  @$internal
  @override
  DependencyController create() => DependencyController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(DependencyOperation value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<DependencyOperation>(value),
    );
  }
}

String _$dependencyControllerHash() =>
    r'ff49cbd60d4d4249be60a00e30d30d8b54e886c8';

abstract class _$DependencyController extends $Notifier<DependencyOperation> {
  DependencyOperation build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<DependencyOperation, DependencyOperation>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<DependencyOperation, DependencyOperation>,
              DependencyOperation,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

@ProviderFor(RuntimeUpdatesController)
final runtimeUpdatesControllerProvider = RuntimeUpdatesControllerProvider._();

final class RuntimeUpdatesControllerProvider
    extends $NotifierProvider<RuntimeUpdatesController, RuntimeUpdatesState> {
  RuntimeUpdatesControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'runtimeUpdatesControllerProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$runtimeUpdatesControllerHash();

  @$internal
  @override
  RuntimeUpdatesController create() => RuntimeUpdatesController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(RuntimeUpdatesState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<RuntimeUpdatesState>(value),
    );
  }
}

String _$runtimeUpdatesControllerHash() =>
    r'a4a8a10f0a7df3d9af23b34521a5ea694f1b6233';

abstract class _$RuntimeUpdatesController
    extends $Notifier<RuntimeUpdatesState> {
  RuntimeUpdatesState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<RuntimeUpdatesState, RuntimeUpdatesState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<RuntimeUpdatesState, RuntimeUpdatesState>,
              RuntimeUpdatesState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
