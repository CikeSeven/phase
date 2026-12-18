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

@ProviderFor(consolidationJob)
final consolidationJobProvider = ConsolidationJobFamily._();

final class ConsolidationJobProvider
    extends
        $FunctionalProvider<
          AsyncValue<MemoryConsolidationJob?>,
          MemoryConsolidationJob?,
          Stream<MemoryConsolidationJob?>
        >
    with
        $FutureModifier<MemoryConsolidationJob?>,
        $StreamProvider<MemoryConsolidationJob?> {
  ConsolidationJobProvider._({
    required ConsolidationJobFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'consolidationJobProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$consolidationJobHash();

  @override
  String toString() {
    return r'consolidationJobProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $StreamProviderElement<MemoryConsolidationJob?> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<MemoryConsolidationJob?> create(Ref ref) {
    final argument = this.argument as String;
    return consolidationJob(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is ConsolidationJobProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$consolidationJobHash() => r'804435b83c8fbe44fca40a2f92b18af01f8768c6';

final class ConsolidationJobFamily extends $Family
    with $FunctionalFamilyOverride<Stream<MemoryConsolidationJob?>, String> {
  ConsolidationJobFamily._()
    : super(
        retry: null,
        name: r'consolidationJobProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  ConsolidationJobProvider call(String jobId) =>
      ConsolidationJobProvider._(argument: jobId, from: this);

  @override
  String toString() => r'consolidationJobProvider';
}

@ProviderFor(awaitingApprovalConsolidationJobs)
final awaitingApprovalConsolidationJobsProvider =
    AwaitingApprovalConsolidationJobsProvider._();

final class AwaitingApprovalConsolidationJobsProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<MemoryConsolidationJob>>,
          List<MemoryConsolidationJob>,
          Stream<List<MemoryConsolidationJob>>
        >
    with
        $FutureModifier<List<MemoryConsolidationJob>>,
        $StreamProvider<List<MemoryConsolidationJob>> {
  AwaitingApprovalConsolidationJobsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'awaitingApprovalConsolidationJobsProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() =>
      _$awaitingApprovalConsolidationJobsHash();

  @$internal
  @override
  $StreamProviderElement<List<MemoryConsolidationJob>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<List<MemoryConsolidationJob>> create(Ref ref) {
    return awaitingApprovalConsolidationJobs(ref);
  }
}

String _$awaitingApprovalConsolidationJobsHash() =>
    r'590e42a4225d469eb2aff68f669c9bc14b48d447';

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
    r'e652309fa3cfdca08889d5ed30e849f7f7b9ec98';
