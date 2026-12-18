// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'context_preview.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(contextPreview)
final contextPreviewProvider = ContextPreviewFamily._();

final class ContextPreviewProvider
    extends
        $FunctionalProvider<
          AsyncValue<ContextBuild?>,
          ContextBuild?,
          FutureOr<ContextBuild?>
        >
    with $FutureModifier<ContextBuild?>, $FutureProvider<ContextBuild?> {
  ContextPreviewProvider._({
    required ContextPreviewFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'contextPreviewProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  static final $allTransitiveDependencies0 = chatControllerProvider;
  static final $allTransitiveDependencies1 =
      ChatControllerProvider.$allTransitiveDependencies0;
  static final $allTransitiveDependencies2 =
      ChatControllerProvider.$allTransitiveDependencies1;
  static final $allTransitiveDependencies3 =
      ChatControllerProvider.$allTransitiveDependencies2;
  static final $allTransitiveDependencies4 =
      ChatControllerProvider.$allTransitiveDependencies3;
  static final $allTransitiveDependencies5 =
      ChatControllerProvider.$allTransitiveDependencies4;
  static final $allTransitiveDependencies6 =
      ChatControllerProvider.$allTransitiveDependencies5;
  static final $allTransitiveDependencies7 =
      ChatControllerProvider.$allTransitiveDependencies6;
  static final $allTransitiveDependencies8 =
      ChatControllerProvider.$allTransitiveDependencies7;
  static final $allTransitiveDependencies9 =
      ChatControllerProvider.$allTransitiveDependencies8;
  static final $allTransitiveDependencies10 =
      ChatControllerProvider.$allTransitiveDependencies9;
  static final $allTransitiveDependencies11 =
      ChatControllerProvider.$allTransitiveDependencies10;
  static final $allTransitiveDependencies12 =
      ChatControllerProvider.$allTransitiveDependencies11;
  static final $allTransitiveDependencies13 =
      ChatControllerProvider.$allTransitiveDependencies12;
  static final $allTransitiveDependencies14 =
      ChatControllerProvider.$allTransitiveDependencies13;
  static final $allTransitiveDependencies15 =
      ChatControllerProvider.$allTransitiveDependencies14;
  static final $allTransitiveDependencies16 =
      ChatControllerProvider.$allTransitiveDependencies15;
  static final $allTransitiveDependencies17 =
      ChatControllerProvider.$allTransitiveDependencies16;
  static final $allTransitiveDependencies18 =
      ChatControllerProvider.$allTransitiveDependencies17;
  static final $allTransitiveDependencies19 =
      ChatControllerProvider.$allTransitiveDependencies18;
  static final $allTransitiveDependencies20 =
      ChatControllerProvider.$allTransitiveDependencies19;
  static final $allTransitiveDependencies21 =
      ChatControllerProvider.$allTransitiveDependencies20;
  static final $allTransitiveDependencies22 =
      ChatControllerProvider.$allTransitiveDependencies21;
  static final $allTransitiveDependencies23 =
      ChatControllerProvider.$allTransitiveDependencies22;
  static final $allTransitiveDependencies24 =
      ChatControllerProvider.$allTransitiveDependencies23;
  static final $allTransitiveDependencies25 =
      ChatControllerProvider.$allTransitiveDependencies24;
  static final $allTransitiveDependencies26 = conversationPermissionsProvider;
  static final $allTransitiveDependencies27 = conversationModeProvider;
  static final $allTransitiveDependencies28 = webSearchControllerProvider;

  @override
  String debugGetCreateSourceHash() => _$contextPreviewHash();

  @override
  String toString() {
    return r'contextPreviewProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $FutureProviderElement<ContextBuild?> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<ContextBuild?> create(Ref ref) {
    final argument = this.argument as String;
    return contextPreview(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is ContextPreviewProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$contextPreviewHash() => r'edc860b1aea96f13f0578a561451998c46f96ea2';

final class ContextPreviewFamily extends $Family
    with $FunctionalFamilyOverride<FutureOr<ContextBuild?>, String> {
  ContextPreviewFamily._()
    : super(
        retry: null,
        name: r'contextPreviewProvider',
        dependencies: <ProviderOrFamily>[
          chatControllerProvider,
          modelSelectionProvider,
          currentAssistantProvider,
          activeConversationProvider,
          conversationThreadProvider,
          conversationPermissionsProvider,
          conversationModeProvider,
          modelCatalogProvider,
          webSearchControllerProvider,
          chatContextCoordinatorProvider,
        ],
        $allTransitiveDependencies: <ProviderOrFamily>{
          ContextPreviewProvider.$allTransitiveDependencies0,
          ContextPreviewProvider.$allTransitiveDependencies1,
          ContextPreviewProvider.$allTransitiveDependencies2,
          ContextPreviewProvider.$allTransitiveDependencies3,
          ContextPreviewProvider.$allTransitiveDependencies4,
          ContextPreviewProvider.$allTransitiveDependencies5,
          ContextPreviewProvider.$allTransitiveDependencies6,
          ContextPreviewProvider.$allTransitiveDependencies7,
          ContextPreviewProvider.$allTransitiveDependencies8,
          ContextPreviewProvider.$allTransitiveDependencies9,
          ContextPreviewProvider.$allTransitiveDependencies10,
          ContextPreviewProvider.$allTransitiveDependencies11,
          ContextPreviewProvider.$allTransitiveDependencies12,
          ContextPreviewProvider.$allTransitiveDependencies13,
          ContextPreviewProvider.$allTransitiveDependencies14,
          ContextPreviewProvider.$allTransitiveDependencies15,
          ContextPreviewProvider.$allTransitiveDependencies16,
          ContextPreviewProvider.$allTransitiveDependencies17,
          ContextPreviewProvider.$allTransitiveDependencies18,
          ContextPreviewProvider.$allTransitiveDependencies19,
          ContextPreviewProvider.$allTransitiveDependencies20,
          ContextPreviewProvider.$allTransitiveDependencies21,
          ContextPreviewProvider.$allTransitiveDependencies22,
          ContextPreviewProvider.$allTransitiveDependencies23,
          ContextPreviewProvider.$allTransitiveDependencies24,
          ContextPreviewProvider.$allTransitiveDependencies25,
          ContextPreviewProvider.$allTransitiveDependencies26,
          ContextPreviewProvider.$allTransitiveDependencies27,
          ContextPreviewProvider.$allTransitiveDependencies28,
        },
        isAutoDispose: true,
      );

  ContextPreviewProvider call(String conversationId) =>
      ContextPreviewProvider._(argument: conversationId, from: this);

  @override
  String toString() => r'contextPreviewProvider';
}
