import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/memory_entry.dart';
import '../chat/context/request_debug_store.dart';
import 'memory_embedding_service.dart';

/// 记忆变更动作的完整中文映射（覆盖全部仓储与工具动作，绝不回落原始英文键）。
String memoryActionLabel(String action) => switch (action) {
  'create' || 'add' => '新增',
  'update' => '修改',
  'replace' => '替换',
  'merge' => '合并',
  'delete' => '删除',
  'disable' => '停用',
  'enable' => '启用',
  'pin' => '置顶',
  'unpin' => '取消置顶',
  'lock' => '锁定',
  'unlock' => '解除锁定',
  'undo' => '撤销',
  'forget' => '遗忘',
  'suppress' => '删除并抑制',
  'consolidate' => '自动整理',
  'approve' => '批准写入',
  'import' => '导入',
  'purge' => '彻底清除',
  _ => '记忆变更',
};

/// 记忆变更操作来源的中文映射。
String memoryActorLabel(String actor) => switch (actor) {
  'user' => '用户',
  'mainModel' => '主对话',
  'dreaming' => '自动整理',
  'import' => '导入',
  _ => '系统',
};

/// 解析记忆条目的可读作用域名称。
String resolveMemoryScopeLabel(
  MemoryScopeType scopeType,
  String? ownerId, {
  required Map<String, String> assistantNames,
  required Map<String, String> projectNames,
}) => switch (scopeType) {
  MemoryScopeType.global => '全局',
  MemoryScopeType.assistant => '助手 · ${assistantNames[ownerId] ?? '已删除的助手'}',
  MemoryScopeType.project => '项目 · ${projectNames[ownerId] ?? '已删除项目'}',
};

/// 格式化月日短日期。
String formatMemoryShortDate(DateTime dt) {
  final local = dt.toLocal();
  return '${local.month}月${local.day}日';
}

/// 格式化月日时分。
String formatMemoryDateTime(DateTime dt) {
  final local = dt.toLocal();
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  return '${local.month}月${local.day}日 $hh:$mm';
}

/// 格式化可撤销剩余期限。
String formatUndoRemaining(DateTime expiresAt, {DateTime? now}) {
  final diff = expiresAt.difference(now ?? DateTime.now());
  if (diff.isNegative || diff.inMinutes <= 0) return '已过撤销期';
  if (diff.inDays >= 1) return '剩余 ${diff.inDays} 天可撤销';
  if (diff.inHours >= 1) return '剩余 ${diff.inHours} 小时可撤销';
  return '剩余 ${diff.inMinutes} 分钟可撤销';
}

/// 记忆变更后的异步副作用同步：
/// 通知向量索引服务入队/取消/失效缓存，并在撤权、遗忘、停用或锁定变化时同步清理请求调试正文缓存。
Future<void> syncMemoryMutationSideEffects(
  WidgetRef ref, {
  List<MemoryEntry> enqueueEntries = const [],
  List<String> cancelEntryIds = const [],
  bool invalidateEmbeddingCache = false,
  String invalidationReason = 'memory_mutated',
  bool notifyPrivacyOrPermissionChanged = false,
}) async {
  try {
    if (invalidateEmbeddingCache ||
        cancelEntryIds.isNotEmpty ||
        enqueueEntries.isNotEmpty) {
      MemoryEmbeddingService? embedding;
      if (ref.exists(memoryEmbeddingServiceProvider)) {
        embedding = ref.read(memoryEmbeddingServiceProvider).asData?.value;
      } else if (enqueueEntries.isNotEmpty) {
        embedding = await ref.read(memoryEmbeddingServiceProvider.future);
      }
      if (embedding != null) {
        for (final id in cancelEntryIds) {
          embedding.cancelEntry(id);
        }
        if (invalidateEmbeddingCache) {
          embedding.invalidateCacheAndCancelPending(reason: invalidationReason);
        }
        if (enqueueEntries.isNotEmpty) {
          embedding.enqueueEntriesForEmbedding(enqueueEntries);
        }
      }
    }
  } on Object {
    // 向量后台调度为尽力异步操作，不阻断已提交的本地记忆操作。
  }

  if (notifyPrivacyOrPermissionChanged &&
      ref.exists(requestDebugStoreProvider)) {
    ref.read(requestDebugStoreProvider.notifier).onPermissionOrPrivacyRevoked();
  }
}
