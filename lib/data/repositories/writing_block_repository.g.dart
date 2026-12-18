// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'writing_block_repository.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(writingBlockRepository)
final writingBlockRepositoryProvider = WritingBlockRepositoryProvider._();

final class WritingBlockRepositoryProvider
    extends
        $FunctionalProvider<
          AsyncValue<WritingBlockRepository>,
          WritingBlockRepository,
          FutureOr<WritingBlockRepository>
        >
    with
        $FutureModifier<WritingBlockRepository>,
        $FutureProvider<WritingBlockRepository> {
  WritingBlockRepositoryProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'writingBlockRepositoryProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$writingBlockRepositoryHash();

  @$internal
  @override
  $FutureProviderElement<WritingBlockRepository> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<WritingBlockRepository> create(Ref ref) {
    return writingBlockRepository(ref);
  }
}

String _$writingBlockRepositoryHash() =>
    r'16ebc51392378fd3e044b85a9bf1a9bc2e4515f5';

@ProviderFor(conversationWritingBlockStates)
final conversationWritingBlockStatesProvider =
    ConversationWritingBlockStatesFamily._();

final class ConversationWritingBlockStatesProvider
    extends
        $FunctionalProvider<
          AsyncValue<Map<String, WritingBlockStateRecord>>,
          Map<String, WritingBlockStateRecord>,
          Stream<Map<String, WritingBlockStateRecord>>
        >
    with
        $FutureModifier<Map<String, WritingBlockStateRecord>>,
        $StreamProvider<Map<String, WritingBlockStateRecord>> {
  ConversationWritingBlockStatesProvider._({
    required ConversationWritingBlockStatesFamily super.from,
    required (String, {String branchId}) super.argument,
  }) : super(
         retry: null,
         name: r'conversationWritingBlockStatesProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$conversationWritingBlockStatesHash();

  @override
  String toString() {
    return r'conversationWritingBlockStatesProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $StreamProviderElement<Map<String, WritingBlockStateRecord>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<Map<String, WritingBlockStateRecord>> create(Ref ref) {
    final argument = this.argument as (String, {String branchId});
    return conversationWritingBlockStates(
      ref,
      argument.$1,
      branchId: argument.branchId,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ConversationWritingBlockStatesProvider &&
        other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$conversationWritingBlockStatesHash() =>
    r'bb7577a123c30304ed491f8e3f51cd2efedef2d3';

final class ConversationWritingBlockStatesFamily extends $Family
    with
        $FunctionalFamilyOverride<
          Stream<Map<String, WritingBlockStateRecord>>,
          (String, {String branchId})
        > {
  ConversationWritingBlockStatesFamily._()
    : super(
        retry: null,
        name: r'conversationWritingBlockStatesProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  ConversationWritingBlockStatesProvider call(
    String conversationId, {
    String branchId = kRootBranchId,
  }) => ConversationWritingBlockStatesProvider._(
    argument: (conversationId, branchId: branchId),
    from: this,
  );

  @override
  String toString() => r'conversationWritingBlockStatesProvider';
}
