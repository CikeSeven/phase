import 'dart:convert';

import '../../../data/datasources/local/app_database.dart';
import '../../../data/models/assistant.dart';
import '../../../data/models/chat_request.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/personalization.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/repositories/cross_conversation_queries.dart';
import '../../../data/repositories/row_mappers.dart';

/// 记忆与跨会话历史工具回执的实时权限核验与重放脱敏。
///
/// 职责边界：
/// - 输入：待发送给模型的 [ResolvedMessage] 列表（或单条工具记录名称与回执正文）、当前会话实时
///   [EffectiveContextPolicy] 以及可选 [AppDatabase]；
/// - 输出：保留工具调用与结果配对的过滤后消息列表，或单条工具记录的实时隐藏说明；
/// - 副作用：仅在检查历史 `search_history` / `read_conversation` 结果时只读查询目标会话权限。

const memoryHistoryToolNames = {
  'read_memory',
  'write_memory',
  'update_memory',
  'delete_memory',
};

const crossConversationHistoryToolNames = {
  'search_history',
  'read_conversation',
};

const replayHistoryToolNames = {'read_history'};

bool isPersonalizationHistoryTool(String toolName) =>
    memoryHistoryToolNames.contains(toolName) ||
    crossConversationHistoryToolNames.contains(toolName);

bool isReplayHistoryTool(String toolName) =>
    replayHistoryToolNames.contains(toolName);

bool requiresToolHistoryAuthorization(String toolName) =>
    isPersonalizationHistoryTool(toolName) || isReplayHistoryTool(toolName);

/// 核验已落库的记忆、跨会话或历史回读工具回执在当前实时权限下是否仍允许暴露；允许时返回 null，否则返回隐藏说明。
Future<String?> revokedToolHistoryNotice({
  required String toolName,
  required String? resultContent,
  required EffectiveContextPolicy policy,
  required String conversationId,
  required String? assistantId,
  required String? projectId,
  Map<String, dynamic>? callArguments,
  AppDatabase? db,
  Set<String>? visitedSourceIds,
}) async {
  if (isReplayHistoryTool(toolName)) {
    return _revokedReadHistoryNotice(
      resultContent: resultContent,
      callArguments: callArguments,
      policy: policy,
      conversationId: conversationId,
      assistantId: assistantId,
      projectId: projectId,
      db: db,
      visitedSourceIds: visitedSourceIds ?? <String>{},
    );
  }

  if (memoryHistoryToolNames.contains(toolName)) {
    if (!policy.personalizationEnabled ||
        policy.isTemporarySession ||
        !policy.canReadMemory) {
      return '该历史记忆工具结果因当前会话已停用记忆或个性化权限而被隐藏。';
    }
    if (resultContent != null && resultContent.isNotEmpty) {
      if (toolName == 'read_memory' &&
          _readMemoryResultExceedsScope(
            resultContent,
            policy.memoryReadScope,
            assistantId: assistantId,
            projectId: projectId,
          )) {
        return '该历史记忆检索结果包含超出当前读取范围的条目，已被隐藏。';
      }
      if (toolName != 'read_memory' &&
          _memoryMutationResultExceedsScope(
            resultContent,
            policy.memoryReadScope,
            assistantId: assistantId,
            projectId: projectId,
          )) {
        return '该历史记忆工具结果超出当前读取范围或无法验证归属，已被隐藏。';
      }
    }
    return null;
  }

  if (crossConversationHistoryToolNames.contains(toolName)) {
    if (!policy.personalizationEnabled ||
        policy.isTemporarySession ||
        !policy.crossConversationSearchEnabled) {
      return '该历史跨会话工具结果因当前会话已停用跨会话历史访问权限而被隐藏。';
    }
    if (resultContent != null && resultContent.isNotEmpty) {
      final extracted = _extractReferencedConversationIds(
        toolName,
        resultContent,
        callArguments: callArguments,
      );
      if (extracted.unverifiablePayload) {
        return '该历史跨会话工具结果无法验证目标会话授权，已被隐藏。';
      }
      if (db != null && extracted.conversationIds.isNotEmpty) {
        final assistantCache = <String, Assistant>{};
        for (final targetId in extracted.conversationIds) {
          final row = await (db.select(
            db.conversations,
          )..where((t) => t.id.equals(targetId))).getSingleOrNull();
          if (row == null) {
            return '该历史跨会话工具结果关联的会话已不存在，已被隐藏。';
          }
          final conv = conversationFromRow(row);
          final allowed = await isConversationAuthorizedForRecall(
            db,
            target: conv,
            currentConversationId: conversationId,
            currentAssistantId: assistantId,
            currentProjectId: projectId,
            accessScope: policy.memoryReadScope,
            currentConversationPrivacyEnabled:
                policy.conversationPrivacyEnabled,
            requireCrossConversationSearch: true,
            lookbackDays: policy.lookbackDays,
            assistantCache: assistantCache,
          );
          if (!allowed) {
            return '该历史跨会话工具结果关联的会话已不再满足当前读取授权，已被隐藏。';
          }
        }
      }
    }
    return null;
  }

  return null;
}

