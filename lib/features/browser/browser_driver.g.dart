// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'browser_driver.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(browserDriver)
final browserDriverProvider = BrowserDriverProvider._();

final class BrowserDriverProvider
    extends $FunctionalProvider<BrowserDriver, BrowserDriver, BrowserDriver>
    with $Provider<BrowserDriver> {
  BrowserDriverProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'browserDriverProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$browserDriverHash();

  @$internal
  @override
  $ProviderElement<BrowserDriver> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  BrowserDriver create(Ref ref) {
    return browserDriver(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(BrowserDriver value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<BrowserDriver>(value),
    );
  }
}

String _$browserDriverHash() => r'11d02c41a69796b76b623cd0ae44b772e4d5bc75';
