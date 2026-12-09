import '../../data/models/attachment.dart';
import '../../data/models/message_part.dart';
import 'context/context_builder.dart';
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
    this.streamingMessageId,
    this.retry,
    this.savingPermissionMode = false,
    this.contextBuild,
    this.contextConversationId,
    this.summarizing = false,
    this.activeConversationId,
    this.sessions = const {},
    this.completedConversationIds = const {},
    this.pausedCompletionConversationIds = const {},
  });

  final List<MessagePart> streamingParts;
  final Map<String, StreamingToolCall> streamingToolCalls;
  final Map<String, Attachment> attachments;
  final bool isGenerating;
  final String? runningConversationId;
  final String? streamingMessageId;
  final ModelRetryState? retry;
  final bool savingPermissionMode;
  final ContextBuild? contextBuild;
  final String? contextConversationId;
  final bool summarizing;
  final String? activeConversationId;
  final Map<String, ChatSessionState> sessions;
  final Set<String> completedConversationIds;

  /// 已暂停或阻塞后台任务自动续答的会话 ID 集合（供编排层判定是否仍在等待续答）。
  final Set<String> pausedCompletionConversationIds;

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

  /// 某会话是否正在运行（包含当前正在生成或后台会话正在生成）。
  bool isConversationRunning(String conversationId) {
    if (activeConversationId == conversationId &&
        (isGenerating || retry != null)) {
      return true;
    }
    final session = sessions[conversationId];
    return session?.isGenerating == true || session?.retry != null;
  }

  /// 某会话是否刚刚完成任务且尚未被用户点开查看。
  bool isConversationCompleted(String conversationId) {
    if (activeConversationId == conversationId ||
        isConversationRunning(conversationId)) {
      return false;
    }
    return completedConversationIds.contains(conversationId);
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
      );
    }
    final session = sessions[conversationId];
    return ChatState(
      streamingParts: session?.streamingParts ?? const [],
      streamingToolCalls: session?.streamingToolCalls ?? const {},
      attachments: session?.attachments ?? const {},
      isGenerating: session?.isGenerating ?? false,
      runningConversationId: session?.runningConversationId,
      streamingMessageId: session?.streamingMessageId,
      retry: session?.retry,
      savingPermissionMode: session?.savingPermissionMode ?? false,
      contextBuild: session?.contextBuild,
      contextConversationId: session?.contextConversationId,
      summarizing: session?.summarizing ?? false,
      activeConversationId: conversationId,
      sessions: sessions,
      completedConversationIds: completedConversationIds,
      pausedCompletionConversationIds: pausedCompletionConversationIds,
    );
  }

  ChatState selectConversation(String? conversationId) {
    final retained = {
      for (final entry in sessions.entries)
        if (entry.key == conversationId || entry.value.isGenerating)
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
      );
    }
    return _copyRaw(
      sessions: mergedSessions,
      completedConversationIds: changed.completedConversationIds,
      pausedCompletionConversationIds: changed.pausedCompletionConversationIds,
    );
  }

  ChatState copyWith({
    List<MessagePart>? streamingParts,
    Map<String, StreamingToolCall>? streamingToolCalls,
    Map<String, Attachment>? attachments,
    bool? isGenerating,
    String? runningConversationId,
    String? streamingMessageId,
    bool clearStreaming = false,
    bool clearStreamingToolCalls = false,
    bool clearRun = false,
    ModelRetryState? retry,
    bool clearRetry = false,
    bool? savingPermissionMode,
    ContextBuild? contextBuild,
    String? contextConversationId,
    bool? summarizing,
    bool clearContext = false,
    Map<String, ChatSessionState>? sessions,
    Set<String>? completedConversationIds,
    Set<String>? pausedCompletionConversationIds,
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
      streamingMessageId: streamingMessageId ?? this.streamingMessageId,
      retry: retry ?? this.retry,
      savingPermissionMode: savingPermissionMode ?? this.savingPermissionMode,
      contextBuild: contextBuild ?? this.contextBuild,
      contextConversationId:
          contextConversationId ?? this.contextConversationId,
      summarizing: clearRun ? false : summarizing ?? this.summarizing,
      sessions: sessions ?? this.sessions,
      completedConversationIds:
          completedConversationIds ?? this.completedConversationIds,
      pausedCompletionConversationIds:
          pausedCompletionConversationIds ??
          this.pausedCompletionConversationIds,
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
    String? streamingMessageId,
    ModelRetryState? retry,
    bool? savingPermissionMode,
    ContextBuild? contextBuild,
    String? contextConversationId,
    bool? summarizing,
    bool clearRun = false,
    bool clearStreaming = false,
    bool clearRetry = false,
    bool clearContext = false,
    String? activeConversationId,
    Map<String, ChatSessionState>? sessions,
    Set<String>? completedConversationIds,
    Set<String>? pausedCompletionConversationIds,
  }) => ChatState(
    streamingParts: streamingParts ?? this.streamingParts,
    streamingToolCalls: streamingToolCalls ?? this.streamingToolCalls,
    attachments: attachments ?? this.attachments,
    isGenerating: isGenerating ?? this.isGenerating,
    runningConversationId: clearRun
        ? null
        : runningConversationId ?? this.runningConversationId,
    streamingMessageId: clearStreaming
        ? null
        : streamingMessageId ?? this.streamingMessageId,
    retry: clearRetry ? null : retry ?? this.retry,
    savingPermissionMode: savingPermissionMode ?? this.savingPermissionMode,
    contextBuild: clearContext ? null : contextBuild ?? this.contextBuild,
    contextConversationId: clearContext
        ? null
        : contextConversationId ?? this.contextConversationId,
    summarizing: summarizing ?? this.summarizing,
    activeConversationId: activeConversationId ?? this.activeConversationId,
    sessions: sessions ?? this.sessions,
    completedConversationIds:
        completedConversationIds ?? this.completedConversationIds,
    pausedCompletionConversationIds:
        pausedCompletionConversationIds ?? this.pausedCompletionConversationIds,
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
    required this.streamingMessageId,
    required this.retry,
    required this.savingPermissionMode,
    required this.contextBuild,
    required this.contextConversationId,
    required this.summarizing,
  });

  final List<MessagePart> streamingParts;
  final Map<String, StreamingToolCall> streamingToolCalls;
  final Map<String, Attachment> attachments;
  final bool isGenerating;
  final String? runningConversationId;
  final String? streamingMessageId;
  final ModelRetryState? retry;
  final bool savingPermissionMode;
  final ContextBuild? contextBuild;
  final String? contextConversationId;
  final bool summarizing;

  factory ChatSessionState.fromState(ChatState state) => ChatSessionState(
    streamingParts: state.streamingParts,
    streamingToolCalls: state.streamingToolCalls,
    attachments: state.attachments,
    isGenerating: state.isGenerating,
    runningConversationId: state.runningConversationId,
    streamingMessageId: state.streamingMessageId,
    retry: state.retry,
    savingPermissionMode: state.savingPermissionMode,
    contextBuild: state.contextBuild,
    contextConversationId: state.contextConversationId,
    summarizing: state.summarizing,
  );
}
