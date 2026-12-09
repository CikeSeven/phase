// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'virtual_display_driver.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(virtualDisplayDriver)
final virtualDisplayDriverProvider = VirtualDisplayDriverProvider._();

final class VirtualDisplayDriverProvider
    extends
        $FunctionalProvider<
          VirtualDisplayDriver,
          VirtualDisplayDriver,
          VirtualDisplayDriver
        >
    with $Provider<VirtualDisplayDriver> {
  VirtualDisplayDriverProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'virtualDisplayDriverProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$virtualDisplayDriverHash();

  @$internal
  @override
  $ProviderElement<VirtualDisplayDriver> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  VirtualDisplayDriver create(Ref ref) {
    return virtualDisplayDriver(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(VirtualDisplayDriver value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<VirtualDisplayDriver>(value),
    );
  }
}

String _$virtualDisplayDriverHash() =>
    r'16ad1891d245638cc80530d6f2b0572e8e478db7';
