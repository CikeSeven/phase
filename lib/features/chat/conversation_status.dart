import 'dart:convert';

import '../../data/models/chat_message.dart';
import '../../data/models/command_task.dart';
import '../../data/models/message_part.dart';
import 'chat_message_queue.dart';

/// 会话统一运行状态与后台任务续答判定纯函数模块。
///
/// 职责边界：
/// - 输入：持久化分支消息 [ChatMessage]、后台任务快照 [CommandTask] 与会话级暂停/错误标记。
/// - 输出：[ConversationActivityPhase] / [ConversationStatus] 状态值对象、回答区归组映射
///   （供消息投影与编排共享）以及「是否正在等待后台任务自动续答」的统一判定结果。
/// - 副作用：无任何 IO 或状态变更，供控制器、消息投影、编排层、输入栏与侧栏共用单一事实来源。

/// 单个会话的宏观活动阶段。
enum ConversationActivityPhase {
  /// 空闲：无运行中操作，也无归属当前回答的待续答后台任务。
  idle,

  /// 生成中：模型流式回复、工具执行、重试等待或上下文整理正在进行。
  generating,

  /// 等待后台任务：本轮回复已暂告段落，但存在归属当前回答且完成后将自动续答的后台任务。
  awaitingBackgroundTasks;

  bool get isGenerating => this == ConversationActivityPhase.generating;

  bool get isAwaitingBackgroundTasks =>
      this == ConversationActivityPhase.awaitingBackgroundTasks;

  /// 会话整体仍处于推进中（正在生成或等待后台任务续答）。
  bool get isActive => isGenerating || isAwaitingBackgroundTasks;
}

/// 单个会话对外暴露的统一运行与队列状态快照。
class ConversationStatus {
  const ConversationStatus({
    required this.conversationId,
    this.isGenerating = false,
    this.awaitingBackgroundTasks = false,
    this.isCompletedUnread = false,
    this.completionsPaused = false,
    this.hasCompletionError = false,
    this.messageQueue = const ConversationMessageQueueState(),
  });

  final String? conversationId;
  final bool isGenerating;
  final bool awaitingBackgroundTasks;
  final bool isCompletedUnread;
  final bool completionsPaused;
  final bool hasCompletionError;
  final ConversationMessageQueueState messageQueue;

  ConversationActivityPhase get phase {
    if (isGenerating) return ConversationActivityPhase.generating;
    if (awaitingBackgroundTasks) {
      return ConversationActivityPhase.awaitingBackgroundTasks;
    }
    return ConversationActivityPhase.idle;
  }

  /// 会话是否仍处于活跃状态（正在生成或等待后台任务续答）。
  bool get isActive => isGenerating || awaitingBackgroundTasks;

  /// 输入栏是否应启用排队/引导发送模式。
  bool get usesQueueComposer => isActive;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ConversationStatus &&
          conversationId == other.conversationId &&
          isGenerating == other.isGenerating &&
          awaitingBackgroundTasks == other.awaitingBackgroundTasks &&
          isCompletedUnread == other.isCompletedUnread &&
          completionsPaused == other.completionsPaused &&
          hasCompletionError == other.hasCompletionError &&
          messageQueue == other.messageQueue;

  @override
  int get hashCode => Object.hash(
    conversationId,
    isGenerating,
    awaitingBackgroundTasks,
    isCompletedUnread,
    completionsPaused,
    hasCompletionError,
    messageQueue,
  );
}

/// 判断单条后台任务是否仍处于「完成后将自动续答」的等待态。
///
/// 满足任一条件即视为等待续答：
/// - 仍在活跃执行（starting / running / stopping）且开启了 `notifyOnCompletion`；
/// - 刚结束并处于 `TaskCompletionDelivery.pending` 排队等待续答领取空窗期。
bool isTaskAwaitingContinuation(CommandTask task) =>
    (task.notifyOnCompletion && task.status.active) ||
    task.completionDelivery == TaskCompletionDelivery.pending;

/// 判断指定会话是否存在待领取的后台任务完成续答通知（包含无 toolCallId 的手动任务）。
bool hasPendingTaskContinuation({
  required String conversationId,
  required List<CommandTask> tasks,
  bool completionsPaused = false,
  bool hasCompletionError = false,
}) {
  if (completionsPaused || hasCompletionError || tasks.isEmpty) return false;
  for (final task in tasks) {
    if (task.conversationId == conversationId &&
        task.completionDelivery == TaskCompletionDelivery.pending) {
      return true;
    }
  }
  return false;
}

/// 基于末尾合并回答区提取出的 [toolCallIds]，判断该会话是否仍在等待归属本轮的后台任务。
bool hasAwaitingBackgroundTasksForToolCallIds({
  required String conversationId,
  required Set<String> toolCallIds,
  required List<CommandTask> tasks,
  bool completionsPaused = false,
  bool hasCompletionError = false,
}) {
  if (completionsPaused ||
      hasCompletionError ||
      toolCallIds.isEmpty ||
      tasks.isEmpty) {
    return false;
  }
  for (final task in tasks) {
    if (task.conversationId != conversationId) continue;
    final tcId = task.toolCallId;
    if (tcId == null || !toolCallIds.contains(tcId)) continue;
    if (isTaskAwaitingContinuation(task)) return true;
  }
  return false;
}