Future<String?> _revokedReadHistoryNotice({
  required String? resultContent,
  required Map<String, dynamic>? callArguments,
  required EffectiveContextPolicy policy,
  required String conversationId,
  required String? assistantId,
  required String? projectId,
  required AppDatabase? db,
  required Set<String> visitedSourceIds,
}) async {
  if (resultContent == null || resultContent.isEmpty) return null;
  final decoded = _tryDecodeJsonMap(resultContent);
  if (decoded == null || decoded['historicalData'] != true) {
    return null;
  }

  final rawSourceFromResult = decoded['sourceId'];
  final rawSourceFromArgs = callArguments?['sourceId'];
  final sourceId =
      rawSourceFromResult is String && rawSourceFromResult.trim().isNotEmpty
      ? rawSourceFromResult.trim()
      : (rawSourceFromArgs is String && rawSourceFromArgs.trim().isNotEmpty
            ? rawSourceFromArgs.trim()
            : null);

  final inner = decoded['content'] is String
      ? _tryDecodeJsonMap(decoded['content'] as String)
      : null;

  if (sourceId != null) {
    if (!visitedSourceIds.add(sourceId)) {
      return '该历史回读结果存在循环引用，已被隐藏。';
    }
    if (db != null) {
      final toolRow = await (db.select(
        db.toolCalls,
      )..where((t) => t.id.equals(sourceId))).getSingleOrNull();
      if (toolRow != null) {
        final record = toolCallFromRow(toolRow);
        if (record.source?.kind != ToolSourceKind.mcp &&
            requiresToolHistoryAuthorization(record.toolName)) {
          return revokedToolHistoryNotice(
            toolName: record.toolName,
            resultContent: record.result,
            callArguments: record.arguments,
            policy: policy,
            conversationId: conversationId,
            assistantId: assistantId,
            projectId: projectId,
            db: db,
            visitedSourceIds: visitedSourceIds,
          );
        }
        return null;
      }

      final msgRow = await (db.select(
        db.messages,
      )..where((t) => t.id.equals(sourceId))).getSingleOrNull();
      if (msgRow != null) {
        final message = messageFromRow(msgRow);
        final toolResultIds = {
          for (final p in message.parts.whereType<ToolResultPart>())
            p.toolCallId,
        };
        if (toolResultIds.isNotEmpty) {
          final rows = await (db.select(
            db.toolCalls,
          )..where((t) => t.id.isIn(toolResultIds))).get();
          for (final row in rows) {
            final record = toolCallFromRow(row);
            if (record.source?.kind == ToolSourceKind.mcp ||
                !requiresToolHistoryAuthorization(record.toolName)) {
              continue;
            }
            final notice = await revokedToolHistoryNotice(
              toolName: record.toolName,
              resultContent: record.result ?? message.text,
              callArguments: record.arguments,
              policy: policy,
              conversationId: conversationId,
              assistantId: assistantId,
              projectId: projectId,
              db: db,
              visitedSourceIds: visitedSourceIds,
            );
            if (notice != null) return notice;
          }
        }
        return null;
      }

      // `read_history` 按 blockId 回读本会话内的生成界面块或文案块时，sourceId 不在 toolCalls/messages 表，
      // 且分页切片会导致 content 非完整 JSON（inner == null）；直接校验本会话消息块归属后放行。
      if (await _conversationOwnsContentBlock(db, conversationId, sourceId)) {
        return null;
      }
      if (inner != null &&
          (inner['type'] == 'generated_ui' ||
              inner['type'] == 'writing_block')) {
        return null;
      }
      if (inner == null) {
        return '该历史回读结果关联的原始来源已不存在或无法验证权限，已被隐藏。';
      }
    }
  }

  if (inner != null) {
    if (inner['type'] == 'generated_ui' || inner['type'] == 'writing_block') {
      return null;
    }
    if (inner['tool'] is String) {
      final innerTool = inner['tool'] as String;
      if (requiresToolHistoryAuthorization(innerTool)) {
        return revokedToolHistoryNotice(
          toolName: innerTool,
          resultContent: inner['result'] as String?,
          callArguments: inner['arguments'] is Map
              ? Map<String, dynamic>.from(inner['arguments'] as Map)
              : null,
          policy: policy,
          conversationId: conversationId,
          assistantId: assistantId,
          projectId: projectId,
          db: db,
          visitedSourceIds: visitedSourceIds,
        );
      }
      return null;
    }
    if (inner['role'] == 'tool') {
      if (!policy.personalizationEnabled ||
          policy.isTemporarySession ||
          !policy.canReadMemory ||
          !policy.crossConversationSearchEnabled) {
        return '该历史回读结果关联的工具消息无法验证当前授权，已被隐藏。';
      }
    }
    return null;
  }

  return '该历史回读结果无法验证原始来源权限，已被隐藏。';
}

