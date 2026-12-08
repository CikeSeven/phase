// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'side_ask_repository.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(sideAskRepository)
final sideAskRepositoryProvider = SideAskRepositoryProvider._();

final class SideAskRepositoryProvider
    extends
        $FunctionalProvider<
          AsyncValue<SideAskRepository>,
          SideAskRepository,
          FutureOr<SideAskRepository>
        >
    with
        $FutureModifier<SideAskRepository>,
        $FutureProvider<SideAskRepository> {
  SideAskRepositoryProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'sideAskRepositoryProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$sideAskRepositoryHash();

  @$internal
  @override
  $FutureProviderElement<SideAskRepository> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<SideAskRepository> create(Ref ref) {
    return sideAskRepository(ref);
  }
}

String _$sideAskRepositoryHash() => r'6b60ee182c93e0a8fe009ba6953d4c74a4a18983';

@ProviderFor(sideAskThreads)
final sideAskThreadsProvider = SideAskThreadsFamily._();

final class SideAskThreadsProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<SideAskThread>>,
          List<SideAskThread>,
          Stream<List<SideAskThread>>
        >
    with
        $FutureModifier<List<SideAskThread>>,
        $StreamProvider<List<SideAskThread>> {
  SideAskThreadsProvider._({
    required SideAskThreadsFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'sideAskThreadsProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$sideAskThreadsHash();

  @override
  String toString() {
    return r'sideAskThreadsProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $StreamProviderElement<List<SideAskThread>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<List<SideAskThread>> create(Ref ref) {
    final argument = this.argument as String;
    return sideAskThreads(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is SideAskThreadsProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$sideAskThreadsHash() => r'a61552e1177fa621ec2b3d945406a50b30e73b48';

final class SideAskThreadsFamily extends $Family
    with $FunctionalFamilyOverride<Stream<List<SideAskThread>>, String> {
  SideAskThreadsFamily._()
    : super(
        retry: null,
        name: r'sideAskThreadsProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  SideAskThreadsProvider call(String conversationId) =>
      SideAskThreadsProvider._(argument: conversationId, from: this);

  @override
  String toString() => r'sideAskThreadsProvider';
}

@ProviderFor(sideAskMessages)
final sideAskMessagesProvider = SideAskMessagesFamily._();

final class SideAskMessagesProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<SideAskMessage>>,
          List<SideAskMessage>,
          Stream<List<SideAskMessage>>
        >
    with
        $FutureModifier<List<SideAskMessage>>,
        $StreamProvider<List<SideAskMessage>> {
  SideAskMessagesProvider._({
    required SideAskMessagesFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'sideAskMessagesProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$sideAskMessagesHash();

  @override
  String toString() {
    return r'sideAskMessagesProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $StreamProviderElement<List<SideAskMessage>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<List<SideAskMessage>> create(Ref ref) {
    final argument = this.argument as String;
    return sideAskMessages(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is SideAskMessagesProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$sideAskMessagesHash() => r'06bab5cc46b5f666e9b387dd2e0e6a7442642305';

final class SideAskMessagesFamily extends $Family
    with $FunctionalFamilyOverride<Stream<List<SideAskMessage>>, String> {
  SideAskMessagesFamily._()
    : super(
        retry: null,
        name: r'sideAskMessagesProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  SideAskMessagesProvider call(String threadId) =>
      SideAskMessagesProvider._(argument: threadId, from: this);

  @override
  String toString() => r'sideAskMessagesProvider';
}
