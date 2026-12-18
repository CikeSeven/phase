import '../../data/models/attachment.dart';
import '../../data/models/generation_speed.dart';
import '../../data/models/message_part.dart';
import 'chat_message_queue.dart';
import 'context/context_builder.dart';
import 'conversation_status.dart';
import 'model_retry.dart';
import 'streaming_tool_call.dart';

/// 聊天页的当前会话投影，以及其他会话各自保留的运行展示状态。
class ChatState {
  const ChatState({
    this.streamingParts = const [],
    this.streamingToolCalls = const {},
    this.attachments = const {},
    this.isGenerating = false,
    this.runningConversationId,
    this.runningRunId,
    this.streamingMessageId,
    this.generationSpeed,
    this.retry,
    this.savingPermissionMode = false,
    this.contextBuild,
    this.contextConversationId,
    this.summarizing = false,
    this.messageQueue = const ConversationMessageQueueState(),
    this.activeConversationId,
    this.sessions = const {},
    this.completedConversationIds = const {},
    this.pausedCompletionConversationIds = const {},
    this.awaitingBackgroundTaskConversationIds = const {},
  });

  final List<MessagePart> streamingParts;
  final Map<String, StreamingToolCall> streamingToolCalls;
  final Map<String, Attachment> attachments;
  final bool isGenerating;
  final String? runningConversationId;
  final String? runningRunId;
  final String? streamingMessageId;
  final GenerationSpeedSnapshot? generationSpeed;
  final ModelRetryState? retry;
  final bool savingPermissionMode;
  final ContextBuild? contextBuild;
  final String? contextConversationId;
  final bool summarizing;
  final ConversationMessageQueueState messageQueue;
  final String? activeConversationId;
  final Map<String, ChatSessionState> sessions;
  final Set<String> completedConversationIds;

  /// 已暂停或阻塞后台任务自动续答的会话 ID 集合（供编排层判定是否仍在等待续答）。
  final Set<String> pausedCompletionConversationIds;

  /// 当前处于「等待归属本轮的后台任务完成续答」状态的会话 ID 集合。
  final Set<String> awaitingBackgroundTaskConversationIds;

  List<String> get runningConversationIds {
    final activeRunning = isGenerating && activeConversationId != null;
    final ids = [
      for (final entry in sessions.entries)
        if (entry.value.isGenerating) entry.key,
    ];
    if (activeRunning && !ids.contains(activeConversationId)) {
      ids.add(activeConversationId!);
    }
    return ids;
  }

  /// 某会话是否正在运行模型/工具/重试（包含当前正在生成或后台会话正在生成）。
  bool isConversationRunning(String conversationId) {
    if (activeConversationId == conversationId &&
        (isGenerating || retry != null)) {
      return true;
    }
    final session = sessions[conversationId];
    return session?.isGenerating == true || session?.retry != null;
  }

  /// 某会话是否正在等待归属本轮的后台任务完成并自动续答。
  bool isConversationAwaitingBackgroundTasks(String conversationId) =>
      awaitingBackgroundTaskConversationIds.contains(conversationId);

  /// 某会话是否处于活跃推进中（正在生成或等待后台任务续答）。
  bool isConversationActive(String conversationId) =>
      isConversationRunning(conversationId) ||
      isConversationAwaitingBackgroundTasks(conversationId);

  /// 查询指定会话的统一宏观活动阶段；`null` 对应尚未落库的新会话草稿。
  ConversationActivityPhase conversationPhase(String? conversationId) {
    if (conversationId == null) {
      return activeConversationId == null && (isGenerating || retry != null)
          ? ConversationActivityPhase.generating
          : ConversationActivityPhase.idle;
    }
    if (isConversationRunning(conversationId)) {
      return ConversationActivityPhase.generating;
    }
    if (isConversationAwaitingBackgroundTasks(conversationId)) {
      return ConversationActivityPhase.awaitingBackgroundTasks;
    }
    return ConversationActivityPhase.idle;
  }

