// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'personalization_repository.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(personalizationRepository)
final personalizationRepositoryProvider = PersonalizationRepositoryProvider._();

final class PersonalizationRepositoryProvider
    extends
        $FunctionalProvider<
          AsyncValue<PersonalizationRepository>,
          PersonalizationRepository,
          FutureOr<PersonalizationRepository>
        >
    with
        $FutureModifier<PersonalizationRepository>,
        $FutureProvider<PersonalizationRepository> {
  PersonalizationRepositoryProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'personalizationRepositoryProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$personalizationRepositoryHash();

  @$internal
  @override
  $FutureProviderElement<PersonalizationRepository> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<PersonalizationRepository> create(Ref ref) {
    return personalizationRepository(ref);
  }
}

String _$personalizationRepositoryHash() =>
    r'73355a4a19747375ac9e5775003f357f8f81f11a';

@ProviderFor(personalizationSettings)
final personalizationSettingsProvider = PersonalizationSettingsProvider._();

final class PersonalizationSettingsProvider
    extends
        $FunctionalProvider<
          AsyncValue<GlobalPersonalizationSettings>,
          GlobalPersonalizationSettings,
          Stream<GlobalPersonalizationSettings>
        >
    with
        $FutureModifier<GlobalPersonalizationSettings>,
        $StreamProvider<GlobalPersonalizationSettings> {
  PersonalizationSettingsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'personalizationSettingsProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$personalizationSettingsHash();

  @$internal
  @override
  $StreamProviderElement<GlobalPersonalizationSettings> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<GlobalPersonalizationSettings> create(Ref ref) {
    return personalizationSettings(ref);
  }
}

String _$personalizationSettingsHash() =>
    r'f866a2e227bb402a1df8686022a5355edebea866';
