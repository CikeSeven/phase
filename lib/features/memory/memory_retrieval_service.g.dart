// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'memory_retrieval_service.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(memoryRetrievalService)
final memoryRetrievalServiceProvider = MemoryRetrievalServiceProvider._();

final class MemoryRetrievalServiceProvider
    extends
        $FunctionalProvider<
          AsyncValue<MemoryRetrievalService>,
          MemoryRetrievalService,
          FutureOr<MemoryRetrievalService>
        >
    with
        $FutureModifier<MemoryRetrievalService>,
        $FutureProvider<MemoryRetrievalService> {
  MemoryRetrievalServiceProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'memoryRetrievalServiceProvider',
        isAutoDispose: false,
        dependencies: <ProviderOrFamily>[memoryEmbeddingServiceProvider],
        $allTransitiveDependencies: <ProviderOrFamily>{
          MemoryRetrievalServiceProvider.$allTransitiveDependencies0,
          MemoryRetrievalServiceProvider.$allTransitiveDependencies1,
          MemoryRetrievalServiceProvider.$allTransitiveDependencies2,
          MemoryRetrievalServiceProvider.$allTransitiveDependencies3,
          MemoryRetrievalServiceProvider.$allTransitiveDependencies4,
        },
      );

  static final $allTransitiveDependencies0 = memoryEmbeddingServiceProvider;
  static final $allTransitiveDependencies1 =
      MemoryEmbeddingServiceProvider.$allTransitiveDependencies0;
  static final $allTransitiveDependencies2 =
      MemoryEmbeddingServiceProvider.$allTransitiveDependencies1;
  static final $allTransitiveDependencies3 =
      MemoryEmbeddingServiceProvider.$allTransitiveDependencies2;
  static final $allTransitiveDependencies4 =
      MemoryEmbeddingServiceProvider.$allTransitiveDependencies3;

  @override
  String debugGetCreateSourceHash() => _$memoryRetrievalServiceHash();

  @$internal
  @override
  $FutureProviderElement<MemoryRetrievalService> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<MemoryRetrievalService> create(Ref ref) {
    return memoryRetrievalService(ref);
  }
}

String _$memoryRetrievalServiceHash() =>
    r'53c23047394f71cb944ac21f8b7b6319e7f6054c';