  /// 某会话是否刚刚彻底完成任务且尚未被用户点开查看。
  bool isConversationCompleted(String conversationId) {
    if (activeConversationId == conversationId ||
        isConversationActive(conversationId)) {
      return false;
    }
    return completedConversationIds.contains(conversationId);
  }

  /// 返回指定会话的统一运行与队列状态快照。
  ConversationStatus statusForConversation(String? conversationId) {
    if (conversationId == null) {
      return ConversationStatus(
        conversationId: null,
        isGenerating:
            activeConversationId == null && (isGenerating || retry != null),
      );
    }
    final generating = isConversationRunning(conversationId);
    final awaiting = isConversationAwaitingBackgroundTasks(conversationId);
    final paused = pausedCompletionConversationIds.contains(conversationId);
    return ConversationStatus(
      conversationId: conversationId,
      isGenerating: generating,
      awaitingBackgroundTasks: awaiting,
      isCompletedUnread: isConversationCompleted(conversationId),
      completionsPaused: paused,
      messageQueue: forConversation(conversationId).messageQueue,
    );
  }

  ChatState markConversationCompleted(String conversationId) {
    if (completedConversationIds.contains(conversationId)) return this;
    return _copyRaw(
      completedConversationIds: {...completedConversationIds, conversationId},
    );
  }

  ChatState clearCompleted(String conversationId) {
    if (!completedConversationIds.contains(conversationId)) return this;
    return _copyRaw(
      completedConversationIds: {...completedConversationIds}
        ..remove(conversationId),
    );
  }

  /// 读取指定会话中正在流式接收的工具调用快照；用于工具卡片局部订阅与无闪烁过渡。
  StreamingToolCall? streamingToolCallFor(
    String? conversationId,
    String toolCallId,
  ) {
    if (conversationId != null) {
      final session = sessions[conversationId];
      if (session != null) return session.streamingToolCalls[toolCallId];
      if (activeConversationId != conversationId) return null;
    }
    return streamingToolCalls[toolCallId];
  }

  ChatState forConversation(String? conversationId) {
    if (conversationId == null) {
      return ChatState(
        activeConversationId: null,
        sessions: sessions,
        completedConversationIds: completedConversationIds,
        pausedCompletionConversationIds: pausedCompletionConversationIds,
        awaitingBackgroundTaskConversationIds:
            awaitingBackgroundTaskConversationIds,
      );
    }
    final session = sessions[conversationId];
    return ChatState(
      streamingParts: session?.streamingParts ?? const [],
      streamingToolCalls: session?.streamingToolCalls ?? const {},
      attachments: session?.attachments ?? const {},
      isGenerating: session?.isGenerating ?? false,
      runningConversationId: session?.runningConversationId,
      runningRunId: session?.runningRunId,
      streamingMessageId: session?.streamingMessageId,
      generationSpeed: session?.generationSpeed,
      retry: session?.retry,
      savingPermissionMode: session?.savingPermissionMode ?? false,
      contextBuild: session?.contextBuild,
      contextConversationId: session?.contextConversationId,
      summarizing: session?.summarizing ?? false,
      messageQueue:
          session?.messageQueue ?? const ConversationMessageQueueState(),
      activeConversationId: conversationId,
      sessions: sessions,
      completedConversationIds: completedConversationIds,
      pausedCompletionConversationIds: pausedCompletionConversationIds,
      awaitingBackgroundTaskConversationIds:
          awaitingBackgroundTaskConversationIds,
    );
  }

  ChatState selectConversation(String? conversationId) {
    final retained = {
      for (final entry in sessions.entries)
        if (entry.key == conversationId ||
            entry.value.isGenerating ||
            entry.value.messageQueue.isNotEmpty)
          entry.key: entry.value,
    };
    return forConversation(conversationId)._copyRaw(sessions: retained);
  }

  ChatState removeConversation(String conversationId) {
    if (activeConversationId == conversationId) return this;
    return _copyRaw(sessions: {...sessions}..remove(conversationId));
  }

