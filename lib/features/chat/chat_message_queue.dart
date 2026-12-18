import '../../data/models/attachment.dart';
import '../../data/models/conversation_branch.dart';
import '../../data/models/writing_block.dart';

/// 待发送条目的投递语义：普通排队或已触发的引导插队。
enum QueuedMessageKind { queue, steering }

/// 尚未写入会话消息树的待发送用户消息（含文本与未入库附件快照）。
class QueuedChatMessage {
  QueuedChatMessage({
    required this.id,
    required this.conversationId,
    this.branchId = kRootBranchId,
    required this.text,
    List<Attachment> attachments = const [],
    required this.createdAt,
    this.kind = QueuedMessageKind.queue,
    this.frozenDraftSnapshot,
    this.wasTemporary = false,
  }) : attachments = List.unmodifiable(attachments);

  final String id;
  final String conversationId;
  final String branchId;
  final String text;
  final List<Attachment> attachments;
  final DateTime createdAt;
  final QueuedMessageKind kind;
  final FrozenWritingDraftSnapshot? frozenDraftSnapshot;
  final bool wasTemporary;

  bool get isSteering => kind == QueuedMessageKind.steering;

  /// 用于单行/双行列表展示的正文摘要；仅附件时回退展示附件名称。
  String get previewText {
    final normalized = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (normalized.isNotEmpty) return normalized;
    if (attachments.isEmpty) return '空消息';
    if (attachments.length == 1) return attachments.first.name;
    return '${attachments.first.name} 等 ${attachments.length} 个附件';
  }

  /// 存在正文时的附件补充标签（纯附件消息已在 [previewText] 中展示）。
  String? get attachmentBadgeLabel {
    if (attachments.isEmpty || text.trim().isEmpty) return null;
    var images = 0;
    var others = 0;
    for (final item in attachments) {
      if (item.isImage) {
        images++;
      } else {
        others++;
      }
    }
    if (images > 0 && others == 0) return '$images 张图片';
    if (others > 0 && images == 0) return '$others 个文件';
    return '${attachments.length} 个附件';
  }

  QueuedChatMessage copyWith({
    String? branchId,
    String? text,
    List<Attachment>? attachments,
    QueuedMessageKind? kind,
    FrozenWritingDraftSnapshot? frozenDraftSnapshot,
    bool? wasTemporary,
  }) {
    return QueuedChatMessage(
      id: id,
      conversationId: conversationId,
      branchId: branchId ?? this.branchId,
      text: text ?? this.text,
      attachments: attachments ?? this.attachments,
      createdAt: createdAt,
      kind: kind ?? this.kind,
      frozenDraftSnapshot: frozenDraftSnapshot ?? this.frozenDraftSnapshot,
      wasTemporary: wasTemporary ?? this.wasTemporary,
    );
  }
}

/// 单个会话的待发送队列快照（即将引导的条目与排队等待的条目分开维护）。
class ConversationMessageQueueState {
  const ConversationMessageQueueState({
    this.pendingSteers = const [],
    this.queuedMessages = const [],
    this.paused = false,
  });

  final List<QueuedChatMessage> pendingSteers;
  final List<QueuedChatMessage> queuedMessages;

  /// 用户手动停止或运行异常中断后置为 true，避免队列在非正常结束时自动连发。
  final bool paused;

  bool get isEmpty => pendingSteers.isEmpty && queuedMessages.isEmpty;
  bool get isNotEmpty => !isEmpty;
  bool get hasPendingSteers => pendingSteers.isNotEmpty;
  bool get hasQueuedMessages => queuedMessages.isNotEmpty;
  int get totalCount => pendingSteers.length + queuedMessages.length;

  /// 面向队列面板的展示顺序：即将引导项置顶，其后按入队先后排列排队项。
  List<QueuedChatMessage> get allItems => [...pendingSteers, ...queuedMessages];

  ConversationMessageQueueState copyWith({
    List<QueuedChatMessage>? pendingSteers,
    List<QueuedChatMessage>? queuedMessages,
    bool? paused,
  }) {
    final nextSteers = pendingSteers ?? this.pendingSteers;
    final nextQueued = queuedMessages ?? this.queuedMessages;
    return ConversationMessageQueueState(
      pendingSteers: List.unmodifiable(nextSteers),
      queuedMessages: List.unmodifiable(nextQueued),
      // 队列彻底清空后不再保留暂停态，避免下次新入队误显示暂停。
      paused: nextQueued.isEmpty ? false : (paused ?? this.paused),
    );
  }
}

