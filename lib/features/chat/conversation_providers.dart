import 'dart:collection';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/models/conversation.dart';
import '../../data/models/conversation_search_result.dart';
import '../../data/repositories/conversation_repository.dart';
part 'conversation_providers.g.dart';

const int _maxWarmThreadsPerContainer = 8;

/// 按 ProviderContainer 隔离的近期会话线程 LRU 保活表：
/// 避免测试容器互串，同时让近期访问的最多 8 个会话在切换时 0ms 命中内存缓存。
final Expando<LinkedHashMap<String, void Function()>> _warmThreadClosers =
    Expando<LinkedHashMap<String, void Function()>>('phaseWarmThreadLinks');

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

/// 某会话的当前分支视图（保留最近访问的 8 个会话常热以消除切换重查与全量 JSON 重解码）。
@riverpod
Stream<ConversationThread?> conversationThread(
  Ref ref,
  String conversationId,
) async* {
  final lru = _warmThreadClosers[ref.container] ??=
      LinkedHashMap<String, void Function()>();
  final existing = lru.remove(conversationId);
  if (existing != null) {
    lru[conversationId] = existing;
  } else {
    final link = ref.keepAlive();
    final close = link.close;
    lru[conversationId] = close;
    ref.onDispose(() {
      if (identical(lru[conversationId], close)) {
        lru.remove(conversationId);
      }
    });
    while (lru.length > _maxWarmThreadsPerContainer) {
      final oldestId = lru.keys.first;
      final oldestClose = lru.remove(oldestId);
      oldestClose?.call();
    }
  }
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
