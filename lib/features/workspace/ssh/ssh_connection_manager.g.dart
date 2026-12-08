// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'ssh_connection_manager.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(sshConnectionManager)
final sshConnectionManagerProvider = SshConnectionManagerProvider._();

final class SshConnectionManagerProvider
    extends
        $FunctionalProvider<
          SshConnectionManager,
          SshConnectionManager,
          SshConnectionManager
        >
    with $Provider<SshConnectionManager> {
  SshConnectionManagerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'sshConnectionManagerProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$sshConnectionManagerHash();

  @$internal
  @override
  $ProviderElement<SshConnectionManager> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  SshConnectionManager create(Ref ref) {
    return sshConnectionManager(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(SshConnectionManager value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<SshConnectionManager>(value),
    );
  }
}

String _$sshConnectionManagerHash() =>
    r'9912dcb40b35c4cdd86282adba35981c85504ca5';