/// 撤回排队消息到输入框时传递的轻量请求，通过 [revision] 保证连续操作必触发回填。
class ChatRecallDraft {
  const ChatRecallDraft({
    required this.conversationId,
    required this.text,
    required this.attachments,
    required this.revision,
  });

  final String conversationId;
  final String text;
  final List<Attachment> attachments;
  final int revision;
}

/// 按会话隔离的内存待发送队列仓储（纯状态机，便于单元测试）。
///
/// 职责边界：
/// - 输入：入队、提交引导、提升排队项为引导、移除、按原位恢复撤销、出队与暂停控制。
/// - 输出：不可变的 [ConversationMessageQueueState] 快照及被取出/移除的条目。
/// - 副作用：无 IO，仅维护内存中的每会话队列映射。
class ChatMessageQueueStore {
  final Map<String, ConversationMessageQueueState> _queues = {};

  ConversationMessageQueueState stateFor(String conversationId) =>
      _queues[conversationId] ?? const ConversationMessageQueueState();

  bool hasPendingSteers(String conversationId) =>
      stateFor(conversationId).hasPendingSteers;

  bool hasAutoDequeueableMessage(String conversationId) {
    final queue = stateFor(conversationId);
    return !queue.paused && queue.hasQueuedMessages;
  }

  /// 向普通排队区追加一条消息；不会自动改变已有暂停标记外的引导区。
  ConversationMessageQueueState enqueue(
    QueuedChatMessage message, {
    bool resumeIfPaused = false,
  }) {
    final current = stateFor(message.conversationId);
    final item = message.copyWith(kind: QueuedMessageKind.queue);
    final next = current.copyWith(
      queuedMessages: [...current.queuedMessages, item],
      paused: resumeIfPaused ? false : current.paused,
    );
    return _save(message.conversationId, next);
  }

  /// 向引导区追加一条待注入的引导消息。
  ConversationMessageQueueState enqueueSteer(QueuedChatMessage message) {
    final current = stateFor(message.conversationId);
    final item = message.copyWith(kind: QueuedMessageKind.steering);
    final next = current.copyWith(
      pendingSteers: [...current.pendingSteers, item],
      paused: false,
    );
    return _save(message.conversationId, next);
  }

  /// 把排队区指定条目移出并提升为引导消息；未找到时返回 null。
  QueuedChatMessage? promoteQueuedToSteer(
    String conversationId,
    String messageId,
  ) {
    final current = stateFor(conversationId);
    final index = current.queuedMessages.indexWhere(
      (item) => item.id == messageId,
    );
    if (index < 0) return null;
    final promoted = current.queuedMessages[index].copyWith(
      kind: QueuedMessageKind.steering,
    );
    final remaining = [
      for (var i = 0; i < current.queuedMessages.length; i++)
        if (i != index) current.queuedMessages[i],
    ];
    _save(
      conversationId,
      current.copyWith(
        pendingSteers: [...current.pendingSteers, promoted],
        queuedMessages: remaining,
        paused: false,
      ),
    );
    return promoted;
  }

  /// 从引导区或排队区移除指定条目，返回原条目与原索引（供撤销或撤回编辑使用）。
  ({QueuedChatMessage message, int index})? remove(
    String conversationId,
    String messageId,
  ) {
    final current = stateFor(conversationId);
    final steerIndex = current.pendingSteers.indexWhere(
      (item) => item.id == messageId,
    );
    if (steerIndex >= 0) {
      final removed = current.pendingSteers[steerIndex];
      final nextSteers = [
        for (var i = 0; i < current.pendingSteers.length; i++)
          if (i != steerIndex) current.pendingSteers[i],
      ];
      _save(conversationId, current.copyWith(pendingSteers: nextSteers));
      return (message: removed, index: steerIndex);
    }
    final queueIndex = current.queuedMessages.indexWhere(
      (item) => item.id == messageId,
    );
    if (queueIndex >= 0) {
      final removed = current.queuedMessages[queueIndex];
      final nextQueued = [
        for (var i = 0; i < current.queuedMessages.length; i++)
          if (i != queueIndex) current.queuedMessages[i],
      ];
      _save(conversationId, current.copyWith(queuedMessages: nextQueued));
      return (message: removed, index: queueIndex);
    }
    return null;
  }

