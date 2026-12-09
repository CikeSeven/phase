// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'conversation_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 会话列表流（置顶优先、按更新时间倒序）。

@ProviderFor(conversations)
final conversationsProvider = ConversationsProvider._();

/// 会话列表流（置顶优先、按更新时间倒序）。

final class ConversationsProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<Conversation>>,
          List<Conversation>,
          Stream<List<Conversation>>
        >
    with
        $FutureModifier<List<Conversation>>,
        $StreamProvider<List<Conversation>> {
  /// 会话列表流（置顶优先、按更新时间倒序）。
  ConversationsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'conversationsProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$conversationsHash();

  @$internal
  @override
  $StreamProviderElement<List<Conversation>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<List<Conversation>> create(Ref ref) {
    return conversations(ref);
  }
}

String _$conversationsHash() => r'2ac16e57c492917710a601ffe21e2efe7257c30a';

@ProviderFor(standaloneConversations)
final standaloneConversationsProvider = StandaloneConversationsProvider._();

final class StandaloneConversationsProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<Conversation>>,
          List<Conversation>,
          Stream<List<Conversation>>
        >
    with
        $FutureModifier<List<Conversation>>,
        $StreamProvider<List<Conversation>> {
  StandaloneConversationsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'standaloneConversationsProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$standaloneConversationsHash();

  @$internal
  @override
  $StreamProviderElement<List<Conversation>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<List<Conversation>> create(Ref ref) {
    return standaloneConversations(ref);
  }
}

String _$standaloneConversationsHash() =>
    r'5db89aeadb63d1157a73ee488a64412f3a9626c2';

/// 某会话的当前分支视图（保留最近访问的 8 个会话常热以消除切换重查与全量 JSON 重解码）。

@ProviderFor(conversationThread)
final conversationThreadProvider = ConversationThreadFamily._();

/// 某会话的当前分支视图（保留最近访问的 8 个会话常热以消除切换重查与全量 JSON 重解码）。

final class ConversationThreadProvider
    extends
        $FunctionalProvider<
          AsyncValue<ConversationThread?>,
          ConversationThread?,
          Stream<ConversationThread?>
        >
    with
        $FutureModifier<ConversationThread?>,
        $StreamProvider<ConversationThread?> {
  /// 某会话的当前分支视图（保留最近访问的 8 个会话常热以消除切换重查与全量 JSON 重解码）。
  ConversationThreadProvider._({
    required ConversationThreadFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'conversationThreadProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$conversationThreadHash();

  @override
  String toString() {
    return r'conversationThreadProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $StreamProviderElement<ConversationThread?> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<ConversationThread?> create(Ref ref) {
    final argument = this.argument as String;
    return conversationThread(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is ConversationThreadProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$conversationThreadHash() =>
    r'e9759a15efd60ad6d0a0908277a50fb184103fcd';

/// 某会话的当前分支视图（保留最近访问的 8 个会话常热以消除切换重查与全量 JSON 重解码）。

final class ConversationThreadFamily extends $Family
    with $FunctionalFamilyOverride<Stream<ConversationThread?>, String> {
  ConversationThreadFamily._()
    : super(
        retry: null,
        name: r'conversationThreadProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// 某会话的当前分支视图（保留最近访问的 8 个会话常热以消除切换重查与全量 JSON 重解码）。

  ConversationThreadProvider call(String conversationId) =>
      ConversationThreadProvider._(argument: conversationId, from: this);

  @override
  String toString() => r'conversationThreadProvider';
}

/// 会话全文搜索查询（标题 + SQLite FTS5 正文，按会话聚合）。

@ProviderFor(conversationSearch)
final conversationSearchProvider = ConversationSearchFamily._();

/// 会话全文搜索查询（标题 + SQLite FTS5 正文，按会话聚合）。

final class ConversationSearchProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<ConversationSearchHit>>,
          List<ConversationSearchHit>,
          FutureOr<List<ConversationSearchHit>>
        >
    with
        $FutureModifier<List<ConversationSearchHit>>,
        $FutureProvider<List<ConversationSearchHit>> {
  /// 会话全文搜索查询（标题 + SQLite FTS5 正文，按会话聚合）。
  ConversationSearchProvider._({
    required ConversationSearchFamily super.from,
    required ({String query, String? projectId, bool standaloneOnly})
    super.argument,
  }) : super(
         retry: null,
         name: r'conversationSearchProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$conversationSearchHash();

  @override
  String toString() {
    return r'conversationSearchProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $FutureProviderElement<List<ConversationSearchHit>> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<List<ConversationSearchHit>> create(Ref ref) {
    final argument =
        this.argument
            as ({String query, String? projectId, bool standaloneOnly});
    return conversationSearch(
      ref,
      query: argument.query,
      projectId: argument.projectId,
      standaloneOnly: argument.standaloneOnly,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ConversationSearchProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$conversationSearchHash() =>
    r'7e3856817221172988a8f6fa7d691eb2ddcc29d7';

/// 会话全文搜索查询（标题 + SQLite FTS5 正文，按会话聚合）。

final class ConversationSearchFamily extends $Family
    with
        $FunctionalFamilyOverride<
          FutureOr<List<ConversationSearchHit>>,
          ({String query, String? projectId, bool standaloneOnly})
        > {
  ConversationSearchFamily._()
    : super(
        retry: null,
        name: r'conversationSearchProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// 会话全文搜索查询（标题 + SQLite FTS5 正文，按会话聚合）。

  ConversationSearchProvider call({
    required String query,
    String? projectId,
    bool standaloneOnly = false,
  }) => ConversationSearchProvider._(
    argument: (
      query: query,
      projectId: projectId,
      standaloneOnly: standaloneOnly,
    ),
    from: this,
  );

  @override
  String toString() => r'conversationSearchProvider';
}
