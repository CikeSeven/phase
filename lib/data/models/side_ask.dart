import 'package:flutter/foundation.dart';

/// 侧问消息角色。
enum SideAskRole { user, assistant }

/// 侧问消息生命周期状态。
enum SideAskMessageStatus { streaming, completed, failed, cancelled }

/// 挂在所属主会话下的独立侧问线程（不写入主线 messages 表）。
@immutable
class SideAskThread {
  const SideAskThread({
    required this.id,
    required this.conversationId,
    required this.title,
    required this.includeMainContext,
    required this.createdAt,
    required this.updatedAt,
    this.lastPreview = '',
  });

  final String id;
  final String conversationId;
  final String title;
  final String lastPreview;
  final bool includeMainContext;
  final DateTime createdAt;
  final DateTime updatedAt;

  SideAskThread copyWith({
    String? title,
    String? lastPreview,
    bool? includeMainContext,
    DateTime? updatedAt,
  }) => SideAskThread(
    id: id,
    conversationId: conversationId,
    title: title ?? this.title,
    lastPreview: lastPreview ?? this.lastPreview,
    includeMainContext: includeMainContext ?? this.includeMainContext,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );
}

/// 单条侧问消息（用户提问或助手回复）。
@immutable
class SideAskMessage {
  const SideAskMessage({
    required this.id,
    required this.threadId,
    required this.role,
    required this.content,
    required this.status,
    required this.createdAt,
    this.reasoning,
    this.errorMessage,
  });

  final String id;
  final String threadId;
  final SideAskRole role;
  final String content;
  final String? reasoning;
  final SideAskMessageStatus status;
  final String? errorMessage;
  final DateTime createdAt;

  bool get isUser => role == SideAskRole.user;

  bool get isAssistant => role == SideAskRole.assistant;

  bool get isStreaming => status == SideAskMessageStatus.streaming;

  SideAskMessage copyWith({
    String? content,
    String? reasoning,
    bool clearReasoning = false,
    SideAskMessageStatus? status,
    String? errorMessage,
    bool clearError = false,
  }) => SideAskMessage(
    id: id,
    threadId: threadId,
    role: role,
    content: content ?? this.content,
    reasoning: clearReasoning ? null : (reasoning ?? this.reasoning),
    status: status ?? this.status,
    errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    createdAt: createdAt,
  );
}
