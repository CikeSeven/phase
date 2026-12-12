import 'package:flutter/foundation.dart';

import '../../data/models/chat_message.dart';
import '../../data/models/message_part.dart';
import '../../data/repositories/conversation_repository.dart';
import 'chat_retry_message.dart';

/// 单条可见消息在会话消息树中的同级分支与分叉元信息。
///
/// 输入：完整 [ConversationThread] 与视图投影后的 `visibleMessages`。
/// 输出：同级分支列表、当前序号、该视觉轮次在 `thread.branch` 的尾消息 ID（供 Fork 截断）
/// 以及是否满足从此处 Fork 的安全条件。
/// 副作用：无。
class MessageBranchInfo {
  const MessageBranchInfo({
    required this.visibleMessageId,
    required this.anchorParentId,
    required this.currentBranchRootId,
    required this.branchTailMessageId,
    required this.siblingRootIds,
    required this.currentIndex,
    required this.canFork,
  });

  /// 视图层气泡 ID（多轮合并的助手回复为其首条持久化消息 ID）。
  final String visibleMessageId;

  /// 真实分叉父节点 ID；首条根级用户消息时为 null。
  final String? anchorParentId;

  /// 当前激活分支在 [anchorParentId] 下的直接子节点 ID（可能是隐形 runtimeContext 节点）。
  final String currentBranchRootId;

  /// 当前视觉消息在 `thread.branch` 覆盖到的最后一条持久化消息 ID（Fork 精确截断点）。
  final String branchTailMessageId;

  /// 按创建时间正序排列的同级有效分支根节点 ID 列表。
  final List<String> siblingRootIds;

  /// 当前激活分支在 [siblingRootIds] 中的 0-based 序号。
  final int currentIndex;

  /// 是否允许从此处分叉新会话（仅对工具已闭合的非流式助手回复为 true）。
  final bool canFork;

  int get totalCount => siblingRootIds.length;
  bool get hasSiblings => totalCount > 1;
  bool get hasPrevious => currentIndex > 0;
  bool get hasNext => currentIndex >= 0 && currentIndex + 1 < totalCount;

  String? get previousRootId =>
      hasPrevious ? siblingRootIds[currentIndex - 1] : null;
  String? get nextRootId => hasNext ? siblingRootIds[currentIndex + 1] : null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MessageBranchInfo &&
          visibleMessageId == other.visibleMessageId &&
          anchorParentId == other.anchorParentId &&
          currentBranchRootId == other.currentBranchRootId &&
          branchTailMessageId == other.branchTailMessageId &&
          currentIndex == other.currentIndex &&
          canFork == other.canFork &&
          listEquals(siblingRootIds, other.siblingRootIds);

  @override
  int get hashCode => Object.hash(
    visibleMessageId,
    anchorParentId,
    currentBranchRootId,
    branchTailMessageId,
    currentIndex,
    canFork,
    Object.hashAll(siblingRootIds),
  );
}

/// 整条活跃分支的分支切换与原始消息映射视图。
class ConversationBranchProjection {
  const ConversationBranchProjection({
    required this.byVisibleId,
    required this.rawToVisibleId,
  });

  static const empty = ConversationBranchProjection(
    byVisibleId: {},
    rawToVisibleId: {},
  );

  /// `visibleMessage.id -> MessageBranchInfo`。
  final Map<String, MessageBranchInfo> byVisibleId;

  /// 当前分支中任意持久化消息 ID（含合并后的中间工具轮 A2/A3、tool 消息等）→ 对应可见气泡 ID。
  final Map<String, String> rawToVisibleId;
}

