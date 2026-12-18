import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../data/models/chat_message.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/tool_call_record.dart';

/// 分支工具调用描述（唯一确定当前分支需要监听的有序工具调用集合）。
class BranchToolCallsDescriptor {
  const BranchToolCallsDescriptor({
    required this.key,
    required this.ids,
    required this.hasUi,
  });

  final String key;
  final List<String> ids;
  final bool hasUi;
}

/// 当前会话分支工具记录的异步订阅与代际隔离控制器。
///
/// 职责边界：
/// - 输入：当前会话 ID、当前可见分支消息列表、按 ID 批量监听工具记录的流工厂
/// - 输出：当前分支 [records] 快照与 [isLoading] 加载态
/// - 副作用：管理 `watchByIds` 订阅生命周期；通过完整有序 ID 键与单调递增代际号
///   确保切分支/切会话后旧异步回执被严格丢弃，不会污染新分支状态。
class BranchToolCallsTracker {
  BranchToolCallsTracker({required this.watchByIds, required this.onChanged});

  final Future<Stream<Map<String, ToolCallRecord>>> Function(List<String> ids)
  watchByIds;
  final VoidCallback onChanged;

  Map<String, ToolCallRecord> _records = const {};
  bool _isLoading = false;
  String _activeKey = '';
  String _activeConversationId = '';
  int _generation = 0;
  StreamSubscription<Map<String, ToolCallRecord>>? _subscription;
  bool _disposed = false;

  Map<String, ToolCallRecord> get records => _records;
  bool get isLoading => _isLoading;
  String get activeKey => _activeKey;
  int get generation => _generation;

  /// 提取当前分支全部有序工具调用 ID，构造无碰撞缓存键。
  static BranchToolCallsDescriptor describeBranch({
    required String conversationId,
    required List<ChatMessage> branch,
  }) {
    var hasUi = false;
    final ids = <String>[];
    final seen = <String>{};
    for (final message in branch) {
      for (final part in message.parts) {
        if (part is GeneratedUiPart) {
          hasUi = true;
        } else if (part is ToolCallPart && seen.add(part.toolCallId)) {
          ids.add(part.toolCallId);
        }
      }
    }
    final key = (!hasUi || ids.isEmpty)
        ? ''
        : '$conversationId|${ids.join(',')}';
    return BranchToolCallsDescriptor(
      key: key,
      ids: List<String>.unmodifiable(ids),
      hasUi: hasUi,
    );
  }

  /// 同步当前分支需要监听的工具集合；可在 `build()` 中安全调用（不同步触发回调）。
  void sync({
    required String conversationId,
    required List<ChatMessage> branch,
  }) {
    if (_disposed) return;
    final desc = describeBranch(conversationId: conversationId, branch: branch);
    if (!desc.hasUi || desc.ids.isEmpty) {
      if (_activeKey.isEmpty && _records.isEmpty && !_isLoading) return;
      _cancelActive();
      _activeKey = '';
      _activeConversationId = conversationId;
      _records = const {};
      _isLoading = false;
      return;
    }
    if (desc.key == _activeKey) return;

    final sameConversation = _activeConversationId == conversationId;
    final retained = <String, ToolCallRecord>{};
    if (sameConversation && _records.isNotEmpty) {
      for (final id in desc.ids) {
        final existing = _records[id];
        if (existing != null) retained[id] = existing;
      }
    }

    _cancelActive();
    _activeKey = desc.key;
    _activeConversationId = conversationId;
    _records = retained.isEmpty
        ? const <String, ToolCallRecord>{}
        : Map<String, ToolCallRecord>.unmodifiable(retained);
    _isLoading = retained.length < desc.ids.length;
    final gen = ++_generation;
    unawaited(_startWatch(gen: gen, expectedKey: desc.key, ids: desc.ids));
  }

  /// 切换会话时立即重置，确保不会把上一会话的数据或加载态带入新会话。
  void reset() {
    _cancelActive();
    _activeKey = '';
    _activeConversationId = '';
    _records = const {};
    _isLoading = false;
  }

  void dispose() {
    _disposed = true;
    _cancelActive();
  }

  void _cancelActive() {
    _generation++;
    final sub = _subscription;
    _subscription = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
  }

  Future<void> _startWatch({
    required int gen,
    required String expectedKey,
    required List<String> ids,
  }) async {
    try {
      final stream = await watchByIds(ids);
      if (_disposed || gen != _generation || _activeKey != expectedKey) return;
      late final StreamSubscription<Map<String, ToolCallRecord>> sub;
      sub = stream.listen(
        (nextRecords) {
          if (_disposed || gen != _generation || _activeKey != expectedKey) {
            unawaited(sub.cancel());
            return;
          }
          _records = Map<String, ToolCallRecord>.unmodifiable(nextRecords);
          _isLoading = false;
          onChanged();
        },
        onError: (Object _) {
          if (_disposed || gen != _generation || _activeKey != expectedKey) {
            return;
          }
          _isLoading = false;
          onChanged();
        },
      );
      _subscription = sub;
    } on Object {
      if (_disposed || gen != _generation || _activeKey != expectedKey) return;
      _isLoading = false;
      onChanged();
    }
  }
}
