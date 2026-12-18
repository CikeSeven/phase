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
  static final $allTransitiveDependencies26 =
      ChatControllerProvider.$allTransitiveDependencies25;
  static final $allTransitiveDependencies27 =
      ChatControllerProvider.$allTransitiveDependencies26;
  static final $allTransitiveDependencies28 = conversationPermissionsProvider;
  static final $allTransitiveDependencies29 = conversationModeProvider;
  static final $allTransitiveDependencies30 = webSearchControllerProvider;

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

String _$contextPreviewHash() => r'78f54f8dd01d93614789bb8025c7653227b5cb84';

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
          ContextPreviewProvider.$allTransitiveDependencies29,
          ContextPreviewProvider.$allTransitiveDependencies30,
        },
        isAutoDispose: true,
      );

  ContextPreviewProvider call(String conversationId) =>
      ContextPreviewProvider._(argument: conversationId, from: this);

  @override
  String toString() => r'contextPreviewProvider';
}

/// 供「上下文调试 → 下一轮预览」使用的严格只读预览 Provider（不写库、不调模型、不崩预算异常）。

@ProviderFor(nextTurnContextPreview)
final nextTurnContextPreviewProvider = NextTurnContextPreviewFamily._();

/// 供「上下文调试 → 下一轮预览」使用的严格只读预览 Provider（不写库、不调模型、不崩预算异常）。

final class NextTurnContextPreviewProvider
    extends
        $FunctionalProvider<
          AsyncValue<NextTurnContextPreview?>,
          NextTurnContextPreview?,
          FutureOr<NextTurnContextPreview?>
        >
    with
        $FutureModifier<NextTurnContextPreview?>,
        $FutureProvider<NextTurnContextPreview?> {
  /// 供「上下文调试 → 下一轮预览」使用的严格只读预览 Provider（不写库、不调模型、不崩预算异常）。
  NextTurnContextPreviewProvider._({
    required NextTurnContextPreviewFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'nextTurnContextPreviewProvider',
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
  static final $allTransitiveDependencies26 =
      ChatControllerProvider.$allTransitiveDependencies25;
  static final $allTransitiveDependencies27 =
      ChatControllerProvider.$allTransitiveDependencies26;
  static final $allTransitiveDependencies28 = conversationPermissionsProvider;
  static final $allTransitiveDependencies29 = conversationModeProvider;
  static final $allTransitiveDependencies30 = webSearchControllerProvider;

  @override
  String debugGetCreateSourceHash() => _$nextTurnContextPreviewHash();

  @override
  String toString() {
    return r'nextTurnContextPreviewProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $FutureProviderElement<NextTurnContextPreview?> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<NextTurnContextPreview?> create(Ref ref) {
    final argument = this.argument as String;
    return nextTurnContextPreview(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is NextTurnContextPreviewProvider &&
        other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$nextTurnContextPreviewHash() =>
    r'fb2a10851c427e2f05509a3209ecced4430d8479';

/// 供「上下文调试 → 下一轮预览」使用的严格只读预览 Provider（不写库、不调模型、不崩预算异常）。

final class NextTurnContextPreviewFamily extends $Family
    with $FunctionalFamilyOverride<FutureOr<NextTurnContextPreview?>, String> {
  NextTurnContextPreviewFamily._()
    : super(
        retry: null,
        name: r'nextTurnContextPreviewProvider',
        dependencies: <ProviderOrFamily>[
          chatControllerProvider,
          modelSelectionProvider,
          conversationPermissionsProvider,
          conversationModeProvider,
          modelCatalogProvider,
          webSearchControllerProvider,
          chatContextCoordinatorProvider,
        ],
        $allTransitiveDependencies: <ProviderOrFamily>{
          NextTurnContextPreviewProvider.$allTransitiveDependencies0,
          NextTurnContextPreviewProvider.$allTransitiveDependencies1,
          NextTurnContextPreviewProvider.$allTransitiveDependencies2,
          NextTurnContextPreviewProvider.$allTransitiveDependencies3,
          NextTurnContextPreviewProvider.$allTransitiveDependencies4,
          NextTurnContextPreviewProvider.$allTransitiveDependencies5,
          NextTurnContextPreviewProvider.$allTransitiveDependencies6,
          NextTurnContextPreviewProvider.$allTransitiveDependencies7,
          NextTurnContextPreviewProvider.$allTransitiveDependencies8,
          NextTurnContextPreviewProvider.$allTransitiveDependencies9,
          NextTurnContextPreviewProvider.$allTransitiveDependencies10,
          NextTurnContextPreviewProvider.$allTransitiveDependencies11,
          NextTurnContextPreviewProvider.$allTransitiveDependencies12,
          NextTurnContextPreviewProvider.$allTransitiveDependencies13,
          NextTurnContextPreviewProvider.$allTransitiveDependencies14,
          NextTurnContextPreviewProvider.$allTransitiveDependencies15,
          NextTurnContextPreviewProvider.$allTransitiveDependencies16,
          NextTurnContextPreviewProvider.$allTransitiveDependencies17,
          NextTurnContextPreviewProvider.$allTransitiveDependencies18,
          NextTurnContextPreviewProvider.$allTransitiveDependencies19,
          NextTurnContextPreviewProvider.$allTransitiveDependencies20,
          NextTurnContextPreviewProvider.$allTransitiveDependencies21,
          NextTurnContextPreviewProvider.$allTransitiveDependencies22,
          NextTurnContextPreviewProvider.$allTransitiveDependencies23,
          NextTurnContextPreviewProvider.$allTransitiveDependencies24,
          NextTurnContextPreviewProvider.$allTransitiveDependencies25,
          NextTurnContextPreviewProvider.$allTransitiveDependencies26,
          NextTurnContextPreviewProvider.$allTransitiveDependencies27,
          NextTurnContextPreviewProvider.$allTransitiveDependencies28,
          NextTurnContextPreviewProvider.$allTransitiveDependencies29,
          NextTurnContextPreviewProvider.$allTransitiveDependencies30,
        },
        isAutoDispose: true,
      );

  /// 供「上下文调试 → 下一轮预览」使用的严格只读预览 Provider（不写库、不调模型、不崩预算异常）。

  NextTurnContextPreviewProvider call(String conversationId) =>
      NextTurnContextPreviewProvider._(argument: conversationId, from: this);

  @override
  String toString() => r'nextTurnContextPreviewProvider';
}