/// 纯函数计算当前分支上每条可见消息的同级分支、Fork 截断点与原始消息归属映射。
///
/// 关键约束：
/// - 重新生成 AI 回复时，各候选分支开头可能带有不同的隐形 `system(runtimeContext)` 夹层，
///   因此必须沿 `parentId` 向上穿透不可见 `system` 节点与隐藏重试前缀，找到真正共享的
///   分叉父锚点（通常是对应用户消息 `U`），再汇总该锚点下的非用户有效子分支。
/// - 多轮工具调用在数据层为链式多条消息，在视图层合并为单条 `visibleMessage`（`id = head.id`），
///   `branchTailMessageId` 精准指向该轮次在 `thread.branch` 中最后一条归属消息，避免截断在半截工具调用。
ConversationBranchProjection computeBranchProjection({
  required ConversationThread thread,
  required List<ChatMessage> visibleMessages,
  required bool isGeneratingThisConversation,
}) {
  if (thread.messages.isEmpty || visibleMessages.isEmpty) {
    return ConversationBranchProjection.empty;
  }

  final byId = <String, ChatMessage>{
    for (final message in thread.messages) message.id: message,
  };
  final childrenByParent = <String?, List<ChatMessage>>{};
  for (final message in thread.messages) {
    childrenByParent.putIfAbsent(message.parentId, () => []).add(message);
  }
  for (final list in childrenByParent.values) {
    list.sort(_compareSiblingOrder);
  }

  // 计算每棵子树是否包含至少一条可见内容（排除取消发生在写 runtimeContext 后的空残枝）。
  final visibleSubtreeMemo = <String, bool>{};
  bool hasVisibleSubtree(String nodeId) {
    final cached = visibleSubtreeMemo[nodeId];
    if (cached != null) return cached;
    // 防环保护：先占位 false，遍历完再回填。
    visibleSubtreeMemo[nodeId] = false;
    final node = byId[nodeId];
    if (node == null) return false;
    final selfVisible =
        node.role == ChatRole.user ||
        (node.role == ChatRole.assistant && node.hasVisibleContent) ||
        (node.role == ChatRole.system &&
            node.hasVisibleContent &&
            node.status != MessageStatus.failed);
    if (selfVisible) {
      visibleSubtreeMemo[nodeId] = true;
      return true;
    }
    for (final child in childrenByParent[nodeId] ?? const <ChatMessage>[]) {
      if (hasVisibleSubtree(child.id)) {
        visibleSubtreeMemo[nodeId] = true;
        return true;
      }
    }
    return false;
  }

  // 在 thread.branch 中定位每条可见消息的起止范围，推导 branchTailMessageId 与 rawToVisibleId。
  final branch = thread.branch;
  final branchIndexById = <String, int>{
    for (var i = 0; i < branch.length; i++) branch[i].id: i,
  };

  final realVisible = <ChatMessage>[
    for (final msg in visibleMessages)
      if (msg is! ChatRetryMessage && branchIndexById.containsKey(msg.id)) msg,
  ];
  if (realVisible.isEmpty) return ConversationBranchProjection.empty;

  // 预先为每个前缀位置统计未闭合工具调用数，O(N) 判定任意截断点是否闭合。
  final openToolsAfter = List<int>.filled(branch.length, 0);
  final pendingCalls = <String>{};
  for (var i = 0; i < branch.length; i++) {
    for (final part in branch[i].parts) {
      if (part is ToolCallPart) {
        pendingCalls.add(part.toolCallId);
      } else if (part is ToolResultPart) {
        pendingCalls.remove(part.toolCallId);
      }
    }
    openToolsAfter[i] = pendingCalls.length;
  }

  final byVisibleId = <String, MessageBranchInfo>{};
  final rawToVisibleId = <String, String>{};

  for (var vIdx = 0; vIdx < realVisible.length; vIdx++) {
    final visible = realVisible[vIdx];
    final startIdx = branchIndexById[visible.id]!;
    final nextStartIdx = vIdx + 1 < realVisible.length
        ? branchIndexById[realVisible[vIdx + 1].id]!
        : branch.length;

    // 确定该视觉消息在 branch 中覆盖的尾索引（不含下一视觉消息前面的独立隐形前缀）。
    var tailIdx = startIdx;
    if (visible.role == ChatRole.assistant) {
      for (var k = startIdx; k < nextStartIdx; k++) {
        final member = branch[k];
        if (member.role == ChatRole.assistant || member.role == ChatRole.tool) {
          tailIdx = k;
        }
      }
    }

    for (var k = startIdx; k < nextStartIdx; k++) {
      rawToVisibleId[branch[k].id] = visible.id;
    }

    if (visible.role == ChatRole.user) {
      final rawMsg = byId[visible.id]!;
      final siblings = [
        for (final child
            in childrenByParent[rawMsg.parentId] ?? const <ChatMessage>[])
          if (child.role == ChatRole.user) child.id,
      ];
      final currentIndex = siblings.indexOf(rawMsg.id);
      byVisibleId[visible.id] = MessageBranchInfo(
        visibleMessageId: visible.id,
        anchorParentId: rawMsg.parentId,
        currentBranchRootId: rawMsg.id,
        branchTailMessageId: rawMsg.id,
        siblingRootIds: siblings,
        currentIndex: currentIndex < 0 ? 0 : currentIndex,
        canFork: false,
      );
      continue;
    }

    if (visible.role == ChatRole.assistant) {
      // 向上穿透隐形 system(runtimeContext) 与同 run 隐藏失败重试前缀，找到真正分叉锚点。
      var rootId = visible.id;
      var anchorParentId = byId[rootId]?.parentId;
      final visited = <String>{rootId};
      while (anchorParentId != null && visited.add(anchorParentId)) {
        final parent = byId[anchorParentId];
        if (parent == null) break;
        final isInvisibleSystem =
            parent.role == ChatRole.system && !parent.hasVisibleContent;
        final isHiddenRetryCarrier =
            parent.runId != null &&
            parent.runId == visible.runId &&
            parent.status == MessageStatus.failed &&
            (parent.role == ChatRole.system ||
                parent.role == ChatRole.assistant);
        if (!isInvisibleSystem && !isHiddenRetryCarrier) {
          break;
        }
        rootId = parent.id;
        anchorParentId = parent.parentId;
      }

      // 将该分支开头的隐形节点也映射到当前可见助手气泡，方便全文搜索定位或树遍历。
      rawToVisibleId[rootId] = visible.id;

      final siblings = [
        for (final child
            in childrenByParent[anchorParentId] ?? const <ChatMessage>[])
          if (child.role != ChatRole.user && hasVisibleSubtree(child.id))
            child.id,
      ];
      final currentIndex = siblings.indexOf(rootId);
      final tailMessage = branch[tailIdx];
      final canFork =
          !isGeneratingThisConversation &&
          visible.status != MessageStatus.streaming &&
          tailMessage.status != MessageStatus.streaming &&
          openToolsAfter[tailIdx] == 0;

      byVisibleId[visible.id] = MessageBranchInfo(
        visibleMessageId: visible.id,
        anchorParentId: anchorParentId,
        currentBranchRootId: rootId,
        branchTailMessageId: tailMessage.id,
        siblingRootIds: siblings,
        currentIndex: currentIndex < 0 ? 0 : currentIndex,
        canFork: canFork,
      );
      continue;
    }

    // 可见 system 提示（如中断说明）不提供分支切换或 Fork，但保留映射。
    byVisibleId[visible.id] = MessageBranchInfo(
      visibleMessageId: visible.id,
      anchorParentId: byId[visible.id]?.parentId,
      currentBranchRootId: visible.id,
      branchTailMessageId: branch[tailIdx].id,
      siblingRootIds: [visible.id],
      currentIndex: 0,
      canFork: false,
    );
  }

  return ConversationBranchProjection(
    byVisibleId: byVisibleId,
    rawToVisibleId: rawToVisibleId,
  );
}

