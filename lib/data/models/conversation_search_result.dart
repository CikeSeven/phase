import 'chat_message.dart';
import 'conversation.dart';

/// 会话全文搜索的单条聚合命中结果（按会话去重，合并标题与消息正文命中）。
class ConversationSearchHit {
  const ConversationSearchHit({
    required this.conversation,
    required this.titleMatched,
    required this.matchCount,
    required this.matchedAt,
    this.projectName,
    this.matchedMessageId,
    this.matchedMessageRole,
    this.snippet,
  });

  final Conversation conversation;

  /// 若命中会话隶属于某个项目，携带所属项目名称用于结果标牌。
  final String? projectName;

  /// 会话标题本身是否命中查询词。
  final bool titleMatched;

  /// 最佳命中的原始持久化消息 ID；仅标题命中且无正文命中时为 null。
  final String? matchedMessageId;

  /// 最佳命中消息的角色（user / assistant）。
  final ChatRole? matchedMessageRole;

  /// 围绕首个命中词裁剪出的原文预览片段（已整理换行，不含原始 JSON 或内部标记）。
  final String? snippet;

  /// 该会话内命中的消息条数（仅标题命中时为 0）。
  final int matchCount;

  /// 用于展示的匹配时间（优先命中消息时间，否则取会话更新时间）。
  final DateTime matchedAt;

  bool get hasMessageMatch =>
      matchedMessageId != null && snippet != null && snippet!.isNotEmpty;
}
