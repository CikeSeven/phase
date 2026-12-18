import 'dart:convert';

import '../../../core/error/failure.dart';
import '../../../core/utils/logger.dart';
import '../../../data/models/assistant.dart';
import '../../../data/models/chat_message.dart';
import '../../../data/models/conversation.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/models/personalization.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/conversation_repository.dart';
import '../../../data/repositories/memory_repository.dart';
import '../../../data/repositories/personalization_repository.dart';
import '../tools/tool.dart';
import 'memory_embedding_service.dart';
import 'memory_retrieval_service.dart';

/// 仅当本次具体调用预览获得用户明确人工批准（单次确认或本轮授权的首条明确批准）时返回 true。
/// `ToolPolicy.allow`、`PermissionMode.fullAccess` 自动放行以及后续静默复用的本轮授权均不计作人工确认。
bool _isExplicitlyApprovedByUser(ToolContext context) {
  if (!context.confirmed) return false;
  final grant = context.permissionGrant;
  if (grant == null) return true;
  return grant.approvedCallId == context.toolCallId;
}

final _reRememberIntentPattern = RegExp(
  r'(重新记(?:住|一下|下|录|起)?|再次记(?:住|一下|下|录)?|再记(?:住|一下|下|录)'
  r'|恢复记(?:住|忆|录)|解除(?:遗忘)?抑制|取消(?:遗忘)?抑制|允许重新记(?:住|忆)'
  r'|把.{0,12}(?:重新|再)记(?:住|一下|下|录)?'
  r'|\b(?:re-?remember|unforget|remember\s+(?:this|that|it)?\s*again'
  r'|restore\s+(?:the\s+|that\s+|this\s+)?memory'
  r'|clear\s+(?:the\s+)?suppression)\b)',
  caseSensitive: false,
);

/// 判断用户本轮原话是否包含明确的「重新记住 / 解除遗忘抑制」意图。
bool hasExplicitReRememberCue(String? userText) {
  if (userText == null) return false;
  final trimmed = userText.trim();
  if (trimmed.isEmpty) return false;
  return _reRememberIntentPattern.hasMatch(trimmed);
}

/// 记忆工具共用的实时权限复核器：冻结快照与实时策略取单调交集，运行中收紧权限立即生效。
class MemoryToolAuth {
  const MemoryToolAuth({
    required this.assistants,
    required this.assistantId,
    required this.scope,
    this.personalization,
    this.conversations,
    this.conversationId,
    this.projectId,
    this.effectivePolicy,
  });

  final AssistantRepository assistants;
  final PersonalizationRepository? personalization;
  final ConversationRepository? conversations;
  final String? conversationId;
  final String? assistantId;
  final String? projectId;
  final MemoryScope scope;
  final EffectiveContextPolicy? effectivePolicy;

  Future<Assistant?> _readAssistant() async {
    try {
      return assistantId == null
          ? null
          : await assistants.getById(assistantId!);
    } on Failure {
      rethrow;
    } on Exception catch (error) {
      throw StorageFailure('读取记忆权限失败', cause: error);
    }
  }

  Future<Conversation?> _readConversation() async {
    if (conversations == null || conversationId == null) return null;
    try {
      return (await conversations!.getThread(conversationId!))?.conversation;
    } on Failure {
      rethrow;
    } on Exception catch (error) {
      throw StorageFailure('读取会话权限失败', cause: error);
    }
  }

  Future<GlobalPersonalizationSettings> _readGlobal() async {
    if (personalization == null) return const GlobalPersonalizationSettings();
    try {
      return await personalization!.load();
    } on Failure {
      rethrow;
    } on Exception catch (error) {
      throw StorageFailure('读取个性化策略失败', cause: error);
    }
  }

  /// 读取最新全局个性化设置（供检索服务校验向量出站授权与预算）。
  Future<GlobalPersonalizationSettings> readGlobalSettings() => _readGlobal();

  /// 计算冻结快照与实时配置的更严格交集，保证权限收紧后无法继续读写。
  Future<EffectiveContextPolicy> resolveLivePolicy() async {
    final assistant = await _readAssistant();
    if (assistantId != null && assistant == null) {
      return _deniedPolicy;
    }
    final conversation = await _readConversation();
    if (conversations != null &&
        conversationId != null &&
        conversation == null) {
      return _deniedPolicy;
    }
    final global = await _readGlobal();
    final live = resolveEffectiveContextPolicy(
      global: global,
      assistantPolicy: assistant?.contextPolicy,
      legacyAssistantMemoryScope: assistant?.memoryScope,
      isTemporarySession: conversation?.isTemporary ?? false,
      sessionPolicy: conversation?.sessionContextPolicy,
      hasProject: projectId != null,
    );
    final frozen =
        effectivePolicy ??
        resolveEffectiveContextPolicy(
          global: const GlobalPersonalizationSettings(),
          legacyAssistantMemoryScope: scope,
          hasProject: projectId != null,
        );
    return frozen.intersect(live);
  }

  Future<MemoryScope> currentLegacyScope() async {
    final live = await resolveLivePolicy();
    return live.memoryReadScope.toLegacy();
  }

  Future<ToolPolicy> currentPolicy({required bool isWrite}) async {
    final live = await resolveLivePolicy();
    if (live.isTemporarySession || !live.personalizationEnabled) {
      return ToolPolicy.deny;
    }
    if (isWrite) {
      if (!live.canWriteMemoryByTool) return ToolPolicy.deny;
      return live.mainSessionWriteApproval;
    }
    return live.canReadMemory ? ToolPolicy.allow : ToolPolicy.deny;
  }

