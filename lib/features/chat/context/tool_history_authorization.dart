import 'dart:convert';

import '../../../data/datasources/local/app_database.dart';
import '../../../data/models/assistant.dart';
import '../../../data/models/chat_request.dart';
import '../../../data/models/personalization.dart';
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

bool isPersonalizationHistoryTool(String toolName) =>
    memoryHistoryToolNames.contains(toolName) ||
    crossConversationHistoryToolNames.contains(toolName);

/// 核验已落库的记忆或跨会话工具回执在当前实时权限下是否仍允许暴露；允许时返回 null，否则返回隐藏说明。
Future<String?> revokedToolHistoryNotice({
  required String toolName,
  required String? resultContent,
  required EffectiveContextPolicy policy,
  required String conversationId,
  required String? assistantId,
  required String? projectId,
  AppDatabase? db,
}) async {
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
          )) {
        return '该历史记忆工具结果超出当前读取范围，已被隐藏。';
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
    if (db != null && resultContent != null && resultContent.isNotEmpty) {
      final targetIds = _extractReferencedConversationIds(
        toolName,
        resultContent,
      );
      if (targetIds.isNotEmpty) {
        final assistantCache = <String, Assistant>{};
        for (final targetId in targetIds) {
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

/// 在请求投影阶段过滤已撤销授权的记忆与跨会话工具回执，严格保持 `tool_call` 与 `tool_result` 配对。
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
  var hasRelevantCall = false;

  for (final message in messages) {
    for (final part in message.parts) {
      if (part is ResolvedToolCall &&
          !part.isMcp &&
          isPersonalizationHistoryTool(part.toolName)) {
        hasRelevantCall = true;
        if (part.recordId != null) {
          toolByRecordId[part.recordId!] = part.toolName;
        }
        toolByCallId[part.callId] = part.toolName;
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
          final notice = await revokedToolHistoryNotice(
            toolName: toolName,
            resultContent: part.content,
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
  for (final match in headerPattern.allMatches(raw)) {
    final label = match.group(1)?.trim() ?? '';
    if (label == '全局') {
      if (!allowed.allowsGlobal) return true;
    } else if (label.startsWith('项目:')) {
      final owner = label.substring('项目:'.length).trim();
      if (!allowed.allowsProject ||
          projectId == null ||
          (owner.isNotEmpty && owner != projectId)) {
        return true;
      }
    } else if (label.isNotEmpty) {
      if (!allowed.allowsAssistant ||
          (label != '助手' && (assistantId == null || label != assistantId))) {
        return true;
      }
    }
  }
  // 2. 兼容 JSON 列表格式
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) {
      final items = decoded['memories'] ?? decoded['items'];
      if (items is List) {
        for (final item in items) {
          if (item is! Map) continue;
          final scope = (item['scopeType'] ?? item['scope']) as String?;
          if (!_scopeNameAllowed(scope, allowed)) return true;
        }
      }
    }
  } on FormatException {
    // 非 JSON 回执按上方文本格式判断即可。
  }
  return false;
}

bool _memoryMutationResultExceedsScope(String raw, MemoryAccessScope allowed) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) {
      final scope = (decoded['scope'] ?? decoded['scopeType']) as String?;
      if (scope != null && !_scopeNameAllowed(scope, allowed)) return true;
    }
  } on FormatException {
    return false;
  }
  return false;
}

bool _scopeNameAllowed(String? scope, MemoryAccessScope allowed) =>
    switch (scope) {
      'global' => allowed.allowsGlobal,
      'project' => allowed.allowsProject,
      'assistant' => allowed.allowsAssistant,
      _ => true,
    };

Set<String> _extractReferencedConversationIds(String toolName, String raw) {
  final ids = <String>{};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) return ids;
    if (toolName == 'read_conversation') {
      final direct = decoded['conversationId'];
      if (direct is String && direct.trim().isNotEmpty) {
        ids.add(direct.trim());
      } else if (decoded['content'] is String) {
        final inner = jsonDecode(decoded['content'] as String);
        if (inner is Map<String, dynamic> &&
            inner['conversationId'] is String &&
            (inner['conversationId'] as String).trim().isNotEmpty) {
          ids.add((inner['conversationId'] as String).trim());
        }
      }
    } else if (toolName == 'search_history') {
      final hits = decoded['hits'];
      if (hits is List) {
        for (final hit in hits) {
          if (hit is Map &&
              hit['conversationId'] is String &&
              (hit['conversationId'] as String).trim().isNotEmpty) {
            ids.add((hit['conversationId'] as String).trim());
          }
        }
      }
    }
  } on FormatException {
    return ids;
  }
  return ids;
}
