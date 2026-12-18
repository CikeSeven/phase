// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'memory_consolidation_repository.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(memoryConsolidationRepository)
final memoryConsolidationRepositoryProvider =
    MemoryConsolidationRepositoryProvider._();

final class MemoryConsolidationRepositoryProvider
    extends
        $FunctionalProvider<
          AsyncValue<MemoryConsolidationRepository>,
          MemoryConsolidationRepository,
          FutureOr<MemoryConsolidationRepository>
        >
    with
        $FutureModifier<MemoryConsolidationRepository>,
        $FutureProvider<MemoryConsolidationRepository> {
  MemoryConsolidationRepositoryProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'memoryConsolidationRepositoryProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$memoryConsolidationRepositoryHash();

  @$internal
  @override
  $FutureProviderElement<MemoryConsolidationRepository> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<MemoryConsolidationRepository> create(Ref ref) {
    return memoryConsolidationRepository(ref);
  }
}

String _$memoryConsolidationRepositoryHash() =>
    r'24e3de92153a152fa56ac6080584b0f56650015d';

@ProviderFor(consolidationJobs)
final consolidationJobsProvider = ConsolidationJobsProvider._();

final class ConsolidationJobsProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<MemoryConsolidationJob>>,
          List<MemoryConsolidationJob>,
          Stream<List<MemoryConsolidationJob>>
        >
    with
        $FutureModifier<List<MemoryConsolidationJob>>,
        $StreamProvider<List<MemoryConsolidationJob>> {
  ConsolidationJobsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'consolidationJobsProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$consolidationJobsHash();

  @$internal
  @override
  $StreamProviderElement<List<MemoryConsolidationJob>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<List<MemoryConsolidationJob>> create(Ref ref) {
    return consolidationJobs(ref);
  }
}

String _$consolidationJobsHash() => r'a7d469199d1d71a3003eb59f9c5a6f4003ba417e';

@ProviderFor(memoryConsolidationStats)
final memoryConsolidationStatsProvider = MemoryConsolidationStatsProvider._();

final class MemoryConsolidationStatsProvider
    extends
        $FunctionalProvider<
          AsyncValue<MemoryConsolidationStats>,
          MemoryConsolidationStats,
          FutureOr<MemoryConsolidationStats>
        >
    with
        $FutureModifier<MemoryConsolidationStats>,
        $FutureProvider<MemoryConsolidationStats> {
  MemoryConsolidationStatsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'memoryConsolidationStatsProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$memoryConsolidationStatsHash();

  @$internal
  @override
  $FutureProviderElement<MemoryConsolidationStats> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<MemoryConsolidationStats> create(Ref ref) {
    return memoryConsolidationStats(ref);
  }
}

String _$memoryConsolidationStatsHash() =>
    r'5001c1e737cebb413ed2a91d660a4e2ef6eaf157';