  ChatState updateConversation(
    String conversationId,
    ChatState Function(ChatState state) update,
  ) {
    final changed = update(forConversation(conversationId));
    final mergedSessions = {
      ...sessions,
      conversationId: ChatSessionState.fromState(changed),
    };
    if (activeConversationId == conversationId) {
      return changed._copyRaw(
        activeConversationId: activeConversationId,
        sessions: mergedSessions,
        completedConversationIds: changed.completedConversationIds,
        pausedCompletionConversationIds:
            changed.pausedCompletionConversationIds,
        awaitingBackgroundTaskConversationIds:
            changed.awaitingBackgroundTaskConversationIds,
      );
    }
    return _copyRaw(
      sessions: mergedSessions,
      completedConversationIds: changed.completedConversationIds,
      pausedCompletionConversationIds: changed.pausedCompletionConversationIds,
      awaitingBackgroundTaskConversationIds:
          changed.awaitingBackgroundTaskConversationIds,
    );
  }

  ChatState copyWith({
    List<MessagePart>? streamingParts,
    Map<String, StreamingToolCall>? streamingToolCalls,
    Map<String, Attachment>? attachments,
    bool? isGenerating,
    String? runningConversationId,
    String? runningRunId,
    String? streamingMessageId,
    GenerationSpeedSnapshot? generationSpeed,
    bool clearGenerationSpeed = false,
    bool clearStreaming = false,
    bool clearStreamingToolCalls = false,
    bool clearRun = false,
    ModelRetryState? retry,
    bool clearRetry = false,
    bool? savingPermissionMode,
    ContextBuild? contextBuild,
    String? contextConversationId,
    bool? summarizing,
    ConversationMessageQueueState? messageQueue,
    bool clearContext = false,
    Map<String, ChatSessionState>? sessions,
    Set<String>? completedConversationIds,
    Set<String>? pausedCompletionConversationIds,
    Set<String>? awaitingBackgroundTaskConversationIds,
  }) {
    final updated = _copyRaw(
      streamingParts: clearStreaming
          ? const []
          : streamingParts ?? this.streamingParts,
      streamingToolCalls: (clearStreamingToolCalls || clearRun)
          ? const {}
          : streamingToolCalls ?? this.streamingToolCalls,
      attachments: attachments ?? this.attachments,
      isGenerating: isGenerating ?? this.isGenerating,
      runningConversationId:
          runningConversationId ?? this.runningConversationId,
      runningRunId: runningRunId ?? this.runningRunId,
      streamingMessageId: streamingMessageId ?? this.streamingMessageId,
      generationSpeed: clearGenerationSpeed
          ? null
          : generationSpeed ??
                (clearRun && this.generationSpeed?.isStreaming == true
                    ? this.generationSpeed!.copyWith(isStreaming: false)
                    : this.generationSpeed),
      clearGenerationSpeed: clearGenerationSpeed,
      retry: retry ?? this.retry,
      savingPermissionMode: savingPermissionMode ?? this.savingPermissionMode,
      contextBuild: contextBuild ?? this.contextBuild,
      contextConversationId:
          contextConversationId ?? this.contextConversationId,
      summarizing: clearRun ? false : summarizing ?? this.summarizing,
      messageQueue: messageQueue ?? this.messageQueue,
      sessions: sessions ?? this.sessions,
      completedConversationIds:
          completedConversationIds ?? this.completedConversationIds,
      pausedCompletionConversationIds:
          pausedCompletionConversationIds ??
          this.pausedCompletionConversationIds,
      awaitingBackgroundTaskConversationIds:
          awaitingBackgroundTaskConversationIds ??
          this.awaitingBackgroundTaskConversationIds,
      clearRun: clearRun,
      clearStreaming: clearStreaming,
      clearRetry: clearRetry || clearRun,
      clearContext: clearContext,
    );
    final conversationId = updated.activeConversationId;
    if (conversationId == null) return updated;
    return updated._copyRaw(
      sessions: {
        ...updated.sessions,
        conversationId: ChatSessionState.fromState(updated),
      },
    );
  }

