// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'generated_ui_repository.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(generatedUiRepository)
final generatedUiRepositoryProvider = GeneratedUiRepositoryProvider._();

final class GeneratedUiRepositoryProvider
    extends
        $FunctionalProvider<
          AsyncValue<GeneratedUiRepository>,
          GeneratedUiRepository,
          FutureOr<GeneratedUiRepository>
        >
    with
        $FutureModifier<GeneratedUiRepository>,
        $FutureProvider<GeneratedUiRepository> {
  GeneratedUiRepositoryProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'generatedUiRepositoryProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$generatedUiRepositoryHash();

  @$internal
  @override
  $FutureProviderElement<GeneratedUiRepository> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<GeneratedUiRepository> create(Ref ref) {
    return generatedUiRepository(ref);
  }
}

String _$generatedUiRepositoryHash() =>
    r'c1c7b0f56caef72c985bb967ffac8b6bd18023ca';

@ProviderFor(conversationUiStates)
final conversationUiStatesProvider = ConversationUiStatesFamily._();

final class ConversationUiStatesProvider
    extends
        $FunctionalProvider<
          AsyncValue<Map<String, GeneratedUiStateRecord>>,
          Map<String, GeneratedUiStateRecord>,
          Stream<Map<String, GeneratedUiStateRecord>>
        >
    with
        $FutureModifier<Map<String, GeneratedUiStateRecord>>,
        $StreamProvider<Map<String, GeneratedUiStateRecord>> {
  ConversationUiStatesProvider._({
    required ConversationUiStatesFamily super.from,
    required (String, {String branchScopeKey}) super.argument,
  }) : super(
         retry: null,
         name: r'conversationUiStatesProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$conversationUiStatesHash();

  @override
  String toString() {
    return r'conversationUiStatesProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $StreamProviderElement<Map<String, GeneratedUiStateRecord>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<Map<String, GeneratedUiStateRecord>> create(Ref ref) {
    final argument = this.argument as (String, {String branchScopeKey});
    return conversationUiStates(
      ref,
      argument.$1,
      branchScopeKey: argument.branchScopeKey,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ConversationUiStatesProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$conversationUiStatesHash() =>
    r'59ac2c3ff83891031e7b62474899b8fa9f82db10';

final class ConversationUiStatesFamily extends $Family
    with
        $FunctionalFamilyOverride<
          Stream<Map<String, GeneratedUiStateRecord>>,
          (String, {String branchScopeKey})
        > {
  ConversationUiStatesFamily._()
    : super(
        retry: null,
        name: r'conversationUiStatesProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  ConversationUiStatesProvider call(
    String conversationId, {
    String branchScopeKey = '',
  }) => ConversationUiStatesProvider._(
    argument: (conversationId, branchScopeKey: branchScopeKey),
    from: this,
  );

  @override
  String toString() => r'conversationUiStatesProvider';
}