/// 判断指定（末条）助手消息是否仍有归属本轮、且完成后将自动续答的后台任务在等待中。
///
/// 满足任一即视为尚未完全结束：
/// - 本消息内启动的后台任务仍在活跃执行（starting / running / stopping）且 `notifyOnCompletion == true`；
/// - 本消息内启动的后台任务刚结束，处于 `TaskCompletionDelivery.pending` 正在排队调度续答。
/// 若消息已失败/停止、会话已暂停自动续答或续答出错阻塞，则不再视为等待中。
bool hasAwaitingBackgroundTasks({
  required ChatMessage message,
  required List<CommandTask> tasks,
  bool completionsPaused = false,
  bool hasCompletionError = false,
}) {
  if (completionsPaused || hasCompletionError) return false;
  if (message.role != ChatRole.assistant) return false;
  if (message.status == MessageStatus.failed ||
      message.status == MessageStatus.cancelled) {
    return false;
  }
  if (tasks.isEmpty) return false;
  final toolIds = <String>{
    for (final part in message.parts)
      if (part is ToolCallPart) part.toolCallId,
  };
  return hasAwaitingBackgroundTasksForToolCallIds(
    conversationId: message.conversationId,
    toolCallIds: toolIds,
    tasks: tasks,
    completionsPaused: completionsPaused,
    hasCompletionError: hasCompletionError,
  );
}

/// 计算同一次运行中已被后续重试替代、在消息投影里需隐藏的失败提示及前置失败助手消息 ID。
Set<String> resolveHiddenRetryMessageIds(List<ChatMessage> branch) {
  final tail = branch.length - 1;
  final hidden = <String>{};
  for (var index = 0; index < tail; index++) {
    final notice = branch[index];
    final next = branch[index + 1];
    if (notice.role != ChatRole.system ||
        notice.status != MessageStatus.failed ||
        notice.runId == null ||
        next.role != ChatRole.assistant ||
        next.parentId != notice.id ||
        next.runId != notice.runId) {
      continue;
    }
    hidden.add(notice.id);
    if (index > 0) {
      final failed = branch[index - 1];
      if (failed.id == notice.parentId &&
          failed.role == ChatRole.assistant &&
          failed.status == MessageStatus.failed) {
        hidden.add(failed.id);
      }
    }
  }
  return hidden;
}

/// 计算分支内助手消息的回答区归组映射：完成通知只延续其任务来源的回答区，
/// 新用户输入或其他回答区会截断归组。
Map<String, String> resolveAnswerGroups(List<ChatMessage> messages) {
  final groups = <String, String>{};
  final runGroups = <String, String>{};
  final taskOrigins = <String, ({String group, String? userMessageId})>{};
  String? userMessageId;
  String? previousGroup;
  for (final message in messages) {
    if (message.role == ChatRole.user) {
      userMessageId = message.id;
      previousGroup = null;
    }
    final runId = message.runId;
    if (runId != null && message.role == ChatRole.system) {
      final continuationGroup = previousGroup;
      final taskIds = _completedTaskIds(message);
      if (taskIds != null) {
        final continuesAnswer =
            continuationGroup != null &&
            (runGroups[runId] == null ||
                runGroups[runId] == continuationGroup) &&
            taskIds.isNotEmpty &&
            taskIds.every((id) {
              final origin = taskOrigins[id];
              return origin != null &&
                  origin.group == continuationGroup &&
                  origin.userMessageId == userMessageId;
            });
        runGroups[runId] = continuesAnswer ? continuationGroup : message.id;
      }
    }
    if (message.role == ChatRole.tool) {
      if (runId != null) {
        final taskId = _startedTaskId(message);
        if (taskId != null) {
          taskOrigins.putIfAbsent(
            taskId,
            () => (
              group: runGroups[runId] ?? runId,
              userMessageId: userMessageId,
            ),
          );
        }
      }
      continue;
    }
    if (message.role == ChatRole.system && !message.hasVisibleContent) {
      continue;
    }
    previousGroup = message.role == ChatRole.assistant
        ? runGroups[runId] ?? runId
        : null;
    if (message.role == ChatRole.assistant && previousGroup != null) {
      groups[message.id] = previousGroup;
    }
  }
  return groups;
}