/// 在请求投影阶段过滤已撤销授权的记忆、跨会话与历史回读工具回执，严格保持 `tool_call` 与 `tool_result` 配对。
Future<List<ResolvedMessage>> filterRevokedToolHistory(
  List<ResolvedMessage> messages, {
  required EffectiveContextPolicy policy,
  required String conversationId,
  required String? assistantId,
  required String? projectId,
  AppDatabase? db,
}) async {
  final toolByRecordId = <String, String>{};
  final toolByCallId = <String, String>{};
  final argsByRecordId = <String, Map<String, dynamic>>{};
  final argsByCallId = <String, Map<String, dynamic>>{};
  var hasRelevantCall = false;

  for (final message in messages) {
    for (final part in message.parts) {
      if (part is ResolvedToolCall &&
          !part.isMcp &&
          requiresToolHistoryAuthorization(part.toolName)) {
        hasRelevantCall = true;
        if (part.recordId != null) {
          toolByRecordId[part.recordId!] = part.toolName;
          argsByRecordId[part.recordId!] = part.arguments;
        }
        toolByCallId[part.callId] = part.toolName;
        argsByCallId[part.callId] = part.arguments;
      }
    }
  }
  if (!hasRelevantCall) return messages;

  var modified = false;
  final filtered = <ResolvedMessage>[];
  for (final message in messages) {
    var messageModified = false;
    final nextParts = <ResolvedPart>[];
    for (final part in message.parts) {
      if (part is ResolvedToolResult) {
        final toolName =
            (part.recordId != null ? toolByRecordId[part.recordId!] : null) ??
            toolByCallId[part.callId];
        if (toolName != null) {
          final callArgs =
              (part.recordId != null ? argsByRecordId[part.recordId!] : null) ??
              argsByCallId[part.callId];
          final notice = await revokedToolHistoryNotice(
            toolName: toolName,
            resultContent: part.content,
            callArguments: callArgs,
            policy: policy,
            conversationId: conversationId,
            assistantId: assistantId,
            projectId: projectId,
            db: db,
          );
          if (notice != null) {
            messageModified = true;
            modified = true;
            nextParts.add(
              ResolvedToolResult(
                callId: part.callId,
                content: notice,
                isError: part.isError,
                recordId: part.recordId,
                status: part.status,
                closed: part.closed,
              ),
            );
            continue;
          }
        }
      }
      nextParts.add(part);
    }
    filtered.add(
      messageModified
          ? ResolvedMessage(
              role: message.role,
              parts: nextParts,
              sameModel: message.sameModel,
              sourceMessageId: message.sourceMessageId,
              runtimeContextSections: message.runtimeContextSections,
              isDynamicContext: message.isDynamicContext,
              snapshotVersion: message.snapshotVersion,
            )
          : message,
    );
  }
  return modified ? filtered : messages;
}

