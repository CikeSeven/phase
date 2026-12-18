import 'dart:convert';

import '../../../data/datasources/local/app_database.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/personalization.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/cross_conversation_queries.dart';
import '../../../data/repositories/personalization_repository.dart';
import '../../../providers/request_plan.dart';
import '../../memory/memory_tools.dart';
import '../../tools/memory_history_redaction.dart';
import '../../tools/tool.dart';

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
  String describeAction(Map<String, dynamic> arguments) {
    final query = redactMemoryHistoryText('${arguments['query'] ?? ''}'.trim());
    return query.isEmpty ? '搜索历史会话' : '搜索历史会话：$query';
  }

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
      lookbackDays: live.lookbackDays,
    );
    if (!allowed) {
      return const ToolOutcome.failure(
        '目标会话未获跨会话读取授权（可能属于其他项目、私有助手、临时会话或已超出历史回溯天数）',
        errorCode: 'historyScope',
      );
    }

    final visible = [
      for (final msg in thread.branch)
        if (!msg.wasTemporary &&
            (msg.role == ChatRole.user || msg.role == ChatRole.assistant) &&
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

    cancellation.throwIfCancelled();
    return _paginateConversationMessages(
      conversationId: thread.conversation.id,
      conversationTitle: thread.conversation.title,
      projectId: thread.conversation.projectId,
      totalMessages: visible.length,
      messages: slice,
      cursor: arguments['cursor'] as String?,
      maxBytes: arguments['maxBytes'] as int? ?? 8192,
    );
  }
}

