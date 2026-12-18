import 'conversation_mode.dart';
import 'model_selection.dart';
import 'permission_mode.dart';
import 'personalization.dart';

/// 一个会话（聊天线程）。
///
/// 采用父指针消息树：[currentMessageId] 指向当前分支末尾；单条会话内的
/// 模型选择覆盖优先于助手默认值。[isTemporary] 为 true 时默认不读写个性化记忆
/// 与跨会话历史，也不进入自动整理队列。
class Conversation {
  const Conversation({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    this.assistantId,
    this.workspaceId,
    this.workingDirectory,
    this.projectId,
    this.currentMessageId,
    this.modelSelectionOverride,
    this.pinned = false,
    this.isTemporary = false,
    this.assistantVisibilityRestricted = false,
    this.digestSourceVersion = 0,
    this.sessionContextPolicy,
    this.permissions = const PermissionSelection(),
    this.conversationMode = ConversationMode.agent,
  });

  final String id;
  final String title;

  /// 会话使用的助手；助手被删除后为 null，可重新选择。
  final String? assistantId;
  final String? workspaceId;

  /// 用户手动指定的会话工作目录（cwd）；为 null 时使用默认工作区目录。
  final String? workingDirectory;
  final String? projectId;

  /// 当前分支末尾的消息 id。
  final String? currentMessageId;

  /// 会话内覆盖的模型选择；为 null 时用助手默认值或最近选择。
  final ModelSelection? modelSelectionOverride;

  final bool pinned;

  /// 临时会话：默认不读取/写入长期记忆与跨会话历史，不参与自动整理。
  final bool isTemporary;

  /// 原归属私有助手删除后设为 true，防止清空 `assistantId` 导致历史对话向所有助手开放。
  final bool assistantVisibilityRestricted;

  /// 近期会话概览源版本号；影响概览正文、分支头或可见性的写入同事务递增。
  final int digestSourceVersion;

  /// 会话级临时上下文收紧策略；为 null 表示沿用全局与助手策略。
  final SessionContextPolicy? sessionContextPolicy;

  final PermissionSelection permissions;
  final ConversationMode conversationMode;
  final DateTime createdAt;
  final DateTime updatedAt;

  Conversation copyWith({
    String? title,
    String? assistantId,
    String? workingDirectory,
    bool clearWorkingDirectory = false,
    String? currentMessageId,
    ModelSelection? modelSelectionOverride,
    bool? pinned,
    bool? isTemporary,
    bool? assistantVisibilityRestricted,
    int? digestSourceVersion,
    SessionContextPolicy? sessionContextPolicy,
    bool clearSessionContextPolicy = false,
    PermissionSelection? permissions,
    ConversationMode? conversationMode,
    DateTime? updatedAt,
  }) {
    return Conversation(
      id: id,
      title: title ?? this.title,
      assistantId: assistantId ?? this.assistantId,
      workspaceId: workspaceId,
      workingDirectory: clearWorkingDirectory
          ? null
          : (workingDirectory ?? this.workingDirectory),
      projectId: projectId,
      currentMessageId: currentMessageId ?? this.currentMessageId,
      modelSelectionOverride:
          modelSelectionOverride ?? this.modelSelectionOverride,
      pinned: pinned ?? this.pinned,
      isTemporary: isTemporary ?? this.isTemporary,
      assistantVisibilityRestricted:
          assistantVisibilityRestricted ?? this.assistantVisibilityRestricted,
      digestSourceVersion: digestSourceVersion ?? this.digestSourceVersion,
      sessionContextPolicy: clearSessionContextPolicy
          ? null
          : (sessionContextPolicy ?? this.sessionContextPolicy),
      permissions: permissions ?? this.permissions,
      conversationMode: conversationMode ?? this.conversationMode,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