  /// 读取本轮用户原话并校验是否明确要求「重新记住 / 解除遗忘抑制」。
  /// 模型自行声明、审批放行或无法读取用户原话时一律返回 false。
  Future<bool> hasExplicitReRememberIntent(
    String sourceMessageId, {
    String? overrideUserText,
  }) async {
    if (overrideUserText != null) {
      return hasExplicitReRememberCue(overrideUserText);
    }
    if (conversations == null || conversationId == null) return false;
    final ConversationThread? thread;
    try {
      thread = await conversations!.getThread(conversationId!);
    } on Failure {
      return false;
    } on Exception {
      return false;
    }
    if (thread == null || thread.branch.isEmpty) return false;
    ChatMessage? target;
    for (final msg in thread.branch.reversed) {
      if (msg.id == sourceMessageId && msg.role == ChatRole.user) {
        target = msg;
        break;
      }
    }
    target ??= thread.branch.reversed
        .where((m) => m.role == ChatRole.user)
        .firstOrNull;
    return hasExplicitReRememberCue(target?.text);
  }

  static const _deniedPolicy = EffectiveContextPolicy(
    personalizationEnabled: false,
    isTemporarySession: true,
    userProfileEnabled: false,
    userInstructionsEnabled: false,
    memoryReadScope: MemoryAccessScope.none,
    memoryWriteScope: MemoryAccessScope.none,
    memoryWriteDisabled: true,
    memoryWriteApproval: ToolPolicy.deny,
    proactiveInjectionEnabled: false,
    autoConsolidationEnabled: false,
    backgroundUpdateMode: MemoryUpdateMode.explicitOnly,
    recentConversationsEnabled: false,
    crossConversationSearchEnabled: false,
    projectContextEnabled: false,
    environmentContextEnabled: false,
    uiPerceptionEnabled: false,
    semanticHybridEnabled: false,
    recentConversationLimit: 0,
    lookbackDays: 0,
    budgetConfig: PersonalizationBudgetConfig(),
  );
}

const _memoryCategoryValues = [
  'fact',
  'preference',
  'project',
  'experience',
  'assistantKnowledge',
  'other',
];

bool _scopeAllowedForWrite(
  MemoryAccessScope allowed,
  MemoryScopeType targetScope,
  String? ownerId, {
  required String? assistantId,
  required String? projectId,
}) => switch (targetScope) {
  MemoryScopeType.global => allowed.allowsGlobal && ownerId == null,
  MemoryScopeType.assistant =>
    allowed.allowsAssistant && assistantId != null && ownerId == assistantId,
  MemoryScopeType.project =>
    allowed.allowsProject && projectId != null && ownerId == projectId,
};

bool _scopeAllowedForRead(
  MemoryAccessScope allowed,
  MemoryScopeType targetScope,
  String? ownerId, {
  required String? assistantId,
  required String? projectId,
}) => _scopeAllowedForWrite(
  allowed,
  targetScope,
  ownerId,
  assistantId: assistantId,
  projectId: projectId,
);

String _scopeName(MemoryScopeType scope) => switch (scope) {
  MemoryScopeType.global => '全局',
  MemoryScopeType.assistant => '助手',
  MemoryScopeType.project => '项目',
};

/// 同轮记忆工具写操作变更事件，供上下文协调器在同轮工具循环内执行增量失效与同步。
enum MemoryMutationAction { create, replace, merge, update, delete }

class MemoryMutationEvent {
  const MemoryMutationEvent({
    required this.action,
    required this.memoryId,
    this.mergedIds = const [],
    this.newRevision,
  });

  final MemoryMutationAction action;
  final String memoryId;
  final List<String> mergedIds;
  final int? newRevision;

  Set<String> get affectedIds => {memoryId, ...mergedIds};
}

/// 记忆读取与写入工具（`read_memory` / `write_memory`）。
class MemoryTool extends Tool {
  const MemoryTool({
    required this.repository,
    required this.assistants,
    required this.assistantId,
    required this.scope,
    required this.sourceMessageId,
    required this.write,
    this.personalization,
    this.conversations,
    this.conversationId,
    this.projectId,
    this.effectivePolicy,
    this.currentUserMessageText,
    this.retrievalService,
    this.embeddingService,
    this.onMutated,
  });

  final MemoryRepository repository;
  final AssistantRepository assistants;
  final PersonalizationRepository? personalization;
  final ConversationRepository? conversations;
  final String? conversationId;
  final String? assistantId;
  final String? projectId;
  final String sourceMessageId;
  final MemoryScope scope;
  final EffectiveContextPolicy? effectivePolicy;
  final String? currentUserMessageText;
  final bool write;
  final MemoryRetrievalService? retrievalService;
  final MemoryEmbeddingService? embeddingService;
  final void Function(MemoryMutationEvent event)? onMutated;

  MemoryToolAuth get _auth => MemoryToolAuth(
    assistants: assistants,
    personalization: personalization,
    conversations: conversations,
    conversationId: conversationId,
    assistantId: assistantId,
    projectId: projectId,
    scope: scope,
    effectivePolicy: effectivePolicy,
  );

  Future<MemoryScope> currentScope() => _auth.currentLegacyScope();

  Future<ToolPolicy> currentPolicy() => _auth.currentPolicy(isWrite: write);

  @override
  String get name => write ? 'write_memory' : 'read_memory';

  @override
  String get description {
    if (!write) {
      return '按关键词或分类检索当前授权范围内的长期记忆；query 为空时列出近期有效条目。';
    }
    final policy = effectivePolicy;
    final canAutoSaveStableFact =
        policy != null &&
        policy.canWriteMemoryByTool &&
        policy.backgroundUpdateMode == MemoryUpdateMode.autoUpdate &&
        policy.mainSessionWriteApproval == ToolPolicy.allow;
    if (canAutoSaveStableFact) {
      return '保存长期记忆条目。用户明确要求记住或纠正时调用，也可在自动更新授权下及时保存明确、稳定的重要事实或偏好，不写入临时寒暄或一次性细节；支持指定作用域（assistant/global/project）、分类与置顶，可按 mode 执行新增、替换或合并。';
    }
    return '保存长期记忆条目。仅在用户明确要求记住、纠正或替换长期事实时调用，遵循当前审批策略；支持指定作用域（assistant/global/project）、分类与置顶，可按 mode 执行新增、替换或合并。';
  }

