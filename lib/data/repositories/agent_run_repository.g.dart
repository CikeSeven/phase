// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'agent_run_repository.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(agentRunRepository)
final agentRunRepositoryProvider = AgentRunRepositoryProvider._();

final class AgentRunRepositoryProvider
    extends
        $FunctionalProvider<
          AsyncValue<AgentRunRepository>,
          AgentRunRepository,
          FutureOr<AgentRunRepository>
        >
    with
        $FutureModifier<AgentRunRepository>,
        $FutureProvider<AgentRunRepository> {
  AgentRunRepositoryProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'agentRunRepositoryProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$agentRunRepositoryHash();

  @$internal
  @override
  $FutureProviderElement<AgentRunRepository> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<AgentRunRepository> create(Ref ref) {
    return agentRunRepository(ref);
  }
}

String _$agentRunRepositoryHash() =>
    r'cd8759119b380dd852580fcaec184c802033863a';

@ProviderFor(conversationRuns)
final conversationRunsProvider = ConversationRunsFamily._();

final class ConversationRunsProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<AgentRun>>,
          List<AgentRun>,
          Stream<List<AgentRun>>
        >
    with $FutureModifier<List<AgentRun>>, $StreamProvider<List<AgentRun>> {
  ConversationRunsProvider._({
    required ConversationRunsFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'conversationRunsProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$conversationRunsHash();

  @override
  String toString() {
    return r'conversationRunsProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $StreamProviderElement<List<AgentRun>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<List<AgentRun>> create(Ref ref) {
    final argument = this.argument as String;
    return conversationRuns(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is ConversationRunsProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$conversationRunsHash() => r'd340891d93acad7d642d563591f8f86a0c4bf38a';

final class ConversationRunsFamily extends $Family
    with $FunctionalFamilyOverride<Stream<List<AgentRun>>, String> {
  ConversationRunsFamily._()
    : super(
        retry: null,
        name: r'conversationRunsProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  ConversationRunsProvider call(String conversationId) =>
      ConversationRunsProvider._(argument: conversationId, from: this);

  @override
  String toString() => r'conversationRunsProvider';
}
