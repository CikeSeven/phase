import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/models/conversation.dart';
import '../../data/models/conversation_search_result.dart';
import '../../data/repositories/conversation_repository.dart';
part 'conversation_providers.g.dart';

/// 会话列表流（置顶优先、按更新时间倒序）。
@riverpod
Stream<List<Conversation>> conversations(Ref ref) async* {
  final repository = await ref.watch(conversationRepositoryProvider.future);
  yield* repository.watchConversations();
}

@riverpod
Stream<List<Conversation>> standaloneConversations(Ref ref) async* {
  final repository = await ref.watch(conversationRepositoryProvider.future);
  yield* repository.watchStandaloneConversations();
}

/// 某会话的当前分支视图。
@riverpod
Stream<ConversationThread?> conversationThread(
  Ref ref,
  String conversationId,
) async* {
  final repository = await ref.watch(conversationRepositoryProvider.future);
  yield* repository.watchThread(conversationId);
}

/// 会话全文搜索查询（标题 + SQLite FTS5 正文，按会话聚合）。
@riverpod
Future<List<ConversationSearchHit>> conversationSearch(
  Ref ref, {
  required String query,
  String? projectId,
  bool standaloneOnly = false,
}) async {
  final trimmed = query.trim();
  if (trimmed.isEmpty) return const [];
  final repository = await ref.watch(conversationRepositoryProvider.future);
  return repository.searchConversations(
    trimmed,
    projectId: projectId,
    standaloneOnly: standaloneOnly,
  );
}