  ChatState _copyRaw({
    List<MessagePart>? streamingParts,
    Map<String, StreamingToolCall>? streamingToolCalls,
    Map<String, Attachment>? attachments,
    bool? isGenerating,
    String? runningConversationId,
    String? runningRunId,
    String? streamingMessageId,
    GenerationSpeedSnapshot? generationSpeed,
    bool clearGenerationSpeed = false,
    ModelRetryState? retry,
    bool? savingPermissionMode,
    ContextBuild? contextBuild,
    String? contextConversationId,
    bool? summarizing,
    ConversationMessageQueueState? messageQueue,
    bool clearRun = false,
    bool clearStreaming = false,
    bool clearRetry = false,
    bool clearContext = false,
    String? activeConversationId,
    Map<String, ChatSessionState>? sessions,
    Set<String>? completedConversationIds,
    Set<String>? pausedCompletionConversationIds,
    Set<String>? awaitingBackgroundTaskConversationIds,
  }) => ChatState(
    streamingParts: streamingParts ?? this.streamingParts,
    streamingToolCalls: streamingToolCalls ?? this.streamingToolCalls,
    attachments: attachments ?? this.attachments,
    isGenerating: isGenerating ?? this.isGenerating,
    runningConversationId: clearRun
        ? null
        : runningConversationId ?? this.runningConversationId,
    runningRunId: clearRun ? null : runningRunId ?? this.runningRunId,
    streamingMessageId: clearStreaming
        ? null
        : streamingMessageId ?? this.streamingMessageId,
    generationSpeed: clearGenerationSpeed
        ? null
        : generationSpeed ?? this.generationSpeed,
    retry: clearRetry ? null : retry ?? this.retry,
    savingPermissionMode: savingPermissionMode ?? this.savingPermissionMode,
    contextBuild: clearContext ? null : contextBuild ?? this.contextBuild,
    contextConversationId: clearContext
        ? null
        : contextConversationId ?? this.contextConversationId,
    summarizing: summarizing ?? this.summarizing,
    messageQueue: messageQueue ?? this.messageQueue,
    activeConversationId: activeConversationId ?? this.activeConversationId,
    sessions: sessions ?? this.sessions,
    completedConversationIds:
        completedConversationIds ?? this.completedConversationIds,
    pausedCompletionConversationIds:
        pausedCompletionConversationIds ?? this.pausedCompletionConversationIds,
    awaitingBackgroundTaskConversationIds:
        awaitingBackgroundTaskConversationIds ??
        this.awaitingBackgroundTaskConversationIds,
  );
}

/// Persistable-in-memory view for one conversation; message history stays in
/// the repository and only transient run presentation is retained here.
class ChatSessionState {
  const ChatSessionState({
    required this.streamingParts,
    this.streamingToolCalls = const {},
    required this.attachments,
    required this.isGenerating,
    required this.runningConversationId,
    this.runningRunId,
    required this.streamingMessageId,
    this.generationSpeed,
    required this.retry,
    required this.savingPermissionMode,
    required this.contextBuild,
    required this.contextConversationId,
    required this.summarizing,
    this.messageQueue = const ConversationMessageQueueState(),
  });

  final List<MessagePart> streamingParts;
  final Map<String, StreamingToolCall> streamingToolCalls;
  final Map<String, Attachment> attachments;
  final bool isGenerating;
  final String? runningConversationId;
  final String? runningRunId;
  final String? streamingMessageId;
  final GenerationSpeedSnapshot? generationSpeed;
  final ModelRetryState? retry;
  final bool savingPermissionMode;
  final ContextBuild? contextBuild;
  final String? contextConversationId;
  final bool summarizing;
  final ConversationMessageQueueState messageQueue;

  factory ChatSessionState.fromState(ChatState state) => ChatSessionState(
    streamingParts: state.streamingParts,
    streamingToolCalls: state.streamingToolCalls,
    attachments: state.attachments,
    isGenerating: state.isGenerating,
    runningConversationId: state.runningConversationId,
    runningRunId: state.runningRunId,
    streamingMessageId: state.streamingMessageId,
    generationSpeed: state.generationSpeed,
    retry: state.retry,
    savingPermissionMode: state.savingPermissionMode,
    contextBuild: state.contextBuild,
    contextConversationId: state.contextConversationId,
    summarizing: state.summarizing,
    messageQueue: state.messageQueue,
  );
}
