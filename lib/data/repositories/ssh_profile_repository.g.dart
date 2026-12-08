// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'ssh_profile_repository.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(sshProfileRepository)
final sshProfileRepositoryProvider = SshProfileRepositoryProvider._();

final class SshProfileRepositoryProvider
    extends
        $FunctionalProvider<
          AsyncValue<SshProfileRepository>,
          SshProfileRepository,
          FutureOr<SshProfileRepository>
        >
    with
        $FutureModifier<SshProfileRepository>,
        $FutureProvider<SshProfileRepository> {
  SshProfileRepositoryProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'sshProfileRepositoryProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$sshProfileRepositoryHash();

  @$internal
  @override
  $FutureProviderElement<SshProfileRepository> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<SshProfileRepository> create(Ref ref) {
    return sshProfileRepository(ref);
  }
}

String _$sshProfileRepositoryHash() =>
    r'b99f25b562c13c8e80a574ac8b75760c2d39ca54';

@ProviderFor(sshProfilesStream)
final sshProfilesStreamProvider = SshProfilesStreamProvider._();

final class SshProfilesStreamProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<SshProfile>>,
          List<SshProfile>,
          Stream<List<SshProfile>>
        >
    with $FutureModifier<List<SshProfile>>, $StreamProvider<List<SshProfile>> {
  SshProfilesStreamProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'sshProfilesStreamProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$sshProfilesStreamHash();

  @$internal
  @override
  $StreamProviderElement<List<SshProfile>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<List<SshProfile>> create(Ref ref) {
    return sshProfilesStream(ref);
  }
}

String _$sshProfilesStreamHash() => r'9e89c37f977cfd4f08b36171262cfbafd93a2cae';
