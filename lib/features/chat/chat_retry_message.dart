import '../../data/models/chat_message.dart';
import '../../data/models/message_part.dart';
import 'model_retry.dart';

/// 消息列表中的当前重试项，由运行状态投影生成。
class ChatRetryMessage extends ChatMessage {
  ChatRetryMessage({
    required super.conversationId,
    required super.createdAt,
    required this.retry,
    super.parentId,
    super.runId,
  }) : super(
         id: 'model-retry:$conversationId',
         role: ChatRole.system,
         status: MessageStatus.streaming,
         parts: [if (retry.message.isNotEmpty) TextPart(text: retry.message)],
       );

  final ModelRetryState retry;

  @override
  bool get hasVisibleContent => true;
}

/// 判断失败系统提示是否属于轮次上限提醒（需用户发送“继续”，而非回退重跑 API 请求）。
bool isTurnLimitNoticeMessage(ChatMessage message) =>
    message.role == ChatRole.system &&
    message.status == MessageStatus.failed &&
    message.text.contains('轮上限，任务已停止');

bool _isTaskCompletionNotice(ChatMessage message) =>
    message.role == ChatRole.system &&
    message.parts.whereType<RuntimeContextPart>().any(
      (part) => part.section == 'task_completion',
    );

/// 解析失败轮次重试时应回退到的分支锚点消息。
///
/// - 跳过分支末尾属于同一次失败运行的 failed system/assistant 记录以及附属于该运行的
///   普通隐形 runtimeContext（保留 `task_completion` 通知）；
/// - 若回退停在用户消息、工具结果消息或 `task_completion` 通知，则直接从该锚点重新发起请求：
///   首轮失败时回到原始用户消息，多轮工具循环或后台任务续答失败时保留已完成步骤；
/// - 其余情况兜底回退到最近一条用户消息。
ChatMessage? resolveRetryAnchorMessage(List<ChatMessage> branch) {
  if (branch.isEmpty) return null;
  var index = branch.length - 1;
  final tail = branch[index];
  if (tail.status == MessageStatus.failed &&
      (tail.role == ChatRole.system || tail.role == ChatRole.assistant)) {
    final failedRunId = tail.runId;
    while (index >= 0) {
      final msg = branch[index];
      if (msg.runId != failedRunId) break;
      final isFailedAttemptNode =
          msg.status == MessageStatus.failed &&
          (msg.role == ChatRole.system || msg.role == ChatRole.assistant);
      final isTransientRuntimeContext =
          msg.role == ChatRole.system &&
          !msg.hasVisibleContent &&
          !_isTaskCompletionNotice(msg);
      if (!isFailedAttemptNode && !isTransientRuntimeContext) break;
      index--;
    }
  }
  if (index >= 0) {
    final candidate = branch[index];
    if (candidate.role == ChatRole.user ||
        candidate.role == ChatRole.tool ||
        _isTaskCompletionNotice(candidate)) {
      return candidate;
    }
  }
  final lastUserIndex = branch.lastIndexWhere(
    (message) => message.role == ChatRole.user,
  );
  return lastUserIndex >= 0 ? branch[lastUserIndex] : null;
}
