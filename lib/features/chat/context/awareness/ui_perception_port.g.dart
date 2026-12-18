// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'ui_perception_port.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(uiPerceptionContextProvider)
final uiPerceptionContextProviderProvider =
    UiPerceptionContextProviderProvider._();

final class UiPerceptionContextProviderProvider
    extends
        $FunctionalProvider<
          UiPerceptionContextProvider,
          UiPerceptionContextProvider,
          UiPerceptionContextProvider
        >
    with $Provider<UiPerceptionContextProvider> {
  UiPerceptionContextProviderProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'uiPerceptionContextProviderProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$uiPerceptionContextProviderHash();

  @$internal
  @override
  $ProviderElement<UiPerceptionContextProvider> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  UiPerceptionContextProvider create(Ref ref) {
    return uiPerceptionContextProvider(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(UiPerceptionContextProvider value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<UiPerceptionContextProvider>(value),
    );
  }
}

String _$uiPerceptionContextProviderHash() =>
    r'6ae420c373fe7584af6b2f7e87e2318564846f9f';