  /// 将此前移除的条目按类型恢复回原位置（撤销删除或发送前置失败回滚）。
  ConversationMessageQueueState restore(
    QueuedChatMessage message, {
    int? index,
  }) {
    final current = stateFor(message.conversationId);
    if (current.pendingSteers.any((item) => item.id == message.id) ||
        current.queuedMessages.any((item) => item.id == message.id)) {
      return current;
    }
    if (message.isSteering) {
      final list = List<QueuedChatMessage>.of(current.pendingSteers);
      final target = index == null ? 0 : index.clamp(0, list.length);
      list.insert(target, message);
      return _save(
        message.conversationId,
        current.copyWith(pendingSteers: list),
      );
    }
    final list = List<QueuedChatMessage>.of(current.queuedMessages);
    final target = index == null ? 0 : index.clamp(0, list.length);
    list.insert(target, message);
    return _save(
      message.conversationId,
      current.copyWith(queuedMessages: list),
    );
  }

  /// 消费并清空当前全部待注入引导消息（运行在安全边界批量接管）。
  List<QueuedChatMessage> drainPendingSteers(String conversationId) {
    final current = stateFor(conversationId);
    if (current.pendingSteers.isEmpty) return const [];
    final drained = current.pendingSteers;
    _save(conversationId, current.copyWith(pendingSteers: const []));
    return drained;
  }

  /// 取出队首 1 条排队消息（逐条模式）；暂停或为空时返回 null。
  QueuedChatMessage? takeNextQueued(
    String conversationId, {
    bool ignorePaused = false,
  }) {
    final current = stateFor(conversationId);
    if (!ignorePaused && current.paused) return null;
    if (current.queuedMessages.isEmpty) return null;
    final head = current.queuedMessages.first;
    _save(
      conversationId,
      current.copyWith(
        queuedMessages: current.queuedMessages.sublist(1),
        paused: false,
      ),
    );
    return head;
  }

  /// 手动停止或异常中断时：未送出的引导项回退到队首保留，且整队进入暂停态防止自动连发。
  ConversationMessageQueueState pauseAfterInterruption(String conversationId) {
    final current = stateFor(conversationId);
    if (current.isEmpty) return current;
    final demoted = [
      for (final item in current.pendingSteers)
        item.copyWith(kind: QueuedMessageKind.queue),
      ...current.queuedMessages,
    ];
    return _save(
      conversationId,
      ConversationMessageQueueState(
        pendingSteers: const [],
        queuedMessages: List.unmodifiable(demoted),
        paused: demoted.isNotEmpty,
      ),
    );
  }

  /// 解除暂停态（用于用户主动点「继续发送」或重新发送新消息时）。
  ConversationMessageQueueState resume(String conversationId) {
    final current = stateFor(conversationId);
    if (!current.paused) return current;
    return _save(conversationId, current.copyWith(paused: false));
  }

  void clearConversation(String conversationId) {
    _queues.remove(conversationId);
  }

  /// 应用启动恢复：载入全部已持久化排队消息（默认按 `paused = true` 挂起，等待用户决定）。
  void restorePersistedQueues(
    Map<String, ConversationMessageQueueState> restored,
  ) {
    for (final entry in restored.entries) {
      if (entry.value.isEmpty) continue;
      // 若内存里已有活跃条目则保留内存优先，避免覆盖用户刚发出的新消息
      if (_queues.containsKey(entry.key) && _queues[entry.key]!.isNotEmpty) {
        continue;
      }
      _queues[entry.key] = entry.value;
    }
  }

  ConversationMessageQueueState _save(
    String conversationId,
    ConversationMessageQueueState next,
  ) {
    if (next.isEmpty) {
      _queues.remove(conversationId);
      return const ConversationMessageQueueState();
    }
    _queues[conversationId] = next;
    return next;
  }
}
