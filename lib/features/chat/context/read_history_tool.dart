import 'dart:convert';

import '../../../data/datasources/local/app_database.dart';
import '../../../data/models/conversation.dart';
import '../../../data/models/message_part.dart';
import '../../../data/models/personalization.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/tool_call_repository.dart';
import '../../../providers/request_plan.dart';
import '../../tools/tool.dart';
import '../../tools/file_tools.dart';
import '../../tools/search_tools.dart';
import '../../tools/video_read_tools.dart';
import '../../generative_ui/engine/ui_prompt_spec.dart';
import '../../mcp/mcp_proxy_tools.dart';
import '../../skills/read_skill_tool.dart';
import '../../memory/memory_tools.dart';
import '../../web_search/web_tools.dart';
import 'cross_conversation_tools.dart';
import 'tool_history_authorization.dart';

/// 宿主类型白名单；不接受 MCP 自报的 readOnly 或同名工具。
bool historyReadOnlyTool(Tool? tool) =>
    tool is SystemInfoTool ||
    tool is ReadFileTool ||
    tool is VideoMetadataTool ||
    tool is VideoReadTool ||
    tool is ListFilesTool ||
    tool is WorkspaceSearchTool ||
    tool is WebSearchTool ||
    tool is MoonshotBuiltinWebSearchTool ||
    tool is WebFetchTool ||
    tool is ReadSkillTool ||
    tool is ReadUiSpecTool ||
    tool is McpSearchTool ||
    tool is ReadHistoryTool ||
    tool is SearchHistoryTool ||
    tool is ReadConversationTool ||
    (tool is MemoryTool && !tool.write);

class ReadHistoryTool extends Tool {
  const ReadHistoryTool(this.conversations, this.calls, {this.auth, this.db});
  final ConversationRepository conversations;
  final ToolCallRepository calls;
  final MemoryToolAuth? auth;
  final AppDatabase? db;

  Future<EffectiveContextPolicy?> _resolveLivePolicy(
    Conversation conversation,
  ) async {
    if (auth != null) {
      return auth!.resolveLivePolicy();
    }
    if (conversation.isTemporary || conversation.sessionContextPolicy != null) {
      return resolveEffectiveContextPolicy(
        global: const GlobalPersonalizationSettings(),
        isTemporarySession: conversation.isTemporary,
        sessionPolicy: conversation.sessionContextPolicy,
        hasProject: conversation.projectId != null,
      );
    }
    return null;
  }