/// 判断 [nodeId] 是否等于 [ancestorId] 或位于其子树内。
bool isDescendantOrSelf(
  List<ChatMessage> allMessages, {
  required String ancestorId,
  required String nodeId,
}) {
  if (ancestorId == nodeId) return true;
  final byId = {for (final m in allMessages) m.id: m};
  String? cursor = nodeId;
  final seen = <String>{};
  while (cursor != null && seen.add(cursor)) {
    if (cursor == ancestorId) return true;
    cursor = byId[cursor]?.parentId;
  }
  return false;
}

/// 解析切换到 [branchRootId] 时的目标叶子节点。
///
/// 若 [preferredLeafId] 仍落在 [branchRootId] 子树内则优先恢复记忆位置；
/// 否则沿子树最新活动路径向下直达叶子节点。
String resolvePreferredLeaf({
  required List<ChatMessage> allMessages,
  required String branchRootId,
  String? preferredLeafId,
}) {
  if (preferredLeafId != null &&
      isDescendantOrSelf(
        allMessages,
        ancestorId: branchRootId,
        nodeId: preferredLeafId,
      )) {
    return preferredLeafId;
  }
  return resolveLeafForMessage(
    allMessages: allMessages,
    targetMessageId: branchRootId,
  );
}

/// 从任意节点 [targetMessageId] 沿子树最新创建/活动分支向下解析至叶子节点，
/// 用于全文搜索命中历史非活跃分支时自动切换到包含该消息的完整分支。
String resolveLeafForMessage({
  required List<ChatMessage> allMessages,
  required String targetMessageId,
}) {
  final byId = {for (final m in allMessages) m.id: m};
  if (!byId.containsKey(targetMessageId)) return targetMessageId;

  final childrenByParent = <String?, List<ChatMessage>>{};
  for (final m in allMessages) {
    childrenByParent.putIfAbsent(m.parentId, () => []).add(m);
  }

  // 自底向上计算每棵子树的最晚活动时间戳，确保遇到深层分叉时走向最近活跃分支。
  final latestActivityMemo = <String, DateTime>{};
  DateTime latestActivity(String id) {
    final cached = latestActivityMemo[id];
    if (cached != null) return cached;
    final node = byId[id]!;
    var latest = node.createdAt;
    latestActivityMemo[id] = latest;
    for (final child in childrenByParent[id] ?? const <ChatMessage>[]) {
      final childLatest = latestActivity(child.id);
      if (childLatest.isAfter(latest)) {
        latest = childLatest;
      }
    }
    latestActivityMemo[id] = latest;
    return latest;
  }

  var cursor = targetMessageId;
  final seen = <String>{cursor};
  while (true) {
    final children = childrenByParent[cursor];
    if (children == null || children.isEmpty) break;
    ChatMessage best = children.first;
    var bestTime = latestActivity(best.id);
    for (var i = 1; i < children.length; i++) {
      final candidate = children[i];
      final candidateTime = latestActivity(candidate.id);
      if (candidateTime.isAfter(bestTime) ||
          (candidateTime.isAtSameMomentAs(bestTime) &&
              candidate.id.compareTo(best.id) > 0)) {
        best = candidate;
        bestTime = candidateTime;
      }
    }
    if (!seen.add(best.id)) break;
    cursor = best.id;
  }
  return cursor;
}

int _compareSiblingOrder(ChatMessage a, ChatMessage b) {
  final byTime = a.createdAt.compareTo(b.createdAt);
  if (byTime != 0) return byTime;
  return a.id.compareTo(b.id);
}
