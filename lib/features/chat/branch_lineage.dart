import '../../data/models/chat_message.dart';
import '../../data/models/conversation_branch.dart';

/// 会话持久化分支血缘解析器（零漂移 `branchScopeKey` 与 Copy-on-Write 继承基础）。
///
/// 职责边界：
/// - 纯内存有向无环图查询，不执行数据库或 IO 副作用；
/// - 根分支固定为 [kRootBranchId]（`''`），兼容全部历史消息与存量 UI/文案块记录；
/// - 任何新增或删除兄弟分支均不改动既有分支标识，读取状态时沿祖先链 `[active, ..., '']` 最近优先命中。
class BranchLineage {
  BranchLineage(Iterable<ConversationBranch> branches)
    : byId = Map.unmodifiable({
        for (final branch in branches) branch.id: branch,
      });

  static const empty = BranchLineage._empty();

  const BranchLineage._empty() : byId = const {};

  final Map<String, ConversationBranch> byId;

  /// 解析当前活跃分支的持久化标识：取当前分支末尾消息的 `branchId`；空分支返回根分支 `''`。
  static String resolveActiveBranchId(List<ChatMessage> branch) {
    if (branch.isEmpty) return kRootBranchId;
    return branch.last.branchId;
  }

  /// 返回从当前活跃分支回溯到根分支 `''` 的有序祖先链（近到远，防环且去重）。
  List<String> ancestorChain(String activeBranchId) {
    final chain = <String>[];
    final visited = <String>{};
    var cursor = activeBranchId;
    while (visited.add(cursor)) {
      chain.add(cursor);
      if (cursor == kRootBranchId) break;
      final branch = byId[cursor];
      cursor = branch?.parentBranchId ?? kRootBranchId;
    }
    if (visited.add(kRootBranchId)) {
      chain.add(kRootBranchId);
    }
    return List.unmodifiable(chain);
  }

  /// 沿祖先链从近到远查找首个命中的状态记录。
  T? resolveState<T>({
    required String activeBranchId,
    required T? Function(String branchId) lookup,
  }) {
    for (final branchId in ancestorChain(activeBranchId)) {
      final hit = lookup(branchId);
      if (hit != null) return hit;
    }
    return null;
  }

  /// 将祖先链上的多层状态按「远祖先 → 当前活跃分支」叠合，实现子分支继承与 Copy-on-Write 覆写。
  Map<String, T> mergeLayeredStates<T>({
    required String activeBranchId,
    required Iterable<({String branchId, String key, T value})> records,
  }) {
    final chain = ancestorChain(activeBranchId);
    final depthByBranch = <String, int>{
      for (var i = 0; i < chain.length; i++) chain[i]: i,
    };
    final bestDepth = <String, int>{};
    final merged = <String, T>{};
    for (final record in records) {
      final depth = depthByBranch[record.branchId];
      if (depth == null) continue;
      final currentDepth = bestDepth[record.key];
      if (currentDepth == null || depth < currentDepth) {
        bestDepth[record.key] = depth;
        merged[record.key] = record.value;
      }
    }
    return Map.unmodifiable(merged);
  }
}
