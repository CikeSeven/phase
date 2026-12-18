import 'dart:convert';

import '../../../data/datasources/local/app_database.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/personalization.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/cross_conversation_queries.dart';
import '../../../data/repositories/personalization_repository.dart';
import '../../memory/memory_tools.dart';
import '../../tools/tool.dart';
import 'read_history_tool.dart';

/// 跨会话历史全文搜索工具（`search_history`）。
///
/// 独立于单会话 `read_history`，严格遵守个性化/跨会话参考开关，排除当前会话、临时会话、
/// 未授权助手/项目及已删除来源；支持中文 FTS5 检索并返回来源引用与摘要片段。
class SearchHistoryTool extends Tool {
  const SearchHistoryTool({required this.db, required this.auth});

  static const toolName = 'search_history';

  final AppDatabase db;
  final MemoryToolAuth auth;

  Future<ToolPolicy> currentPolicy() async {
    final live = await auth.resolveLivePolicy();
    if (live.isTemporarySession ||
        !live.personalizationEnabled ||
        !live.crossConversationSearchEnabled) {
      return ToolPolicy.deny;
    }
    return ToolPolicy.allow;
  }

  @override
  String get name => toolName;

  @override
  String get description =>
      '在已授权的其他非临时历史会话中检索相关消息片段，返回来源会话 ID、标题、消息 ID、时间与匹配片段。';

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'query': {'type': 'string', 'minLength': 1, 'maxLength': 200},
      'limit': {'type': 'integer', 'minimum': 1, 'maximum': 15},
      'lookbackDays': {'type': 'integer', 'minimum': 1, 'maximum': 365},
    },
    'required': ['query'],
    'additionalProperties': false,
  };

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  String describeAction(Map<String, dynamic> arguments) =>
      '搜索历史会话：${arguments['query'] ?? ''}';

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    final query = arguments['query'];
    if (query is! String || query.trim().isEmpty || query.length > 200) {
      return '查询词需为 1–200 字';
    }
    if (arguments['limit'] != null &&
        (arguments['limit'] is! int ||
            (arguments['limit'] as int) < 1 ||
            (arguments['limit'] as int) > 15)) {
      return 'limit 须为 1–15 的整数';
    }
    if (arguments['lookbackDays'] != null &&
        (arguments['lookbackDays'] is! int ||
            (arguments['lookbackDays'] as int) < 1 ||
            (arguments['lookbackDays'] as int) > 365)) {
      return 'lookbackDays 须为 1–365 的整数';
    }
    return null;
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    cancellation.throwIfCancelled();
    final live = await auth.resolveLivePolicy();
    cancellation.throwIfCancelled();
    if (live.isTemporarySession) {
      return const ToolOutcome.failure('临时会话不检索跨会话历史');
    }
    if (!live.personalizationEnabled || !live.crossConversationSearchEnabled) {
      return const ToolOutcome.failure('跨会话历史搜索已关闭');
    }

    final query = (arguments['query'] as String).trim();
    final limit = (arguments['limit'] as int?) ?? 8;
    final requestedDays = arguments['lookbackDays'] as int?;
    final effectiveLookback = requestedDays == null
        ? live.lookbackDays
        : (requestedDays < live.lookbackDays
              ? requestedDays
              : live.lookbackDays);

    final hits = await searchAuthorizedConversations(
      db,
      query,
      currentConversationId: context.conversationId,
      currentAssistantId: auth.assistantId,
      currentProjectId: auth.projectId,
      accessScope: live.memoryReadScope,
      lookbackDays: effectiveLookback,
      limit: limit,
    );

    return ToolOutcome.success(
      jsonEncode({
        'query': query,
        'count': hits.length,
        'lookbackDays': effectiveLookback,
        'hits': [
          for (final hit in hits)
            {
              'conversationId': hit.conversationId,
              'conversationTitle': hit.conversationTitle,
              'messageId': hit.messageId,
              'role': hit.role.name,
              'createdAt': hit.createdAt.toIso8601String(),
              'snippet': hit.snippet,
              if (hit.projectId != null) 'projectId': hit.projectId,
            },
        ],
      }),
    );
  }
}

/// 跨会话有界回读工具（`read_conversation`）。
///
/// 复用 `read_history` 的有界分页逻辑 [historyPage]，每次回读均重新校验目标会话的权限边界
/// （拒绝临时会话、已删除会话、未授权助手或项目会话）。
class ReadConversationTool extends Tool {
  const ReadConversationTool({
    required this.db,
    required this.conversations,
    required this.auth,
  });

  static const toolName = 'read_conversation';

  final AppDatabase db;
  final ConversationRepository conversations;
  final MemoryToolAuth auth;

  Future<ToolPolicy> currentPolicy() async {
    final live = await auth.resolveLivePolicy();
    if (live.isTemporarySession ||
        !live.personalizationEnabled ||
        !live.crossConversationSearchEnabled) {
      return ToolPolicy.deny;
    }
    return ToolPolicy.allow;
  }

  @override
  String get name => toolName;