  @override
  Map<String, dynamic> get inputSchema => write
      ? const {
          'type': 'object',
          'properties': {
            'description': toolDescriptionSchemaProperty,
            'scope': {
              'type': 'string',
              'enum': ['assistant', 'global', 'project'],
            },
            'content': {'type': 'string', 'maxLength': 2000},
            'category': {'type': 'string', 'enum': _memoryCategoryValues},
            'topic': {'type': 'string', 'maxLength': 80},
            'pinned': {'type': 'boolean'},
            'expiresAt': {'type': 'string'},
            'mode': {
              'type': 'string',
              'enum': ['add', 'replace', 'merge'],
            },
            'targetId': {'type': 'string'},
            'expectedRevision': {'type': 'integer', 'minimum': 1},
            'mergeIds': {
              'type': 'array',
              'items': {'type': 'string'},
              'maxItems': 10,
            },
            'expectedMergeRevisions': {
              'type': 'object',
              'additionalProperties': {'type': 'integer', 'minimum': 1},
            },
            'force': {'type': 'boolean'},
            'reRemember': {'type': 'boolean'},
            'clearSuppression': {'type': 'boolean'},
          },
          'required': ['content', 'scope'],
          'additionalProperties': false,
        }
      : const {
          'type': 'object',
          'properties': {
            'description': toolDescriptionSchemaProperty,
            'query': {'type': 'string', 'minLength': 0, 'maxLength': 200},
            'category': {'type': 'string', 'enum': _memoryCategoryValues},
            'limit': {'type': 'integer', 'minimum': 1, 'maximum': 20},
          },
          'required': ['query'],
          'additionalProperties': false,
        };

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy {
    if (!write) return ToolPolicy.allow;
    final policy = effectivePolicy;
    if (policy == null) return ToolPolicy.ask;
    if (!policy.canWriteMemoryByTool) return ToolPolicy.deny;
    return policy.mainSessionWriteApproval;
  }

