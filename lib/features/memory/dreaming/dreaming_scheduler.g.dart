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
          secureKeyStorageProvider,
          aiProviderFactoryProvider,
        ],
        $allTransitiveDependencies: <ProviderOrFamily>[
          MemoryConsolidatorProvider.$allTransitiveDependencies0,
          MemoryConsolidatorProvider.$allTransitiveDependencies1,
        ],
      );

  static final $allTransitiveDependencies0 = secureKeyStorageProvider;
  static final $allTransitiveDependencies1 = aiProviderFactoryProvider;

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
    r'd15c44b85db10dda985e230c66dcc79210d9ddba';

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
        $allTransitiveDependencies: <ProviderOrFamily>[
          DreamingSchedulerProvider.$allTransitiveDependencies0,
          DreamingSchedulerProvider.$allTransitiveDependencies1,
          DreamingSchedulerProvider.$allTransitiveDependencies2,
        ],
      );

  static final $allTransitiveDependencies0 = memoryConsolidatorProvider;
  static final $allTransitiveDependencies1 =
      MemoryConsolidatorProvider.$allTransitiveDependencies0;
  static final $allTransitiveDependencies2 =
      MemoryConsolidatorProvider.$allTransitiveDependencies1;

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

String _$dreamingSchedulerHash() => r'6e25bfcb4934ab16798d170f7abf751e67838d66';
