// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'composer_draft_repository.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(composerDraftRepository)
final composerDraftRepositoryProvider = ComposerDraftRepositoryProvider._();

final class ComposerDraftRepositoryProvider
    extends
        $FunctionalProvider<
          AsyncValue<ComposerDraftRepository>,
          ComposerDraftRepository,
          FutureOr<ComposerDraftRepository>
        >
    with
        $FutureModifier<ComposerDraftRepository>,
        $FutureProvider<ComposerDraftRepository> {
  ComposerDraftRepositoryProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'composerDraftRepositoryProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$composerDraftRepositoryHash();

  @$internal
  @override
  $FutureProviderElement<ComposerDraftRepository> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<ComposerDraftRepository> create(Ref ref) {
    return composerDraftRepository(ref);
  }
}

String _$composerDraftRepositoryHash() =>
    r'b31ebb7725574c5a1b089d249218d2a29b0d508f';