  @override
  String describeAction(Map<String, dynamic> arguments) {
    if (!write) return '检索长期记忆';
    final scopeLabel = switch (arguments['scope']) {
      'global' => '全局',
      'project' => '项目',
      _ => '助手',
    };
    return switch (arguments['mode']) {
      'replace' => '替换$scopeLabel记忆',
      'merge' => '合并$scopeLabel记忆',
      _ => '保存$scopeLabel记忆',
    };
  }

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    if (!write) {
      if (arguments['query'] is! String ||
          (arguments['query'] as String).length > 200) {
        return '查询最多 200 字';
      }
      if (arguments['category'] != null &&
          !_memoryCategoryValues.contains(arguments['category'])) {
        return '记忆分类无效';
      }
      if (arguments['limit'] != null &&
          (arguments['limit'] is! int ||
              (arguments['limit'] as int) < 1 ||
              (arguments['limit'] as int) > 20)) {
        return 'limit 须为 1–20 的整数';
      }
      return null;
    }
    if (arguments['content'] is! String ||
        (arguments['content'] as String).trim().isEmpty ||
        (arguments['content'] as String).length > 2000 ||
        !['assistant', 'global', 'project'].contains(arguments['scope'])) {
      return '记忆内容或范围无效';
    }
    if (arguments['category'] != null &&
        !_memoryCategoryValues.contains(arguments['category'])) {
      return '记忆分类无效';
    }
    if (arguments['topic'] case final String topic when topic.length > 80) {
      return 'topic 最多 80 字';
    }
    if (arguments['expiresAt'] case final String raw when raw.isNotEmpty) {
      if (DateTime.tryParse(raw) == null) {
        return 'expiresAt 须为 ISO-8601 时间格式';
      }
    }
    final mode = arguments['mode'] as String?;
    if (mode != null && !['add', 'replace', 'merge'].contains(mode)) {
      return 'mode 仅支持 add、replace 或 merge';
    }
    if ((mode == 'replace' || mode == 'merge') &&
        (arguments['targetId'] is! String ||
            (arguments['targetId'] as String).trim().isEmpty ||
            arguments['expectedRevision'] is! int)) {
      return '$mode 模式需要提供 targetId 与 expectedRevision';
    }
    if (arguments['mergeIds'] != null && arguments['mergeIds'] is! List) {
      return 'mergeIds 须为记忆 ID 数组';
    }
    final targetId = (arguments['targetId'] as String?)?.trim() ?? '';
    final rawMergeIds = arguments['mergeIds'] as List?;
    final secondaryIds = <String>{};
    if (rawMergeIds != null) {
      for (final item in rawMergeIds) {
        if (item is! String || item.trim().isEmpty) {
          return 'mergeIds 中每项须为非空记忆 ID';
        }
        final trimmed = item.trim();
        if (trimmed != targetId) secondaryIds.add(trimmed);
      }
    }
    if (secondaryIds.isNotEmpty) {
      if (mode != 'merge') {
        return '提供 mergeIds 时 mode 必须为 merge';
      }
      final rawRevMap = arguments['expectedMergeRevisions'];
      if (rawRevMap is! Map) {
        return '合并记忆时必须提供所有待合并条目的 expectedMergeRevisions';
      }
      for (final otherId in secondaryIds) {
        final rev = rawRevMap[otherId];
        if (rev is! int || rev < 1) {
          return '缺少待合并记忆 $otherId 的有效预期版本号 expectedMergeRevisions';
        }
      }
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
    final livePolicy = await _auth.resolveLivePolicy();
    cancellation.throwIfCancelled();

    if (livePolicy.isTemporarySession) {
      return const ToolOutcome.failure('临时会话不读取或写入长期记忆');
    }
    if (!livePolicy.personalizationEnabled) {
      return const ToolOutcome.failure('当前会话已关闭个性化与长期记忆');
    }

    if (!write) {
      if (!livePolicy.canReadMemory) {
        return const ToolOutcome.failure('记忆读取已停用');
      }
      final category = arguments['category'] is String
          ? MemoryCategory.fromName(arguments['category'] as String)
          : null;
      final limit = (arguments['limit'] as int?) ?? 20;
      final globalSettings = await _auth.readGlobalSettings();
      cancellation.throwIfCancelled();
      final retrieval =
          retrievalService ??
          MemoryRetrievalService(
            memories: repository,
            embeddingService: embeddingService,
          );
      final result = await retrieval.search(
        query: arguments['query'] as String,
        scope: livePolicy.memoryReadScope,
        policy: livePolicy,
        globalSettings: globalSettings,
        assistantId: assistantId,
        projectId: projectId,
        category: category,
        maxResults: limit,
        maxCharacters: 4000,
        intent: RetrievalExecutionIntent.toolCall,
      );
      return ToolOutcome.success(
        jsonEncode({
          'count': result.hits.length,
          'retrievalPath': result.scoringPath.name,
          'vectorFallbackReason': result.vectorFallbackReason.name,
          'memories': [
            for (final hit in result.hits)
              {
                'id': hit.entry.id,
                'scopeType': hit.entry.scopeType.name,
                if (hit.entry.ownerId != null) 'ownerId': hit.entry.ownerId,
                'category': hit.entry.category.name,
                'revision': hit.entry.revision,
                'pinned': hit.entry.pinned,
                'locked': hit.entry.locked,
                if (hit.entry.topic.isNotEmpty) 'topic': hit.entry.topic,
                if (hit.entry.sourceMessageId != null)
                  'sourceMessageId': hit.entry.sourceMessageId,
                if (hit.entry.sourceRunId != null)
                  'sourceRunId': hit.entry.sourceRunId,
                'content': hit.entry.content,
              },
          ],
        }),
      );
    }

    if (!livePolicy.canWriteMemoryByTool) {
      return const ToolOutcome.failure('当前策略不允许写入长期记忆');
    }

    final rawScope = arguments['scope'] as String;
    final scopeType = switch (rawScope) {
      'global' => MemoryScopeType.global,
      'project' => MemoryScopeType.project,
      _ => MemoryScopeType.assistant,
    };
    final ownerId = switch (scopeType) {
      MemoryScopeType.global => null,
      MemoryScopeType.assistant => assistantId,
      MemoryScopeType.project => projectId,
    };
    if (!_scopeAllowedForWrite(
      livePolicy.memoryWriteScope,
      scopeType,
      ownerId,
      assistantId: assistantId,
      projectId: projectId,
    )) {
      final msg = switch (scopeType) {
        MemoryScopeType.global => '未启用全局记忆写入',
        MemoryScopeType.project =>
          projectId == null ? '当前会话未绑定项目，无法写入项目记忆' : '未启用项目记忆写入',
        MemoryScopeType.assistant => '未启用当前助手记忆写入',
      };
      return ToolOutcome.failure(msg);
    }

    final content = (arguments['content'] as String).trim();
    final category = arguments['category'] is String
        ? MemoryCategory.fromName(arguments['category'] as String)
        : (scopeType == MemoryScopeType.project
              ? MemoryCategory.project
              : MemoryCategory.fact);
    final topic = arguments['topic'] is String
        ? (arguments['topic'] as String).trim()
        : null;
    final pinned = arguments['pinned'] as bool? ?? false;
    final rawExpires = arguments['expiresAt'] as String?;
    final clearExpires = rawExpires != null && rawExpires.isEmpty;
    final expiresAt = rawExpires != null && rawExpires.isNotEmpty
        ? DateTime.tryParse(rawExpires)
        : null;
    final mode = arguments['mode'] as String? ?? 'add';
    final force = arguments['force'] as bool? ?? false;
    final requestedClearSuppression =
        arguments['reRemember'] == true ||
        arguments['clearSuppression'] == true;
    final allowClearSuppression =
        requestedClearSuppression &&
        await _auth.hasExplicitReRememberIntent(
          sourceMessageId,
          overrideUserText: currentUserMessageText,
        );
    final approvedAt = _isExplicitlyApprovedByUser(context)
        ? DateTime.now()
        : null;
    final sourceRef = MemorySourceRef(
      conversationId: context.conversationId,
      messageId: sourceMessageId,
      runId: context.runId,
      recordedAt: DateTime.now(),
    );

    if (mode == 'replace' || mode == 'merge') {
      final targetId = (arguments['targetId'] as String).trim();
      final expectedRevision = arguments['expectedRevision'] as int;
      final secondaryIds = {
        for (final item in arguments['mergeIds'] as List? ?? const [])
          if (item is String &&
              item.trim().isNotEmpty &&
              item.trim() != targetId)
            item.trim(),
      }.toList();
      final doMerge = mode == 'merge' && secondaryIds.isNotEmpty;
      final mergeRevs = <String, int>{};
      if (doMerge) {
        final rawRevMap = arguments['expectedMergeRevisions'];
        if (rawRevMap is! Map) {
          return const ToolOutcome.failure(
            '合并记忆时必须提供所有待合并条目的 expectedMergeRevisions',
          );
        }
        for (final otherId in secondaryIds) {
          final rev = rawRevMap[otherId];
          if (rev is! int || rev < 1) {
            return ToolOutcome.failure(
              '缺少待合并记忆 $otherId 的有效预期版本号 expectedMergeRevisions',
            );
          }
          mergeRevs[otherId] = rev;
        }
      }
      try {
        // mode=merge 且未提供次级 mergeIds 时走单条替换，避免产生空 mergeIds 假合并日志。
        final updated = doMerge
            ? await repository.merge(
                targetId: targetId,
                mergeIds: secondaryIds,
                mergedContent: content,
                expectedTargetRevision: expectedRevision,
                expectedMergeRevisions: mergeRevs,
                category: category,
                pinned: arguments.containsKey('pinned') ? pinned : null,
                topic: topic,
                expiresAt: expiresAt,
                clearExpiresAt: clearExpires,
                extraSources: [sourceRef],
                sourceType: MemorySourceType.modelExplicitTool,
                confirmedAt: approvedAt,
                clearConfirmedAt: approvedAt == null,
                expectedScopeType: scopeType,
                expectedOwnerId: ownerId,
                checkSuppression: true,
                clearMatchingSuppression: allowClearSuppression,
                actor: 'mainModel',
              )
            : await repository.replace(
                targetId,
                content: content,
                expectedRevision: expectedRevision,
                category: category,
                pinned: arguments.containsKey('pinned') ? pinned : null,
                topic: topic,
                expiresAt: expiresAt,
                clearExpiresAt: clearExpires,
                appendSources: [sourceRef],
                sourceType: MemorySourceType.modelExplicitTool,
                confirmedAt: approvedAt,
                clearConfirmedAt: approvedAt == null,
                expectedScopeType: scopeType,
                expectedOwnerId: ownerId,
                checkSuppression: true,
                clearMatchingSuppression: allowClearSuppression,
                actor: 'mainModel',
              );
        final effectiveAction = doMerge ? 'merge' : 'replace';
        if (doMerge) {
          for (final otherId in secondaryIds) {
            _cancelEntryEmbeddingSafe(embeddingService, otherId);
          }
        }
        if (updated.enabled) {
          _enqueueEntryEmbeddingSafe(embeddingService, updated);
        } else {
          _cancelEntryEmbeddingSafe(embeddingService, updated.id);
        }
        onMutated?.call(
          MemoryMutationEvent(
            action: doMerge
                ? MemoryMutationAction.merge
                : MemoryMutationAction.replace,
            memoryId: updated.id,
            mergedIds: doMerge ? secondaryIds : const [],
            newRevision: updated.revision,
          ),
        );
        return ToolOutcome.success(
          jsonEncode({
            'action': effectiveAction,
            'id': updated.id,
            'revision': updated.revision,
            'scope': updated.scopeType.name,
            if (updated.ownerId != null) 'ownerId': updated.ownerId,
            'category': updated.category.name,
            'pinned': updated.pinned,
            'locked': updated.locked,
            if (updated.topic.isNotEmpty) 'topic': updated.topic,
            if (doMerge) 'mergedIds': secondaryIds,
            if (updated.expiresAt != null)
              'expiresAt': updated.expiresAt!.toIso8601String(),
            'content': updated.content,
            'message':
                '已${doMerge ? '合并' : '替换'}${_scopeName(updated.scopeType)}记忆 ${updated.id}（v${updated.revision}）',
          }),
        );
      } on Failure catch (e) {
        return _memoryWriteFailureOutcome(
          e,
          requestedClearSuppression: requestedClearSuppression,
          allowClearSuppression: allowClearSuppression,
        );
      }
    }

    if (!force) {
      final conflicts = await repository.findConflicts(
        content: content,
        scopeType: scopeType,
        ownerId: ownerId,
        threshold: 0.72,
      );
      if (conflicts.isNotEmpty) {
        final canReadScope = _scopeAllowedForRead(
          livePolicy.memoryReadScope,
          scopeType,
          ownerId,
          assistantId: assistantId,
          projectId: projectId,
        );
        final top = conflicts.first;
        if (top.isExactDuplicate) {
          return ToolOutcome.success(
            jsonEncode({
              'action': 'duplicate',
              'id': top.entry.id,
              'revision': top.entry.revision,
              'scope': top.entry.scopeType.name,
              if (top.entry.ownerId != null) 'ownerId': top.entry.ownerId,
              'category': top.entry.category.name,
              if (canReadScope) 'content': top.entry.content,
              'message':
                  '已有相同长期记忆 ${top.entry.id}（v${top.entry.revision}），未重复创建',
            }),
          );
        }
        return ToolOutcome.failure(
          jsonEncode({
            'action': 'conflict',
            'scope': scopeType.name,
            'ownerId': ?ownerId,
            'message': '检测到同作用域内已有高度相似的记忆条目，可使用 update_memory 或 mode=replace/merge 更新，或传 force=true 另建条目',
            'conflicts': [
              for (final match in conflicts.take(3))
                {
                  'id': match.entry.id,
                  'revision': match.entry.revision,
                  'scope': match.entry.scopeType.name,
                  if (match.entry.ownerId != null)
                    'ownerId': match.entry.ownerId,
                  'category': match.entry.category.name,
                  'similarity': double.parse(
                    match.similarity.toStringAsFixed(2),
                  ),
                  if (canReadScope) 'content': match.entry.content,
                },
            ],
          }),
          errorCode: 'memoryConflict',
        );
      }
    }

    try {
      final entry = await repository.add(
        content: content,
        assistantId: scopeType == MemoryScopeType.assistant ? ownerId : null,
        scopeType: scopeType,
        ownerId: ownerId,
        category: category,
        topic: topic ?? '',
        sourceType: MemorySourceType.modelExplicitTool,
        sourceConversationId: context.conversationId,
        sourceRunId: context.runId,
        sourceMessageId: sourceMessageId,
        sources: [sourceRef],
        pinned: pinned,
        expiresAt: expiresAt,
        confirmedAt: approvedAt,
        checkSuppression: true,
        clearMatchingSuppression: allowClearSuppression,
        actor: 'mainModel',
      );
      if (entry.enabled) {
        _enqueueEntryEmbeddingSafe(embeddingService, entry);
      }
      onMutated?.call(
        MemoryMutationEvent(
          action: MemoryMutationAction.create,
          memoryId: entry.id,
          newRevision: entry.revision,
        ),
      );
      return ToolOutcome.success(
        jsonEncode({
          'action': 'create',
          'id': entry.id,
          'revision': entry.revision,
          'scope': entry.scopeType.name,
          if (entry.ownerId != null) 'ownerId': entry.ownerId,
          'category': entry.category.name,
          'pinned': entry.pinned,
          'locked': entry.locked,
          if (entry.topic.isNotEmpty) 'topic': entry.topic,
          if (entry.expiresAt != null)
            'expiresAt': entry.expiresAt!.toIso8601String(),
          'content': entry.content,
          'message':
              '已保存${_scopeName(entry.scopeType)}记忆 ${entry.id}（v${entry.revision}）',
        }),
      );
    } on Failure catch (e) {
      return _memoryWriteFailureOutcome(
        e,
        requestedClearSuppression: requestedClearSuppression,
        allowClearSuppression: allowClearSuppression,
      );
    }
  }
}

