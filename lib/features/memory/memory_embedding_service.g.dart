// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'memory_embedding_service.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(memoryEmbeddingService)
final memoryEmbeddingServiceProvider = MemoryEmbeddingServiceProvider._();

final class MemoryEmbeddingServiceProvider
    extends
        $FunctionalProvider<
          AsyncValue<MemoryEmbeddingService>,
          MemoryEmbeddingService,
          FutureOr<MemoryEmbeddingService>
        >
    with
        $FutureModifier<MemoryEmbeddingService>,
        $FutureProvider<MemoryEmbeddingService> {
  MemoryEmbeddingServiceProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'memoryEmbeddingServiceProvider',
        isAutoDispose: false,
        dependencies: <ProviderOrFamily>[
          settingsStorageProvider,
          modelCatalogProvider,
        ],
        $allTransitiveDependencies: <ProviderOrFamily>{
          MemoryEmbeddingServiceProvider.$allTransitiveDependencies0,
          MemoryEmbeddingServiceProvider.$allTransitiveDependencies1,
          MemoryEmbeddingServiceProvider.$allTransitiveDependencies2,
          MemoryEmbeddingServiceProvider.$allTransitiveDependencies3,
        },
      );

  static final $allTransitiveDependencies0 = settingsStorageProvider;
  static final $allTransitiveDependencies1 =
      SettingsStorageProvider.$allTransitiveDependencies0;
  static final $allTransitiveDependencies2 = modelCatalogProvider;
  static final $allTransitiveDependencies3 =
      ModelCatalogProvider.$allTransitiveDependencies0;

  @override
  String debugGetCreateSourceHash() => _$memoryEmbeddingServiceHash();

  @$internal
  @override
  $FutureProviderElement<MemoryEmbeddingService> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<MemoryEmbeddingService> create(Ref ref) {
    return memoryEmbeddingService(ref);
  }
}

String _$memoryEmbeddingServiceHash() =>
    r'50d5a63414182e0bb5c0f636aee1ee843a5e4f0b';
