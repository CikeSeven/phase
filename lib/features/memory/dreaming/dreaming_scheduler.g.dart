// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'dreaming_scheduler.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(memoryConsolidator)
final memoryConsolidatorProvider = MemoryConsolidatorProvider._();

final class MemoryConsolidatorProvider
    extends
        $FunctionalProvider<
          AsyncValue<MemoryConsolidator>,
          MemoryConsolidator,
          FutureOr<MemoryConsolidator>
        >
    with
        $FutureModifier<MemoryConsolidator>,
        $FutureProvider<MemoryConsolidator> {
  MemoryConsolidatorProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'memoryConsolidatorProvider',
        isAutoDispose: false,
        dependencies: <ProviderOrFamily>[
          settingsStorageProvider,
          modelCatalogProvider,
          memoryEmbeddingServiceProvider,
        ],
        $allTransitiveDependencies: <ProviderOrFamily>{
          MemoryConsolidatorProvider.$allTransitiveDependencies0,
          MemoryConsolidatorProvider.$allTransitiveDependencies1,
          MemoryConsolidatorProvider.$allTransitiveDependencies2,
          MemoryConsolidatorProvider.$allTransitiveDependencies3,
          MemoryConsolidatorProvider.$allTransitiveDependencies4,
        },
      );

  static final $allTransitiveDependencies0 = settingsStorageProvider;
  static final $allTransitiveDependencies1 =
      SettingsStorageProvider.$allTransitiveDependencies0;
  static final $allTransitiveDependencies2 = modelCatalogProvider;
  static final $allTransitiveDependencies3 =
      ModelCatalogProvider.$allTransitiveDependencies0;
  static final $allTransitiveDependencies4 = memoryEmbeddingServiceProvider;

  @override
  String debugGetCreateSourceHash() => _$memoryConsolidatorHash();

  @$internal
  @override
  $FutureProviderElement<MemoryConsolidator> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<MemoryConsolidator> create(Ref ref) {
    return memoryConsolidator(ref);
  }
}

String _$memoryConsolidatorHash() =>
    r'f66388bf6606d64d6e5bdc268ff277a61b5f5599';

/// 进程内记忆整理运行态计数（与数据库 `runningJobs` 共同驱动全局「正在整理」展示，脱离单页生命周期）。

@ProviderFor(DreamingRunActivity)
final dreamingRunActivityProvider = DreamingRunActivityProvider._();

/// 进程内记忆整理运行态计数（与数据库 `runningJobs` 共同驱动全局「正在整理」展示，脱离单页生命周期）。
final class DreamingRunActivityProvider
    extends $NotifierProvider<DreamingRunActivity, int> {
  /// 进程内记忆整理运行态计数（与数据库 `runningJobs` 共同驱动全局「正在整理」展示，脱离单页生命周期）。
  DreamingRunActivityProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'dreamingRunActivityProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$dreamingRunActivityHash();

  @$internal
  @override
  DreamingRunActivity create() => DreamingRunActivity();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(int value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<int>(value),
    );
  }
}

String _$dreamingRunActivityHash() =>
    r'bec279d77c8f200620fe5164233da649220f08a1';

/// 进程内记忆整理运行态计数（与数据库 `runningJobs` 共同驱动全局「正在整理」展示，脱离单页生命周期）。

abstract class _$DreamingRunActivity extends $Notifier<int> {
  int build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<int, int>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<int, int>,
              int,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

/// 当前是否存在进行中的记忆整理（进程内手动/自动运行或数据库 `running` 任务）。

@ProviderFor(isDreamingRunning)
final isDreamingRunningProvider = IsDreamingRunningProvider._();

/// 当前是否存在进行中的记忆整理（进程内手动/自动运行或数据库 `running` 任务）。

final class IsDreamingRunningProvider
    extends $FunctionalProvider<bool, bool, bool>
    with $Provider<bool> {
  /// 当前是否存在进行中的记忆整理（进程内手动/自动运行或数据库 `running` 任务）。
  IsDreamingRunningProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'isDreamingRunningProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$isDreamingRunningHash();

  @$internal
  @override
  $ProviderElement<bool> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  bool create(Ref ref) {
    return isDreamingRunning(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(bool value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<bool>(value),
    );
  }
}

String _$isDreamingRunningHash() => r'7a6b42f2dbec2d262d3bf64a3cd9390c32dc2509';

@ProviderFor(dreamingScheduler)
final dreamingSchedulerProvider = DreamingSchedulerProvider._();

final class DreamingSchedulerProvider
    extends
        $FunctionalProvider<
          AsyncValue<DreamingScheduler>,
          DreamingScheduler,
          FutureOr<DreamingScheduler>
        >
    with
        $FutureModifier<DreamingScheduler>,
        $FutureProvider<DreamingScheduler> {
  DreamingSchedulerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'dreamingSchedulerProvider',
        isAutoDispose: false,
        dependencies: <ProviderOrFamily>[memoryConsolidatorProvider],
        $allTransitiveDependencies: <ProviderOrFamily>{
          DreamingSchedulerProvider.$allTransitiveDependencies0,
          DreamingSchedulerProvider.$allTransitiveDependencies1,
          DreamingSchedulerProvider.$allTransitiveDependencies2,
          DreamingSchedulerProvider.$allTransitiveDependencies3,
          DreamingSchedulerProvider.$allTransitiveDependencies4,
          DreamingSchedulerProvider.$allTransitiveDependencies5,
        },
      );

  static final $allTransitiveDependencies0 = memoryConsolidatorProvider;
  static final $allTransitiveDependencies1 =
      MemoryConsolidatorProvider.$allTransitiveDependencies0;
  static final $allTransitiveDependencies2 =
      MemoryConsolidatorProvider.$allTransitiveDependencies1;
  static final $allTransitiveDependencies3 =
      MemoryConsolidatorProvider.$allTransitiveDependencies2;
  static final $allTransitiveDependencies4 =
      MemoryConsolidatorProvider.$allTransitiveDependencies3;
  static final $allTransitiveDependencies5 =
      MemoryConsolidatorProvider.$allTransitiveDependencies4;

  @override
  String debugGetCreateSourceHash() => _$dreamingSchedulerHash();

  @$internal
  @override
  $FutureProviderElement<DreamingScheduler> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<DreamingScheduler> create(Ref ref) {
    return dreamingScheduler(ref);
  }
}

String _$dreamingSchedulerHash() => r'd1e6f246866eef449d599c4d8cea9601273a0d85';