/// 修改、停用/启用、置顶或合并既有长期记忆的工具（`update_memory`）。
class UpdateMemoryTool extends Tool {
  const UpdateMemoryTool({
    required this.repository,
    required this.auth,
    required this.sourceMessageId,
    this.currentUserMessageText,
    this.embeddingService,
    this.onMutated,
  });

  static const toolName = 'update_memory';

  final MemoryRepository repository;
  final MemoryToolAuth auth;
  final String sourceMessageId;
  final String? currentUserMessageText;
  final MemoryEmbeddingService? embeddingService;
  final void Function(MemoryMutationEvent event)? onMutated;

  Future<ToolPolicy> currentPolicy() => auth.currentPolicy(isWrite: true);

  @override
  String get name => toolName;

  @override
  String get description =>
      '修改既有长期记忆的内容、分类、启用状态、置顶、有效期，或将多条同作用域记忆合并为一条。需提供条目 id 与当前版本号 expectedRevision；合并其他条目时需在 expectedMergeRevisions 中提供每个待合并条目的当前版本号。';

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'id': {'type': 'string', 'minLength': 1},
      'expectedRevision': {'type': 'integer', 'minimum': 1},
      'content': {'type': 'string', 'minLength': 1, 'maxLength': 2000},
      'category': {'type': 'string', 'enum': _memoryCategoryValues},
      'topic': {'type': 'string', 'maxLength': 80},
      'enabled': {'type': 'boolean'},
      'pinned': {'type': 'boolean'},
      'expiresAt': {'type': 'string'},
      'clearExpiresAt': {'type': 'boolean'},
      'mergeIds': {
        'type': 'array',
        'items': {'type': 'string'},
        'maxItems': 10,
      },
      'expectedMergeRevisions': {
        'type': 'object',
        'additionalProperties': {'type': 'integer', 'minimum': 1},
      },
      'reRemember': {'type': 'boolean'},
      'clearSuppression': {'type': 'boolean'},
    },
    'required': ['id', 'expectedRevision'],
    'additionalProperties': false,
  };

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy {
    final policy = auth.effectivePolicy;
    if (policy == null) return ToolPolicy.ask;
    if (!policy.canWriteMemoryByTool) return ToolPolicy.deny;
    return policy.mainSessionWriteApproval;
  }

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final id = arguments['id'] ?? '';
    if (arguments['mergeIds'] is List &&
        (arguments['mergeIds'] as List).isNotEmpty) {
      return '合并记忆 $id';
    }
    if (arguments['enabled'] == false) return '停用记忆 $id';
    if (arguments['enabled'] == true) return '启用记忆 $id';
    final rawExpires = arguments['expiresAt'];
    if (arguments['clearExpiresAt'] == true ||
        (rawExpires is String && rawExpires.trim().isEmpty)) {
      return '取消记忆 $id 有效期';
    }
    if (rawExpires is String &&
        rawExpires.trim().isNotEmpty &&
        arguments['content'] == null) {
      return '调整记忆 $id 有效期';
    }
    if (arguments['content'] case final String content
        when content.isNotEmpty) {
      return '更新记忆 $id';
    }
    return '修改记忆 $id';
  }

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    if (arguments['id'] is! String ||
        (arguments['id'] as String).trim().isEmpty) {
      return '缺少记忆 id';
    }
    if (arguments['expectedRevision'] is! int ||
        (arguments['expectedRevision'] as int) < 1) {
      return '缺少有效的 expectedRevision';
    }
    final hasChange =
        arguments.containsKey('content') ||
        arguments.containsKey('category') ||
        arguments.containsKey('topic') ||
        arguments.containsKey('enabled') ||
        arguments.containsKey('pinned') ||
        arguments.containsKey('expiresAt') ||
        arguments.containsKey('clearExpiresAt') ||
        (arguments['mergeIds'] is List &&
            (arguments['mergeIds'] as List).isNotEmpty);
    if (!hasChange) return '至少需要指定一项变更字段';
    if (arguments['content'] case final String content) {
      if (content.trim().isEmpty || content.length > 2000) {
        return '记忆内容需为 1–2000 字';
      }
    }
    if (arguments['category'] != null &&
        !_memoryCategoryValues.contains(arguments['category'])) {
      return '记忆分类无效';
    }
    if (arguments['topic'] case final String topic when topic.length > 80) {
      return 'topic 最多 80 字';
    }
    if (arguments['expiresAt'] case final String raw when raw.isNotEmpty) {
      if (DateTime.tryParse(raw) == null) return 'expiresAt 时间格式无效';
    }
    if (arguments['mergeIds'] != null && arguments['mergeIds'] is! List) {
      return 'mergeIds 须为记忆 ID 数组';
    }
    final targetId = (arguments['id'] as String).trim();
    final rawMergeIds = arguments['mergeIds'] as List?;
    final secondaryIds = <String>{};
    if (rawMergeIds != null) {
      for (final item in rawMergeIds) {
        if (item is! String || item.trim().isEmpty) {
          return 'mergeIds 中每项须为非空记忆 ID';
        }
        final trimmed = item.trim();
        if (trimmed != targetId) secondaryIds.add(trimmed);
      }
    }
    if (secondaryIds.isNotEmpty) {
      if (arguments['content'] is! String ||
          (arguments['content'] as String).trim().isEmpty) {
        return '合并记忆时必须提供合并后的 content';
      }
      final rawRevMap = arguments['expectedMergeRevisions'];
      if (rawRevMap is! Map) {
        return '合并记忆时必须提供所有待合并条目的 expectedMergeRevisions';
      }
      for (final otherId in secondaryIds) {
        final rev = rawRevMap[otherId];
        if (rev is! int || rev < 1) {
          return '缺少待合并记忆 $otherId 的有效预期版本号 expectedMergeRevisions';
        }
      }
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
    final livePolicy = await auth.resolveLivePolicy();
    cancellation.throwIfCancelled();
    if (livePolicy.isTemporarySession ||
        !livePolicy.personalizationEnabled ||
        !livePolicy.canWriteMemoryByTool) {
      return const ToolOutcome.failure('当前策略不允许修改长期记忆');
    }

    final id = (arguments['id'] as String).trim();
    final existing = await repository.getById(id);
    if (existing == null) {
      return const ToolOutcome.failure('目标记忆不存在或已删除');
    }
    if (!_scopeAllowedForWrite(
      livePolicy.memoryWriteScope,
      existing.scopeType,
      existing.ownerId,
      assistantId: auth.assistantId,
      projectId: auth.projectId,
    )) {
      return const ToolOutcome.failure('目标记忆不在当前允许写入的作用域内');
    }
    final rawExpectedRevision = arguments['expectedRevision'];
    if (rawExpectedRevision is! int || rawExpectedRevision < 1) {
      return const ToolOutcome.failure('更新记忆需要提供有效的 expectedRevision');
    }
    final expectedRevision = rawExpectedRevision;

    final sourceRef = MemorySourceRef(
      conversationId: context.conversationId,
      messageId: sourceMessageId,
      runId: context.runId,
      recordedAt: DateTime.now(),
    );
    final category = arguments['category'] is String
        ? MemoryCategory.fromName(arguments['category'] as String)
        : null;
    final topic = arguments['topic'] is String
        ? (arguments['topic'] as String).trim()
        : null;
    final mergeIds = {
      for (final item in arguments['mergeIds'] as List? ?? const [])
        if (item is String && item.trim().isNotEmpty && item.trim() != id)
          item.trim(),
    }.toList();
    final requestedClearSuppression =
        arguments['reRemember'] == true ||
        arguments['clearSuppression'] == true;
    final allowClearSuppression =
        requestedClearSuppression &&
        await auth.hasExplicitReRememberIntent(
          sourceMessageId,
          overrideUserText: currentUserMessageText,
        );
    final approvedAt = _isExplicitlyApprovedByUser(context)
        ? DateTime.now()
        : null;

    try {
      final rawExpires = arguments['expiresAt'] as String?;
      final clearExpires =
          arguments['clearExpiresAt'] == true ||
          (rawExpires != null && rawExpires.isEmpty);
      final parsedExpires = rawExpires != null && rawExpires.isNotEmpty
          ? DateTime.tryParse(rawExpires)
          : null;
      final MemoryEntry updated;
      if (mergeIds.isNotEmpty) {
        final rawRevMap = arguments['expectedMergeRevisions'];
        if (rawRevMap is! Map) {
          return const ToolOutcome.failure(
            '合并记忆时必须提供所有待合并条目的 expectedMergeRevisions',
          );
        }
        final mergeRevs = <String, int>{};
        for (final otherId in mergeIds) {
          final rev = rawRevMap[otherId];
          if (rev is! int || rev < 1) {
            return ToolOutcome.failure(
              '缺少待合并记忆 $otherId 的有效预期版本号 expectedMergeRevisions',
            );
          }
          mergeRevs[otherId] = rev;
        }
        updated = await repository.merge(
          targetId: id,
          mergeIds: mergeIds,
          mergedContent: arguments['content'] as String,
          expectedTargetRevision: expectedRevision,
          expectedMergeRevisions: mergeRevs,
          category: category,
          enabled: arguments['enabled'] as bool?,
          pinned: arguments['pinned'] as bool?,
          topic: topic,
          expiresAt: parsedExpires,
          clearExpiresAt: clearExpires,
          extraSources: [sourceRef],
          sourceType: MemorySourceType.modelExplicitTool,
          confirmedAt: approvedAt,
          clearConfirmedAt: approvedAt == null,
          expectedScopeType: existing.scopeType,
          expectedOwnerId: existing.ownerId,
          checkSuppression: true,
          clearMatchingSuppression: allowClearSuppression,
          actor: 'mainModel',
        );
      } else {
        final hasContentArg = arguments['content'] != null;
        updated = await repository.update(
          id,
          content: arguments['content'] as String?,
          enabled: arguments['enabled'] as bool?,
          category: category,
          pinned: arguments['pinned'] as bool?,
          topic: topic,
          expiresAt: parsedExpires,
          clearExpiresAt: clearExpires,
          appendSources: [sourceRef],
          sourceType: hasContentArg ? MemorySourceType.modelExplicitTool : null,
          confirmedAt: hasContentArg ? approvedAt : null,
          clearConfirmedAt: hasContentArg && approvedAt == null,
          expectedRevision: expectedRevision,
          expectedScopeType: existing.scopeType,
          expectedOwnerId: existing.ownerId,
          checkSuppression: true,
          clearMatchingSuppression: allowClearSuppression,
          actor: 'mainModel',
        );
      }
      for (final otherId in mergeIds) {
        _cancelEntryEmbeddingSafe(embeddingService, otherId);
      }
      if (updated.enabled) {
        _enqueueEntryEmbeddingSafe(embeddingService, updated);
      } else {
        _cancelEntryEmbeddingSafe(embeddingService, updated.id);
      }
      final canReadTarget = _scopeAllowedForRead(
        livePolicy.memoryReadScope,
        updated.scopeType,
        updated.ownerId,
        assistantId: auth.assistantId,
        projectId: auth.projectId,
      );
      final includeContent = canReadTarget || arguments['content'] != null;
      onMutated?.call(
        MemoryMutationEvent(
          action: mergeIds.isNotEmpty
              ? MemoryMutationAction.merge
              : MemoryMutationAction.update,
          memoryId: updated.id,
          mergedIds: mergeIds,
          newRevision: updated.revision,
        ),
      );
      return ToolOutcome.success(
        jsonEncode({
          'action': mergeIds.isNotEmpty ? 'merge' : 'update',
          'id': updated.id,
          'revision': updated.revision,
          'scope': updated.scopeType.name,
          if (updated.ownerId != null) 'ownerId': updated.ownerId,
          'category': updated.category.name,
          'enabled': updated.enabled,
          'pinned': updated.pinned,
          'locked': updated.locked,
          if (updated.topic.isNotEmpty) 'topic': updated.topic,
          if (mergeIds.isNotEmpty) 'mergedIds': mergeIds,
          if (updated.expiresAt != null)
            'expiresAt': updated.expiresAt!.toIso8601String(),
          if (includeContent) 'content': updated.content,
          'message':
              '已更新${_scopeName(updated.scopeType)}记忆 ${updated.id}（v${updated.revision}）',
        }),
      );
    } on Failure catch (e) {
      return _memoryWriteFailureOutcome(
        e,
        requestedClearSuppression: requestedClearSuppression,
        allowClearSuppression: allowClearSuppression,
      );
    }
  }
}