bool _readMemoryResultExceedsScope(
  String raw,
  MemoryAccessScope allowed, {
  required String? assistantId,
  required String? projectId,
}) {
  // 1. 解析文本格式：`[记忆 <id> v<rev>；范围 <scopeLabel>...]`
  final headerPattern = RegExp(r'\[记忆 [^\]]+；范围 ([^；\]]+)');
  final matches = headerPattern.allMatches(raw).toList();
  for (final match in matches) {
    final label = match.group(1)?.trim() ?? '';
    if (label == '全局') {
      if (!allowed.allowsGlobal) return true;
    } else if (label.startsWith('项目:')) {
      final owner = label.substring('项目:'.length).trim();
      if (!allowed.allowsProject ||
          owner.isEmpty ||
          projectId == null ||
          owner != projectId) {
        return true;
      }
    } else if (label.isNotEmpty) {
      if (!allowed.allowsAssistant ||
          label == '助手' ||
          assistantId == null ||
          label != assistantId) {
        return true;
      }
    } else {
      return true;
    }
  }
  if (matches.isNotEmpty) return false;
  // 2. 兼容 JSON 列表格式
  final decoded = _tryDecodeJsonMap(raw);
  if (decoded != null) {
    final items = decoded['memories'] ?? decoded['items'];
    if (items is List) {
      for (final item in items) {
        if (item is! Map) return true;
        final scope = (item['scopeType'] ?? item['scope']) as String?;
        final ownerId = (item['ownerId'] ?? item['assistantId']) as String?;
        if (!_scopeAndOwnerAllowed(
          scope,
          ownerId,
          allowed,
          assistantId: assistantId,
          projectId: projectId,
        )) {
          return true;
        }
      }
      return false;
    }
  }
  // 含记忆条目头部但无法解析范围时默认保守隐藏。
  if (raw.contains('[记忆 ') || raw.startsWith('匹配的记忆')) {
    return true;
  }
  return false;
}

bool _memoryMutationResultExceedsScope(
  String raw,
  MemoryAccessScope allowed, {
  required String? assistantId,
  required String? projectId,
}) {
  final decoded = _tryDecodeJsonMap(raw);
  if (decoded == null) return false;

  final scope = (decoded['scope'] ?? decoded['scopeType']) as String?;
  final ownerId = (decoded['ownerId'] ?? decoded['assistantId']) as String?;

  final conflicts = decoded['conflicts'];
  if (conflicts is List) {
    for (final item in conflicts) {
      if (item is! Map) continue;
      final hasConflictContent =
          item['content'] is String &&
          (item['content'] as String).trim().isNotEmpty;
      final itemScope =
          (item['scope'] ?? item['scopeType'] ?? scope) as String?;
      final itemOwner =
          (item['ownerId'] ?? item['assistantId'] ?? ownerId) as String?;
      if (hasConflictContent || itemScope != null) {
        if (!_scopeAndOwnerAllowed(
          itemScope,
          itemOwner,
          allowed,
          assistantId: assistantId,
          projectId: projectId,
        )) {
          return true;
        }
      }
    }
  }

  final hasTopContent =
      decoded['content'] is String &&
      (decoded['content'] as String).trim().isNotEmpty;
  if (hasTopContent || scope != null) {
    if (!_scopeAndOwnerAllowed(
      scope,
      ownerId,
      allowed,
      assistantId: assistantId,
      projectId: projectId,
    )) {
      return true;
    }
  }
  return false;
}