  @override
  String get description => '按会话 ID（及可选消息 ID）分页回读已授权的其他历史会话片段，返回带来源引用的消息窗口。';

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'conversationId': {'type': 'string', 'minLength': 1},
      'messageId': {'type': 'string'},
      'window': {'type': 'integer', 'minimum': 1, 'maximum': 12},
      'cursor': {'type': 'string'},
      'maxBytes': {'type': 'integer', 'minimum': 512, 'maximum': 8192},
    },
    'required': ['conversationId'],
    'additionalProperties': false,
  };

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  String describeAction(Map<String, dynamic> arguments) => '回读授权历史会话';

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    if (arguments['conversationId'] is! String ||
        (arguments['conversationId'] as String).trim().isEmpty) {
      return '缺少目标 conversationId';
    }
    if (arguments['window'] != null &&
        (arguments['window'] is! int ||
            (arguments['window'] as int) < 1 ||
            (arguments['window'] as int) > 12)) {
      return 'window 须为 1–12 的整数';
    }
    if (arguments['maxBytes'] != null &&
        (arguments['maxBytes'] is! int ||
            (arguments['maxBytes'] as int) < 512 ||
            (arguments['maxBytes'] as int) > 8192)) {
      return 'maxBytes 须为 512–8192 的整数';
    }
    return null;
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    cancellation.throwIfCancelled();
    final live = await auth.resolveLivePolicy();
    cancellation.throwIfCancelled();
    if (live.isTemporarySession) {
      return const ToolOutcome.failure('临时会话不回读跨会话历史');
    }
    if (!live.personalizationEnabled || !live.crossConversationSearchEnabled) {
      return const ToolOutcome.failure('跨会话历史回读已关闭');
    }

    final targetId = (arguments['conversationId'] as String).trim();
    if (targetId == context.conversationId) {
      return const ToolOutcome.failure('当前会话历史使用 read_history 读取');
    }
    final thread = await conversations.getThread(targetId);
    if (thread == null) {
      return const ToolOutcome.failure(
        '目标会话不存在或已删除',
        errorCode: 'historyScope',
      );
    }

    final allowed = await isConversationAuthorizedForRecall(
      db,
      target: thread.conversation,
      currentConversationId: context.conversationId,
      currentAssistantId: auth.assistantId,
      currentProjectId: auth.projectId,
      accessScope: live.memoryReadScope,
      requireCrossConversationSearch: true,
    );
    if (!allowed) {
      return const ToolOutcome.failure(
        '目标会话未获跨会话读取授权（可能属于其他项目、私有助手或临时会话）',
        errorCode: 'historyScope',
      );
    }

    final visible = [
      for (final msg in thread.branch)
        if ((msg.role == ChatRole.user || msg.role == ChatRole.assistant) &&
            msg.status == MessageStatus.completed &&
            msg.text.trim().isNotEmpty)
          msg,
    ];
    final window = (arguments['window'] as int?) ?? 6;
    final anchorId = (arguments['messageId'] as String?)?.trim();

    List<ChatMessage> slice;
    if (visible.isEmpty) {
      slice = const [];
    } else if (anchorId != null && anchorId.isNotEmpty) {
      final idx = visible.indexWhere((m) => m.id == anchorId);
      if (idx < 0) {
        return const ToolOutcome.failure(
          '目标消息不在该会话当前分支中',
          errorCode: 'historyScope',
        );
      }
      final halfBefore = window ~/ 2;
      final start = (idx - halfBefore).clamp(0, visible.length);
      final end = (start + window).clamp(0, visible.length);
      slice = visible.sublist(start, end);
    } else {
      final start = (visible.length - window).clamp(0, visible.length);
      slice = visible.sublist(start);
    }

    final payload = {
      'conversationId': thread.conversation.id,
      'conversationTitle': thread.conversation.title,
      if (thread.conversation.projectId != null)
        'projectId': thread.conversation.projectId,
      'totalMessages': visible.length,
      'messages': [
        for (final m in slice)
          {
            'messageId': m.id,
            'role': m.role.name,
            'createdAt': m.createdAt.toIso8601String(),
            'text': m.text.trim(),
          },
      ],
    };

    cancellation.throwIfCancelled();
    return historyPage(
      sourceId: 'conversation:${thread.conversation.id}',
      content: jsonEncode(payload),
      cursor: arguments['cursor'] as String?,
      maxBytes: arguments['maxBytes'] as int? ?? 8192,
    );
  }
}

/// 便捷工厂：构造跨会话工具共用的权限复核对象。
MemoryToolAuth buildCrossConversationAuth({
  required AssistantRepository assistants,
  required PersonalizationRepository? personalization,
  required ConversationRepository conversations,
  required String? conversationId,
  required String? assistantId,
  required String? projectId,
  required EffectiveContextPolicy? effectivePolicy,
}) => MemoryToolAuth(
  assistants: assistants,
  personalization: personalization,
  conversations: conversations,
  conversationId: conversationId,
  assistantId: assistantId,
  projectId: projectId,
  scope: (effectivePolicy?.memoryReadScope ?? MemoryAccessScope.none)
      .toLegacy(),
  effectivePolicy: effectivePolicy,
);
