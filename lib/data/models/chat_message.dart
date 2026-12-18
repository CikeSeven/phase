import 'conversation_branch.dart';
import 'token_usage.dart';
import 'message_part.dart';

/// 消息角色（AGENTS.md §3 约定取值）。
enum ChatRole { user, assistant, system, tool }

/// 消息状态；流式中的消息在正常结束或停止后落到终态。
enum MessageStatus { streaming, completed, failed, cancelled }

/// 一条聊天消息。
///
/// 内容按 [parts] 顺序承载，工具调用与结果只引用 ToolCallRecord 的 id；
/// 会话结构由 [parentId] 组成消息树，[conversationId] + 分支指针定位当前分支。
class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.conversationId,
    required this.role,
    this.parentId,
    this.branchId = kRootBranchId,
    this.runId,
    this.status = MessageStatus.completed,
    this.parts = const [],
    this.modelLabel,
    this.requestId,
    this.usage,
    this.thinkingDurationMs,
    this.wasTemporary = false,
    required this.createdAt,
  });

  final String id;
  final String conversationId;

  /// 消息树父指针；null 表示当前会话的第一条消息。
  final String? parentId;

  /// 持久化分支身份标识；根分支恒为 ''。
  final String branchId;

  /// 产生该消息的运行；用户输入消息与助手回答同属一次运行。
  final String? runId;

  final ChatRole role;
  final MessageStatus status;
  final List<MessagePart> parts;

  /// 产生该消息的模型展示名；用户消息为 null。
  final String? modelLabel;

  final String? requestId;

  /// 从请求记录联表取得的只读投影，不写回消息表。
  final TokenUsage? usage;
  final int? thinkingDurationMs;

  /// 写入时是否处于临时会话模式；一旦标记为 true，即使会话切回普通模式也不得参与整理、检索与跨会话引用。
  final bool wasTemporary;
  final DateTime createdAt;

  /// 拼接正文 TextPart 与显式界面事件摘要；工具消息的正文由工具记录承载。
  String get text {
    if (parts.isEmpty) return '';
    if (parts.length == 1) {
      final first = parts.first;
      if (first is TextPart) return first.text;
      if (first is UiEventPart && first.kind != UiEventKind.stateSnapshot) {
        return first.summary;
      }
      return '';
    }
    String? single;
    StringBuffer? buf;
    for (final part in parts) {
      if (part is TextPart) {
        if (buf != null) {
          buf.write(part.text);
        } else if (single == null) {
          single = part.text;
        } else {
          buf = StringBuffer(single)..write(part.text);
        }
        continue;
      }
      if (part is UiEventPart &&
          part.kind != UiEventKind.stateSnapshot &&
          part.summary.isNotEmpty) {
        if (buf != null) {
          if (buf.isNotEmpty) buf.write('\n');
          buf.write(part.summary);
        } else if (single == null) {
          single = part.summary;
        } else {
          buf = StringBuffer(single);
          if (buf.isNotEmpty) buf.write('\n');
          buf.write(part.summary);
        }
      }
    }
    return buf != null ? buf.toString() : (single ?? '');
  }

  bool get hasVisibleContent => parts.any(
    (part) => switch (part) {
      TextPart() => part.text.isNotEmpty,
      ReasoningPart() => part.publicText.isNotEmpty,
      ImagePart() || DocumentPart() => true,
      ToolCallPart() || ToolResultPart() || IncompleteToolCallPart() => true,
      GeneratedUiPart() || WritingBlockPart() => true,
      UiEventPart() => part.kind != UiEventKind.stateSnapshot,
      ProviderPart() => part.isNativeWebSearch,
      RuntimeContextPart() => false,
    },
  );

  /// 复制到另一个会话（会话内复制时同时换新 id）。
  ChatMessage copyTo({
    required String conversationId,
    String? id,
    String? parentId,
    String? branchId,
    List<MessagePart>? parts,
    bool? wasTemporary,
  }) {
    return ChatMessage(
      id: id ?? this.id,
      conversationId: conversationId,
      parentId: parentId,
      branchId: branchId ?? this.branchId,
      runId: runId,
      role: role,
      status: status,
      parts: parts ?? this.parts,
      modelLabel: modelLabel,
      requestId: requestId,
      usage: usage,
      thinkingDurationMs: thinkingDurationMs,
      wasTemporary: wasTemporary ?? this.wasTemporary,
      createdAt: createdAt,
    );
  }

  ChatMessage copyWith({
    String? parentId,
    String? branchId,
    String? runId,
    MessageStatus? status,
    List<MessagePart>? parts,
    String? modelLabel,
    TokenUsage? usage,
    int? thinkingDurationMs,
    bool? wasTemporary,
  }) {
    return ChatMessage(
      id: id,
      conversationId: conversationId,
      role: role,
      parentId: parentId ?? this.parentId,
      branchId: branchId ?? this.branchId,
      runId: runId ?? this.runId,
      status: status ?? this.status,
      parts: parts ?? this.parts,
      modelLabel: modelLabel ?? this.modelLabel,
      requestId: requestId,
      usage: usage ?? this.usage,
      thinkingDurationMs: thinkingDurationMs ?? this.thinkingDurationMs,
      wasTemporary: wasTemporary ?? this.wasTemporary,
      createdAt: createdAt,
    );
  }
}
