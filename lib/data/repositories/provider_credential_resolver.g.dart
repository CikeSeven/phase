// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'provider_credential_resolver.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(providerCredentialResolver)
final providerCredentialResolverProvider =
    ProviderCredentialResolverProvider._();

final class ProviderCredentialResolverProvider
    extends
        $FunctionalProvider<
          ProviderCredentialResolver,
          ProviderCredentialResolver,
          ProviderCredentialResolver
        >
    with $Provider<ProviderCredentialResolver> {
  ProviderCredentialResolverProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'providerCredentialResolverProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$providerCredentialResolverHash();

  @$internal
  @override
  $ProviderElement<ProviderCredentialResolver> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  ProviderCredentialResolver create(Ref ref) {
    return providerCredentialResolver(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(ProviderCredentialResolver value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<ProviderCredentialResolver>(value),
    );
  }
}

String _$providerCredentialResolverHash() =>
    r'35d894cca19fd3081eacee1744909f7dfcf52819';