bool _scopeAndOwnerAllowed(
  String? scope,
  String? ownerId,
  MemoryAccessScope allowed, {
  required String? assistantId,
  required String? projectId,
}) => switch (scope) {
  'global' => allowed.allowsGlobal && (ownerId == null || ownerId.isEmpty),
  'assistant' =>
    allowed.allowsAssistant &&
        assistantId != null &&
        ownerId != null &&
        ownerId == assistantId,
  'project' =>
    allowed.allowsProject &&
        projectId != null &&
        ownerId != null &&
        ownerId == projectId,
  _ => false,
};

Future<bool> _conversationOwnsContentBlock(
  AppDatabase db,
  String conversationId,
  String blockId,
) async {
  final rows = await (db.select(
    db.messages,
  )..where((t) => t.conversationId.equals(conversationId))).get();
  for (final row in rows) {
    final msg = messageFromRow(row);
    for (final part in msg.parts) {
      if ((part is GeneratedUiPart && part.blockId == blockId) ||
          (part is WritingBlockPart && part.blockId == blockId)) {
        return true;
      }
    }
  }
  return false;
}

Map<String, dynamic>? _tryDecodeJsonMap(String raw) {
  try {
    final decoded = jsonDecode(raw);
    return decoded is Map<String, dynamic> ? decoded : null;
  } on FormatException {
    return null;
  }
}

({Set<String> conversationIds, bool unverifiablePayload})
_extractReferencedConversationIds(
  String toolName,
  String raw, {
  Map<String, dynamic>? callArguments,
}) {
  final ids = <String>{};
  final argConvId = callArguments?['conversationId'];
  if (toolName == 'read_conversation' &&
      argConvId is String &&
      argConvId.trim().isNotEmpty) {
    ids.add(argConvId.trim());
  }
  final decoded = _tryDecodeJsonMap(raw);
  if (decoded == null) {
    return (conversationIds: ids, unverifiablePayload: false);
  }
  if (toolName == 'read_conversation') {
    final direct = decoded['conversationId'];
    if (direct is String && direct.trim().isNotEmpty) {
      ids.add(direct.trim());
    } else if (decoded['content'] is String) {
      final inner = _tryDecodeJsonMap(decoded['content'] as String);
      if (inner != null &&
          inner['conversationId'] is String &&
          (inner['conversationId'] as String).trim().isNotEmpty) {
        ids.add((inner['conversationId'] as String).trim());
      }
    }
    final hasHistoricalData =
        decoded['historicalData'] == true ||
        decoded['messages'] is List ||
        decoded['content'] is String;
    return (
      conversationIds: ids,
      unverifiablePayload: hasHistoricalData && ids.isEmpty,
    );
  }
  if (toolName == 'search_history') {
    final hits = decoded['hits'];
    if (hits is List) {
      for (final hit in hits) {
        if (hit is! Map) {
          return (conversationIds: ids, unverifiablePayload: true);
        }
        final convId = hit['conversationId'];
        if (convId is String && convId.trim().isNotEmpty) {
          ids.add(convId.trim());
        } else {
          return (conversationIds: ids, unverifiablePayload: true);
        }
      }
    }
  }
  return (conversationIds: ids, unverifiablePayload: false);
}