  @override
  String get name => 'read_history';
  @override
  String get description => '按 sourceId 读取当前会话历史中的原始消息、生成界面描述或工具调用记录。';
  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'sourceId': {'type': 'string'},
      'description': toolDescriptionSchemaProperty,
      'cursor': {'type': 'string'},
      'maxBytes': {'type': 'integer', 'minimum': 512, 'maximum': 8192},
    },
    'required': ['sourceId'],
    'additionalProperties': false,
  };
  @override
  Set<String> get requiredCapabilities => const {};
  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;
  @override
  String describeAction(Map<String, dynamic> arguments) => '读取本会话历史来源';
  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    cancellation.throwIfCancelled();
    final sourceId = arguments['sourceId'] as String;
    final thread = await conversations.getThread(context.conversationId);
    if (thread == null) return const ToolOutcome.failure('会话已不存在');
    final branch = thread.branch;
    final message = branch.where((m) => m.id == sourceId).firstOrNull;
    Object evidence;
    if (message != null) {
      // 若该消息包含已撤销授权的记忆或跨会话工具回执，隐藏其文本载荷，防止绕过工具记录权限检查。
      String? revokedMessageNotice;
      final toolResultIds = {
        for (final part in message.parts.whereType<ToolResultPart>())
          part.toolCallId,
      };
      if (toolResultIds.isNotEmpty) {
        final livePolicy = await _resolveLivePolicy(thread.conversation);
        if (livePolicy != null) {
          final records = await conversations.toolCallsByIds(toolResultIds);
          for (final record in records.values) {
            if (record.source?.kind == ToolSourceKind.mcp ||
                !requiresToolHistoryAuthorization(record.toolName)) {
              continue;
            }
            final notice = await revokedToolHistoryNotice(
              toolName: record.toolName,
              resultContent: record.result ?? message.text,
              callArguments: record.arguments,
              policy: livePolicy,
              conversationId: context.conversationId,
              assistantId: auth?.assistantId ?? thread.conversation.assistantId,
              projectId: auth?.projectId ?? thread.conversation.projectId,
              db: db,
            );
            if (notice != null) {
              revokedMessageNotice = notice;
              break;
            }
          }
        }
      }
      evidence = {
        'role': message.role.name,
        'status': message.status.name,
        'parts': [
          for (final part in message.parts)
            switch (part) {
              TextPart(:final text) => {'text': revokedMessageNotice ?? text},
              RuntimeContextPart(:final section, :final text) => {
                'runtimeContext': section,
                'text': text,
              },
              ReasoningPart(:final publicText) => {'reasoning': publicText},
              ImagePart(:final attachmentId) ||
              DocumentPart(
                :final attachmentId,
              ) => {'attachmentId': attachmentId},
              ToolCallPart(:final toolCallId) ||
              ToolResultPart(:final toolCallId) => {'sourceId': toolCallId},
              IncompleteToolCallPart(
                :final toolName,
                :final reason,
                :final description,
                :final target,
              ) =>
                {
                  'tool': toolName,
                  'status': reason.name,
                  'description': ?description,
                  'target': ?target,
                },
              GeneratedUiPart(
                :final uiId,
                :final blockId,
                :final revision,
                :final title,
                :final form,
                :final rawSource,
              ) =>
                {
                  'generatedUi': uiId,
                  'sourceRef': blockId,
                  'revision': revision,
                  'title': ?title,
                  'form': form,
                  'rawSource': rawSource,
                },
              WritingBlockPart(
                :final draftId,
                :final blockId,
                :final revision,
                :final title,
                :final kind,
                :final content,
              ) =>
                {
                  'writingBlock': draftId,
                  'sourceRef': blockId,
                  'revision': revision,
                  if (title.isNotEmpty) 'title': title,
                  'kind': kind,
                  'content': content,
                },
              UiEventPart(
                :final kind,
                :final uiId,
                :final title,
                :final summary,
              ) =>
                {
                  'uiEvent': kind.name,
                  'uiId': uiId,
                  'title': title,
                  if (summary.isNotEmpty) 'summary': summary,
                },
              ProviderPart() => const <String, dynamic>{},
            },
        ],
      };
    } else {
      // 优先检查是否为当前分支中生成式 UI 块或文案块的 sourceRef（blockId）
      GeneratedUiPart? matchedUi;
      WritingBlockPart? matchedDraft;
      String? matchedMsgId;
      for (final m in branch) {
        for (final p in m.parts) {
          if (p is GeneratedUiPart && p.blockId == sourceId) {
            matchedUi = p;
            matchedMsgId = m.id;
            break;
          }
          if (p is WritingBlockPart && p.blockId == sourceId) {
            matchedDraft = p;
            matchedMsgId = m.id;
            break;
          }
        }
        if (matchedUi != null || matchedDraft != null) break;
      }

      if (matchedUi != null) {
        evidence = {
          'type': 'generated_ui',
          'messageId': matchedMsgId,
          'uiId': matchedUi.uiId,
          'blockId': matchedUi.blockId,
          'revision': matchedUi.revision,
          'form': matchedUi.form,
          if (matchedUi.title != null) 'title': matchedUi.title,
          'status': matchedUi.status.name,
          'rawSource': matchedUi.rawSource,
        };
      } else if (matchedDraft != null) {
        evidence = {
          'type': 'writing_block',
          'messageId': matchedMsgId,
          'draftId': matchedDraft.draftId,
          'blockId': matchedDraft.blockId,
          'revision': matchedDraft.revision,
          if (matchedDraft.title.isNotEmpty) 'title': matchedDraft.title,
          'kind': matchedDraft.kind,
          'status': matchedDraft.status.name,
          'content': matchedDraft.content,
        };
      } else {
        // 先验证当前分支的引用，再查记录；不能凭任意 ID 读取其他会话。
        final referenced = branch
            .expand((m) => m.parts)
            .any((p) => p is ToolCallPart && p.toolCallId == sourceId);
        if (!referenced) {
          return const ToolOutcome.failure(
            '来源不在当前会话分支，无法读取',
            errorCode: 'historyScope',
          );
        }
        final record = await calls.getById(sourceId);
        if (!branch.any((m) => m.id == record.assistantMessageId)) {
          return const ToolOutcome.failure('来源归属不匹配');
        }
        if (record.source?.kind != ToolSourceKind.mcp &&
            requiresToolHistoryAuthorization(record.toolName)) {
          final livePolicy = await _resolveLivePolicy(thread.conversation);
          if (livePolicy != null) {
            final notice = await revokedToolHistoryNotice(
              toolName: record.toolName,
              resultContent: record.result,
              callArguments: record.arguments,
              policy: livePolicy,
              conversationId: context.conversationId,
              assistantId: auth?.assistantId ?? thread.conversation.assistantId,
              projectId: auth?.projectId ?? thread.conversation.projectId,
              db: db,
            );
            if (notice != null) {
              return ToolOutcome.failure(notice, errorCode: 'historyScope');
            }
          }
        }
        evidence = {
          'tool': record.toolName,
          'status': record.status.name,
          'target': record.target,
          'arguments': record.arguments,
          'result': record.result,
          'errorCode': record.errorCode,
          'artifacts': record.artifacts,
          'decision': record.decision?.name,
          if (record.permission != null)
            'permission': record.permission!.toJson(),
        };
      }
    }
    cancellation.throwIfCancelled();
    return historyPage(
      sourceId: sourceId,
      content: jsonEncode(evidence),
      cursor: arguments['cursor'] as String?,
      maxBytes: arguments['maxBytes'] as int? ?? 8192,
    );
  }
}