/// 从原始持久化分支提取末尾合并回答区所拥有的全部 `toolCallId`。
///
/// 判定口径与 `visibleMessages` + [hasAwaitingBackgroundTasks] 完全同源：
/// 若分支末尾可见消息不是非失败/非取消的助手回答，返回空集合。
Set<String> resolveAwaitingTailToolCallIds(List<ChatMessage> branch) {
  if (branch.isEmpty) return const <String>{};
  final hiddenRetry = resolveHiddenRetryMessageIds(branch);
  final tailIndex = branch.length - 1;
  final visible = <ChatMessage>[];
  for (var index = 0; index <= tailIndex; index++) {
    final message = branch[index];
    if (hiddenRetry.contains(message.id) ||
        message.role == ChatRole.tool ||
        (message.role == ChatRole.system && !message.hasVisibleContent)) {
      continue;
    }
    final following = index < tailIndex ? branch[index + 1] : null;
    if (message.role == ChatRole.assistant &&
        message.status == MessageStatus.failed &&
        following?.role == ChatRole.system &&
        following?.status == MessageStatus.failed &&
        following?.parentId == message.id &&
        !message.hasVisibleContent) {
      continue;
    }
    visible.add(message);
  }
  if (visible.isEmpty) return const <String>{};
  final tailMessage = visible.last;
  if (tailMessage.role != ChatRole.assistant) return const <String>{};
  final groups = resolveAnswerGroups(branch);
  final tailGroup = groups[tailMessage.id] ?? tailMessage.runId;
  var firstIndex = visible.length - 1;
  while (firstIndex > 0) {
    final prev = visible[firstIndex - 1];
    if (prev.role != ChatRole.assistant) break;
    if ((groups[prev.id] ?? prev.runId) != tailGroup) break;
    firstIndex--;
  }
  var effectiveStatus = tailMessage.status;
  for (var index = firstIndex; index < visible.length - 1; index++) {
    if (visible[index].status == MessageStatus.streaming) {
      effectiveStatus = MessageStatus.streaming;
      break;
    }
  }
  if (effectiveStatus == MessageStatus.failed ||
      effectiveStatus == MessageStatus.cancelled) {
    return const <String>{};
  }
  final toolIds = <String>{};
  for (var index = firstIndex; index < visible.length; index++) {
    for (final part in visible[index].parts) {
      if (part is ToolCallPart) toolIds.add(part.toolCallId);
    }
  }
  return toolIds.isEmpty ? const <String>{} : Set.unmodifiable(toolIds);
}

/// 直接基于原始持久化分支判断指定会话是否仍在等待归属当前回答的后台任务。
bool hasAwaitingBackgroundTasksForBranch({
  required String conversationId,
  required List<ChatMessage> branch,
  required List<CommandTask> tasks,
  bool completionsPaused = false,
  bool hasCompletionError = false,
}) {
  if (completionsPaused ||
      hasCompletionError ||
      branch.isEmpty ||
      tasks.isEmpty) {
    return false;
  }
  // 无任何待续答后台任务时 O(T) 短路，避免扫描消息分支。
  var hasCandidate = false;
  for (final task in tasks) {
    if (task.conversationId == conversationId &&
        task.toolCallId != null &&
        isTaskAwaitingContinuation(task)) {
      hasCandidate = true;
      break;
    }
  }
  if (!hasCandidate) return false;
  return hasAwaitingBackgroundTasksForToolCallIds(
    conversationId: conversationId,
    toolCallIds: resolveAwaitingTailToolCallIds(branch),
    tasks: tasks,
    completionsPaused: completionsPaused,
    hasCompletionError: hasCompletionError,
  );
}

String? _startedTaskId(ChatMessage message) {
  var hasToolResult = false;
  for (final part in message.parts) {
    if (part is ToolResultPart) {
      hasToolResult = true;
      break;
    }
  }
  if (!hasToolResult) return null;
  String? singleText;
  StringBuffer? buffer;
  var hasBackground = false;
  for (final part in message.parts) {
    if (part is! TextPart || part.text.isEmpty) continue;
    if (part.text.contains('"background"')) hasBackground = true;
    if (singleText == null && buffer == null) {
      singleText = part.text;
    } else {
      buffer ??= StringBuffer(singleText!);
      buffer.write(part.text);
    }
  }
  final text = buffer?.toString() ?? singleText;
  if (text == null || (!hasBackground && !text.contains('"background"'))) {
    return null;
  }
  try {
    if (jsonDecode(text) case {
      'taskId': final String taskId,
      'background': bool(),
    }) {
      return taskId;
    }
  } on FormatException {
    // 非结构化或不完整的结果不提供任务归组依据。
  }
  return null;
}

List<String>? _completedTaskIds(ChatMessage message) {
  final part = message.parts
      .whereType<RuntimeContextPart>()
      .where((part) => part.section == 'task_completion')
      .firstOrNull;
  if (part == null) return null;
  const prefix = '<phase_runtime_context section="task_completion">\n';
  const suffix = '\n</phase_runtime_context>';
  if (!part.text.startsWith(prefix) || !part.text.endsWith(suffix)) {
    return const [];
  }
  try {
    final decoded = jsonDecode(
      part.text.substring(prefix.length, part.text.length - suffix.length),
    );
    if (decoded case {'tasks': final List tasks}) {
      final ids = <String>[];
      for (final task in tasks) {
        if (task case {'taskId': final String id}) {
          ids.add(id);
        } else {
          return const [];
        }
      }
      return ids;
    }
  } on FormatException {
    // 无法识别的历史通知保持独立展示。
  }
  return const [];
}