/// 按可独立解析的结构化消息记录分页，保证每一页回执都是完整 JSON 且严格遵守字节上限。
ToolOutcome _paginateConversationMessages({
  required String conversationId,
  required String conversationTitle,
  required String? projectId,
  required int totalMessages,
  required List<ChatMessage> messages,
  String? cursor,
  int maxBytes = 8192,
}) {
  final limit = maxBytes.clamp(512, 8192);
  final sourceId = 'conversation:$conversationId';
  final revision = contextHash([
    sourceId,
    for (final m in messages) '${m.id}:${m.text.trim()}',
  ]);

  var msgIndex = 0;
  var charOffset = 0;
  if (cursor != null && cursor.isNotEmpty) {
    try {
      final decoded = jsonDecode(
        utf8.decode(base64Url.decode(cursor)),
      ) as Map<String, dynamic>;
      if (decoded['r'] != revision ||
          decoded['m'] is! int ||
          decoded['c'] is! int) {
        throw const FormatException();
      }
      msgIndex = decoded['m'] as int;
      charOffset = decoded['c'] as int;
    } catch (_) {
      return const ToolOutcome.failure(
        '来源或续读位置已变化，请不带 cursor 从头读取',
        errorCode: 'historyCursor',
      );
    }
  }
  if (msgIndex < 0 ||
      msgIndex > messages.length ||
      charOffset < 0 ||
      (msgIndex == messages.length && charOffset > 0)) {
    return const ToolOutcome.failure(
      '续读位置无效，请从头读取',
      errorCode: 'historyCursor',
    );
  }
  if (msgIndex < messages.length) {
    final firstRunesLen = messages[msgIndex].text.trim().runes.length;
    if (charOffset > firstRunesLen) {
      return const ToolOutcome.failure(
        '续读位置无效，请从头读取',
        errorCode: 'historyCursor',
      );
    }
  }

  var effectiveTitle = conversationTitle;

  String encodePacket(
    List<Map<String, dynamic>> pageMessages, {
    required bool complete,
    int? nextMsg,
    int? nextChar,
    String? titleOverride,
  }) {
    final title = titleOverride ?? effectiveTitle;
    return jsonEncode({
      'sourceId': sourceId,
      'historicalData': true,
      'conversationId': conversationId,
      if (title.isNotEmpty) 'conversationTitle': title,
      'projectId': ?projectId,
      'totalMessages': totalMessages,
      'messages': pageMessages,
      'complete': complete,
      if (!complete)
        'nextCursor': base64Url.encode(
          utf8.encode(jsonEncode({'r': revision, 'm': nextMsg, 'c': nextChar})),
        ),
    });
  }

  ToolOutcome checkedSuccess(String packet) {
    if (utf8.encode(packet).length > limit) {
      return const ToolOutcome.failure(
        '单页字节上限过小，无法容纳消息分页元数据，请增大 maxBytes 后重试',
        errorCode: 'historyPageLimit',
      );
    }
    return ToolOutcome.success(packet);
  }

  // 当可选标题过长占满预算时先按字节裁剪标题（不改变 revision），为正文留出空间。
  String shrinkTitleForBudget(int reservedBytes) {
    if (effectiveTitle.isEmpty) return '';
    final emptyProbe = encodePacket(
      const [],
      complete: false,
      nextMsg: msgIndex,
      nextChar: charOffset,
      titleOverride: effectiveTitle,
    );
    if (utf8.encode(emptyProbe).length + reservedBytes <= limit) {
      return effectiveTitle;
    }
    final titleRunes = effectiveTitle.runes.toList();
    var lo = 0;
    var hi = titleRunes.length;
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      final candidateTitle = mid == 0
          ? ''
          : '${String.fromCharCodes(titleRunes.take(mid))}…';
      final probe = encodePacket(
        const [],
        complete: false,
        nextMsg: msgIndex,
        nextChar: charOffset,
        titleOverride: candidateTitle,
      );
      if (utf8.encode(probe).length + reservedBytes <= limit) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo == 0 ? '' : '${String.fromCharCodes(titleRunes.take(lo))}…';
  }

  if (messages.isEmpty || msgIndex == messages.length) {
    effectiveTitle = shrinkTitleForBudget(0);
    return checkedSuccess(encodePacket(const [], complete: true));
  }

  // 为至少一条消息元数据预留基础预算，防止超长标题直接挤占完小 maxBytes 窗口。
  effectiveTitle = shrinkTitleForBudget(160);

  final pageMessages = <Map<String, dynamic>>[];
  var i = msgIndex;
  while (i < messages.length) {
    final msg = messages[i];
    final runes = msg.text.trim().runes.toList();
    final start = i == msgIndex ? charOffset : 0;
    final remainingText = String.fromCharCodes(runes.sublist(start));
    final fullItem = {
      'messageId': msg.id,
      'role': msg.role.name,
      'createdAt': msg.createdAt.toIso8601String(),
      'text': remainingText,
      if (start > 0) 'continued': true,
    };
    final candidateList = [...pageMessages, fullItem];
    final isLast = i + 1 == messages.length;
    final candidatePacket = encodePacket(
      candidateList,
      complete: isLast,
      nextMsg: isLast ? null : i + 1,
      nextChar: isLast ? null : 0,
    );
    if (utf8.encode(candidatePacket).length <= limit) {
      pageMessages.add(fullItem);
      i++;
      continue;
    }

    // 已有完整消息落页，则下一条留到下一页，避免破坏整条记录可读性。
    if (pageMessages.isNotEmpty) {
      return checkedSuccess(
        encodePacket(pageMessages, complete: false, nextMsg: i, nextChar: 0),
      );
    }

    // 单条消息本身超出字节上限：按 rune 边界二分拆出本页可容纳的最大前缀，保持本页 JSON 可独立解析。
    int findMaxPrefixEnd(String titleForSearch) {
      var low = start;
      var high = runes.length;
      while (low < high) {
        final mid = (low + high + 1) ~/ 2;
        final partialItem = {
          'messageId': msg.id,
          'role': msg.role.name,
          'createdAt': msg.createdAt.toIso8601String(),
          'text': String.fromCharCodes(runes.sublist(start, mid)),
          if (start > 0) 'continued': true,
          if (mid < runes.length) 'truncated': true,
        };
        final doneMsg = mid >= runes.length;
        final nextM = doneMsg ? i + 1 : i;
        final nextC = doneMsg ? 0 : mid;
        final comp = nextM >= messages.length;
        final probe = encodePacket(
          [partialItem],
          complete: comp,
          nextMsg: comp ? null : nextM,
          nextChar: comp ? null : nextC,
          titleOverride: titleForSearch,
        );
        if (utf8.encode(probe).length <= limit) {
          low = mid;
        } else {
          high = mid - 1;
        }
      }
      return low;
    }

    var end = findMaxPrefixEnd(effectiveTitle);
    if (end <= start && effectiveTitle.isNotEmpty) {
      effectiveTitle = '';
      end = findMaxPrefixEnd('');
    }
    if (end <= start && start < runes.length) {
      return const ToolOutcome.failure(
        '单页字节上限过小，无法容纳单条消息元数据，请增大 maxBytes 后重试',
        errorCode: 'historyPageLimit',
      );
    }
    final finishedThisMessage = end >= runes.length;
    final nextMsg = finishedThisMessage ? i + 1 : i;
    final nextChar = finishedThisMessage ? 0 : end;
    final complete = nextMsg >= messages.length;
    final partialItem = {
      'messageId': msg.id,
      'role': msg.role.name,
      'createdAt': msg.createdAt.toIso8601String(),
      'text': String.fromCharCodes(runes.sublist(start, end)),
      if (start > 0) 'continued': true,
      if (!finishedThisMessage) 'truncated': true,
    };
    return checkedSuccess(
      encodePacket(
        [partialItem],
        complete: complete,
        nextMsg: complete ? null : nextMsg,
        nextChar: complete ? null : nextChar,
      ),
    );
  }

  return checkedSuccess(encodePacket(pageMessages, complete: true));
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