/// 上限包含 JSON 元数据和 cursor；按 rune 边界分页，优先完整行。
ToolOutcome historyPage({
  required String sourceId,
  required String content,
  String? cursor,
  int maxBytes = 8192,
}) {
  final limit = maxBytes.clamp(512, 8192);
  final revision = contextHash([sourceId, content]);
  var offset = 0;
  if (cursor != null) {
    try {
      final value = jsonDecode(
        utf8.decode(base64Url.decode(cursor)),
      ) as Map<String, dynamic>;
      if (value['r'] != revision || value['o'] is! int) {
        throw const FormatException();
      }
      offset = value['o'] as int;
    } catch (_) {
      return const ToolOutcome.failure(
        '来源或续读位置已变化，请不带 cursor 从头读取',
        errorCode: 'historyCursor',
      );
    }
  }
  final runes = content.runes.toList();
  if (offset < 0 || offset > runes.length) {
    return const ToolOutcome.failure('续读位置无效，请从头读取');
  }
  String packet(int end) => jsonEncode({
    'sourceId': sourceId,
    'historicalData': true,
    'offset': offset,
    'content': String.fromCharCodes(runes.sublist(offset, end)),
    'complete': end == runes.length,
    if (end < runes.length)
      'nextCursor': base64Url.encode(
        utf8.encode(jsonEncode({'r': revision, 'o': end})),
      ),
  });
  var low = offset;
  var high = runes.length;
  while (low < high) {
    final mid = (low + high + 1) ~/ 2;
    if (utf8.encode(packet(mid)).length <= limit) {
      low = mid;
    } else {
      high = mid - 1;
    }
  }
  if (low == offset && offset < runes.length) {
    return const ToolOutcome.failure('分页元数据超过返回预算');
  }
  if (low < runes.length) {
    final newline = runes.sublist(offset, low).lastIndexOf(10);
    if (newline >= 0) low = offset + newline + 1;
  }
  final result = packet(low);
  if (utf8.encode(result).length > limit) {
    return const ToolOutcome.failure('分页元数据超过返回预算');
  }
  return ToolOutcome.success(result);
}