/// 删除指定长期记忆的工具（`delete_memory`），支持附带最小化遗忘抑制记录。
class DeleteMemoryTool extends Tool {
  const DeleteMemoryTool({
    required this.repository,
    required this.auth,
    this.embeddingService,
    this.onMutated,
  });

  static const toolName = 'delete_memory';

  final MemoryRepository repository;
  final MemoryToolAuth auth;
  final MemoryEmbeddingService? embeddingService;
  final void Function(MemoryMutationEvent event)? onMutated;

  Future<ToolPolicy> currentPolicy() => auth.currentPolicy(isWrite: true);

  @override
  String get name => toolName;

  @override
  String get description => '删除指定的长期记忆条目；同步失效关联摘要与索引，可选记录遗忘抑制以防止自动整理从旧聊天重新提取。';

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'id': {'type': 'string', 'minLength': 1},
      'expectedRevision': {'type': 'integer', 'minimum': 1},
      'suppress': {'type': 'boolean'},
      'suppressionTopic': {'type': 'string', 'maxLength': 80},
    },
    'required': ['id'],
    'additionalProperties': false,
  };

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy {
    final policy = auth.effectivePolicy;
    if (policy == null) return ToolPolicy.ask;
    if (!policy.canWriteMemoryByTool) return ToolPolicy.deny;
    return policy.mainSessionWriteApproval;
  }

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final id = arguments['id'] ?? '';
    final suppress = arguments['suppress'] == true;
    return suppress ? '删除记忆 $id 并记录遗忘抑制' : '删除记忆 $id';
  }

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    if (arguments['id'] is! String ||
        (arguments['id'] as String).trim().isEmpty) {
      return '缺少记忆 id';
    }
    if (arguments['expectedRevision'] != null &&
        (arguments['expectedRevision'] is! int ||
            (arguments['expectedRevision'] as int) < 1)) {
      return 'expectedRevision 须为正整数';
    }
    if (arguments['suppressionTopic'] case final String topic
        when topic.length > 80) {
      return 'suppressionTopic 最多 80 字';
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
    final livePolicy = await auth.resolveLivePolicy();
    cancellation.throwIfCancelled();
    if (livePolicy.isTemporarySession ||
        !livePolicy.personalizationEnabled ||
        !livePolicy.canWriteMemoryByTool) {
      return const ToolOutcome.failure('当前策略不允许删除长期记忆');
    }

    final id = (arguments['id'] as String).trim();
    final existing = await repository.getById(id);
    if (existing == null) {
      return const ToolOutcome.failure('目标记忆不存在或已删除');
    }
    if (!_scopeAllowedForWrite(
      livePolicy.memoryWriteScope,
      existing.scopeType,
      existing.ownerId,
      assistantId: auth.assistantId,
      projectId: auth.projectId,
    )) {
      return const ToolOutcome.failure('目标记忆不在当前允许操作的作用域内');
    }

    final suppress = arguments['suppress'] == true;
    try {
      await repository.delete(
        id,
        expectedRevision: arguments['expectedRevision'] as int?,
        expectedScopeType: existing.scopeType,
        expectedOwnerId: existing.ownerId,
        suppress: suppress,
        suppressionTopic: arguments['suppressionTopic'] as String?,
        actor: 'mainModel',
      );
      if (suppress) {
        _invalidateEmbeddingCacheSafe(embeddingService);
      } else {
        _cancelEntryEmbeddingSafe(embeddingService, id);
      }
      onMutated?.call(
        MemoryMutationEvent(action: MemoryMutationAction.delete, memoryId: id),
      );
      return ToolOutcome.success(
        jsonEncode({
          'action': 'delete',
          'id': id,
          'scope': existing.scopeType.name,
          if (existing.ownerId != null) 'ownerId': existing.ownerId,
          'suppressed': suppress,
          'message': suppress
              ? '已删除${_scopeName(existing.scopeType)}记忆 $id，并记录遗忘抑制'
              : '已删除${_scopeName(existing.scopeType)}记忆 $id',
        }),
      );
    } on Failure catch (e) {
      return ToolOutcome.failure(e.userMessage);
    }
  }
}

