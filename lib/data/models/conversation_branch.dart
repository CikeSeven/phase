/// 默认根分支身份标识；与历史 `branch_scope_key = ''` 保持 100% 兼容。
const kRootBranchId = '';

/// 持久化会话分支血缘记录。
///
/// 仅在某个消息节点首次或再次产生兄弟分支时为新分支分配持久 UUID，已有分支的
/// `branchId` 永不因兄弟节点增删而漂移，共享祖先状态通过沿 `parentBranchId`
/// 链查找 + Copy-on-Write 实现零串扰隔离。
class ConversationBranch {
  const ConversationBranch({
    required this.id,
    required this.conversationId,
    this.parentBranchId = kRootBranchId,
    this.forkAfterMessageId,
    this.rootMessageId,
    required this.createdAt,
  });

  final String id;
  final String conversationId;
  final String parentBranchId;

  /// 产生该分叉的共享父消息 ID；从首条消息分叉时为 null。
  final String? forkAfterMessageId;

  /// 该分支的首条根消息 ID。
  final String? rootMessageId;
  final DateTime createdAt;

  /// 按当前活跃 [branchId] 构造从近到远的血缘查找链（末尾总含根分支 `''`）。
  static List<String> lineageChain(
    String branchId,
    Map<String, ConversationBranch> branchesById,
  ) {
    if (branchId == kRootBranchId) return const [kRootBranchId];
    final chain = <String>[];
    final visited = <String>{};
    String? current = branchId;
    while (current != null && visited.add(current)) {
      chain.add(current);
      if (current == kRootBranchId) break;
      final branch = branchesById[current];
      current = branch?.parentBranchId ?? kRootBranchId;
    }
    if (chain.isEmpty || chain.last != kRootBranchId) {
      chain.add(kRootBranchId);
    }
    return chain;
  }
}