ToolOutcome _memoryWriteFailureOutcome(
  Failure failure, {
  required bool requestedClearSuppression,
  required bool allowClearSuppression,
}) {
  final msg = failure.userMessage;
  if (msg.contains('不再记住')) {
    final detail = requestedClearSuppression && !allowClearSuppression
        ? '该内容已被设为不再记住，仅当用户在当前消息中明确要求重新记住时才可解除抑制'
        : msg;
    return ToolOutcome.failure(detail, errorCode: 'memorySuppressed');
  }
  return ToolOutcome.failure(msg);
}

void _enqueueEntryEmbeddingSafe(
  MemoryEmbeddingService? service,
  MemoryEntry entry,
) {
  if (service == null) return;
  try {
    service.enqueueEntry(entry, isHistoricalBackfill: false);
  } on Object catch (error) {
    AppLogger.warning('记忆写入后触发异步向量化失败 (${error.runtimeType})');
  }
}

void _cancelEntryEmbeddingSafe(MemoryEmbeddingService? service, String id) {
  if (service == null) return;
  try {
    service.cancelEntry(id);
  } on Object catch (error) {
    AppLogger.warning('取消记忆异步向量任务失败 (${error.runtimeType})');
  }
}

void _invalidateEmbeddingCacheSafe(MemoryEmbeddingService? service) {
  if (service == null) return;
  try {
    service.invalidateCacheAndCancelPending(reason: 'memory_suppressed');
  } on Object catch (error) {
    AppLogger.warning('遗忘记忆后失效向量缓存失败 (${error.runtimeType})');
  }
}
