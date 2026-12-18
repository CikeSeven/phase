import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../core/utils/id.dart';
import '../../core/utils/logger.dart';
import '../datasources/local/app_database.dart';
import '../datasources/local/attachment_storage.dart';
import '../datasources/local/conversation_search_fts.dart';
import '../models/attachment.dart';
import '../models/chat_message.dart';
import '../models/conversation.dart';
import '../models/conversation_branch.dart';
import '../models/conversation_mode.dart';
import '../models/conversation_search_result.dart';
import '../models/command_task.dart';
import '../models/memory_consolidation.dart';
import '../models/model_request_record.dart';
import '../models/permission_mode.dart';
import '../models/personalization.dart';
import '../models/message_part.dart';
import '../models/model_selection.dart';
import '../models/tool_call_record.dart';
import '../models/agent_run.dart';
import '../models/workspace.dart';
import '../models/writing_block.dart';
import '../../features/chat/branch_lineage.dart';
import 'composer_draft_repository.dart';
import 'conversation_search_queries.dart';
import 'generated_ui_repository.dart';
import 'memory_consolidation_repository.dart';
import 'row_mappers.dart';
import 'workspace_repository.dart';

part 'conversation_repository.g.dart';

/// 一个会话的当前分支视图：完整消息树 + 当前分支 + 分支末尾指针。
class ConversationThread {
  const ConversationThread({
    required this.conversation,
    required this.messages,
    required this.branch,
    this.currentMessageId,
  });

  final Conversation conversation;

  /// 会话内全部消息（含其他分支），按创建时间排序。
  final List<ChatMessage> messages;

  /// 沿 [currentMessageId] 的父链取出的当前分支，按时间正序。
  final List<ChatMessage> branch;

  final String? currentMessageId;

  /// 当前分支末尾的消息；空会话为 null。
  ChatMessage? get lastMessage => branch.isEmpty ? null : branch.last;

  /// 当前活跃分支的持久化标识（根分支为 `''`，分叉后新兄弟分支持有独立持久 UUID）。
  String get activeBranchId => BranchLineage.resolveActiveBranchId(branch);
}

/// 会话、消息与附件的读写；事务边界按 design 第五部分 §3.3。
class ConversationRepository {
  ConversationRepository(
    this._db, {
    required this.workspaces,
    this.attachments,
  });

  final WorkspaceRepository workspaces;

  final AppDatabase _db;

  /// 复制和删除会话时管理附件文件；纯数据测试可不注入。
  final AttachmentStorage? attachments;

  Future<T> _guardWorkspace<T>(String message, Future<T> Function() action) =>
      _guard(message, () async {
        final release = workspaces.retainEnvironment();
        try {
          return await action();
        } finally {
          release();
        }
      });

  // --- 会话 ---

  Stream<List<Conversation>> watchConversations() => _watchConversations();

  /// 会话全文搜索（标题 + SQLite FTS5 消息正文 BM25 检索，按会话聚合）。
  Future<List<ConversationSearchHit>> searchConversations(
    String query, {
    String? projectId,
    bool standaloneOnly = false,
    int limit = 40,
  }) => _guard(
    '搜索会话失败',
    () => executeConversationSearch(
      _db,
      query,
      projectId: projectId,
      standaloneOnly: standaloneOnly,
      limit: limit,
    ),
  );

  Stream<List<Conversation>> _watchConversations([
    Expression<bool> Function(Conversations table)? filter,
  ]) async* {
    try {
      final query = _db.select(_db.conversations);
      if (filter != null) query.where(filter);
      query.orderBy([
        (t) => OrderingTerm.desc(t.pinned),
        (t) => OrderingTerm.desc(t.updatedAt),
      ]);
      yield* query.watch().map(
        (rows) => rows.map(conversationFromRow).toList(),
      );
    } on Failure {
      rethrow;
    } on Exception catch (error) {
      throw StorageFailure('读取会话列表失败，请重试', cause: error);
    }
  }

  /// 会话内容；会话不存在时为 null，供界面区分"空会话"与"已删除"。
  ///
  /// 按消息行内容增量复用已解码的 [ChatMessage]，流式落库或新增单条消息时
  /// 不重复执行全历史 JSON 解码，同时保留未变动消息的对象身份。
  Stream<ConversationThread?> watchThread(String conversationId) async* {
    ConversationRow? lastConversationRow;
    Conversation? lastConversation;
    final messageCache = <String, _CachedThreadMessage>{};

    try {
      yield* _threadQuery(conversationId).watch().map((rows) {
        if (rows.isEmpty) {
          lastConversationRow = null;
          lastConversation = null;
          messageCache.clear();
          return null;
        }
        final convRow = rows.first.readTable(_db.conversations);
        final conversation =
            lastConversation != null && lastConversationRow == convRow
            ? lastConversation!
            : (lastConversation = conversationFromRow(convRow));
        lastConversationRow = convRow;

        final liveIds = <String>{};
        final messages = <ChatMessage>[];
        for (final row in rows) {
          final msgRow = row.readTableOrNull(_db.messages);
          if (msgRow == null) continue;
          liveIds.add(msgRow.id);
          final requestId = row.read(_db.modelRequests.id);
          final usageJson = row.read(_db.modelRequests.usageJson);
          final cached = messageCache[msgRow.id];
          if (cached != null &&
              cached.row == msgRow &&
              cached.requestId == requestId &&
              cached.usageJson == usageJson) {
            messages.add(cached.message);
            continue;
          }
          final decoded = messageFromRowWithUsage(
            msgRow,
            requestId: requestId,
            usageJson: usageJson,
          );
          messageCache[msgRow.id] = _CachedThreadMessage(
            row: msgRow,
            requestId: requestId,
            usageJson: usageJson,
            message: decoded,
          );
          messages.add(decoded);
        }
        if (messageCache.length > liveIds.length) {
          messageCache.removeWhere((id, _) => !liveIds.contains(id));
        }
        return _buildThread(convRow, messages, conversation: conversation);
      });
    } on Failure {
      rethrow;
    } on Exception catch (error) {
      throw StorageFailure('读取会话失败', cause: error);
    }
  }

  /// 发送前读取最新分支，不依赖界面订阅是否已收到更新。
  Future<ConversationThread?> getThread(String conversationId) {
    return _guard('读取会话失败', () async {
      return _threadFromRows(await _threadQuery(conversationId).get());
    });
  }

  Future<Conversation> createConversation({
    String title = '新会话',
    PermissionSelection permissions = const PermissionSelection(),
    ConversationMode conversationMode = ConversationMode.agent,
    String? assistantId,
    ModelSelection? modelSelectionOverride,
    bool isTemporary = false,
    SessionContextPolicy sessionContextPolicy = const SessionContextPolicy(),
  }) => _createConversation(
    title: title,
    permissions: permissions,
    conversationMode: conversationMode,
    assistantId: assistantId,
    modelSelectionOverride: modelSelectionOverride,
    isTemporary: isTemporary,
    sessionContextPolicy: sessionContextPolicy,
  );

  Future<Conversation> _createConversation({
    String title = '新会话',
    PermissionSelection permissions = const PermissionSelection(),
    ConversationMode? conversationMode,
    String? assistantId,
    String? projectId,
    ModelSelection? modelSelectionOverride,
    bool isTemporary = false,
    SessionContextPolicy sessionContextPolicy = const SessionContextPolicy(),
  }) async {
    return _guardWorkspace('创建会话失败', () async {
      final now = DateTime.now();
      final sessionId = generateId();
      final workspace = projectId == null
          ? await workspaces.create('会话工作区', id: sessionId)
          : await _projectWorkspace(projectId);
      final resolvedMode = conversationMode ?? ConversationMode.agent;
      final conversation = Conversation(
        id: sessionId,
        title: title,
        permissions: permissions,
        conversationMode: resolvedMode,
        workspaceId: workspace.id,
        projectId: projectId,
        assistantId: assistantId,
        modelSelectionOverride: modelSelectionOverride,
        isTemporary: isTemporary,
        sessionContextPolicy: sessionContextPolicy,
        createdAt: now,
        updatedAt: now,
      );
      try {
        await _db
            .into(_db.conversations)
            .insert(conversationCompanion(conversation));
      } catch (_) {
        if (projectId == null) await workspaces.delete(workspace.id);
        rethrow;
      }
      return conversation;
    });
  }

  Future<Workspace> _projectWorkspace(String projectId) async {
    final project = await (_db.select(
      _db.projects,
    )..where((t) => t.id.equals(projectId))).getSingleOrNull();
    if (project == null) throw const OperationFailure('项目已不存在');
    final workspace = await workspaces.get(project.workspaceId);
    if (workspace == null ||
        workspace.deleting ||
        workspace.kind != WorkspaceKind.project) {
      throw const OperationFailure('项目工作区不可用，请重试');
    }
    return workspace;
  }

  /// 临时会话/源自临时消息的默认中性标题（避免将临时正文泄露到跨会话可见标题）。
  static const String neutralTemporaryConversationTitle = '新对话';

  Future<void> updateConversation(Conversation conversation) {
    return _guard('更新会话失败', () async {
      await _db.transaction(() async {
        await (_db.update(
          _db.conversations,
        )..where((t) => t.id.equals(conversation.id))).write(
          conversationCompanion(
            conversation.copyWith(updatedAt: DateTime.now()),
          ).copyWith(digestSourceVersion: const Value.absent()),
        );
        await _bumpDigestSourceVersionTx(conversation.id);
      });
    });
  }

  Future<void> setPermissionMode(String id, PermissionMode mode) =>
      _guard('保存权限模式失败', () async {
        final changed =
            await (_db.update(_db.conversations)..where((t) => t.id.equals(id)))
                .write(ConversationsCompanion(permissionMode: Value(mode)));
        if (changed == 0) throw const OperationFailure('会话已不存在');
      });

  Future<void> setConversationMode(String id, ConversationMode mode) =>
      _guard('保存对话模式失败', () async {
        final changed =
            await (_db.update(_db.conversations)..where((t) => t.id.equals(id)))
                .write(ConversationsCompanion(conversationMode: Value(mode)));
        if (changed == 0) throw const OperationFailure('会话已不存在');
      });

  Future<void> setTemporary(String id, {required bool isTemporary}) => _guard(
    '更新临时会话状态失败',
    () async {
      await _db.transaction(() async {
        final convRow = await (_db.select(
          _db.conversations,
        )..where((t) => t.id.equals(id))).getSingleOrNull();
        if (convRow == null) throw const OperationFailure('会话已不存在');

        if (isTemporary) {
          await (_db.update(
            _db.conversations,
          )..where((t) => t.id.equals(id))).write(
            ConversationsCompanion.custom(
              isTemporary: const Variable<bool>(true),
              digestSourceVersion:
                  _db.conversations.digestSourceVersion + const Constant(1),
            ),
          );
          await _invalidateConversationDigestTx(id);
          await _cancelPendingConsolidationJobsTx(id, '会话已切换为临时会话');
          await deleteConversationSearchFts(_db, id);
          // 将尚未消费的队列项与仍在生成的流式消息标为临时来源，切回普通模式后仍保持隔离。
          await (_db.update(
            _db.queuedChatMessages,
          )..where((t) => t.conversationId.equals(id))).write(
            const QueuedChatMessagesCompanion(wasTemporary: Value(true)),
          );
          await (_db.update(_db.messages)..where(
                (t) =>
                    t.conversationId.equals(id) &
                    t.status.equalsValue(MessageStatus.streaming),
              ))
              .write(const MessagesCompanion(wasTemporary: Value(true)));
          return;
        }

        final allRows =
            await (_db.select(_db.messages)
                  ..where((t) => t.conversationId.equals(id))
                  ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
                .get();
        final allMessages = [for (final row in allRows) messageFromRow(row)];
        final activeBranch = _resolveActiveBranch(
          allMessages,
          convRow.currentMessageId,
        );

        final firstBranchMessage = activeBranch.isEmpty
            ? null
            : activeBranch.first;
        final firstUserMessage = activeBranch
            .where((m) => m.role == ChatRole.user)
            .firstOrNull;
        final titleDerivedFromTemporary =
            (firstBranchMessage?.wasTemporary ?? false) ||
            (firstUserMessage?.wasTemporary ?? false) ||
            (allMessages.isNotEmpty &&
                allMessages.every((m) => m.wasTemporary)) ||
            allMessages.any(
              (m) =>
                  m.wasTemporary &&
                  m.text.trim().isNotEmpty &&
                  convRow.title == _rawTitleExcerptForMessage(m),
            );
        final shouldSanitizeTitle =
            titleDerivedFromTemporary &&
            convRow.title != neutralTemporaryConversationTitle &&
            convRow.title != '新会话';

        await (_db.update(
          _db.conversations,
        )..where((t) => t.id.equals(id))).write(
          ConversationsCompanion.custom(
            isTemporary: const Variable<bool>(false),
            title: shouldSanitizeTitle
                ? const Variable<String>(neutralTemporaryConversationTitle)
                : null,
            digestSourceVersion:
                _db.conversations.digestSourceVersion + const Constant(1),
          ),
        );
        await _invalidateConversationDigestTx(id);

        // 恢复普通模式时在当前活跃分支头部锚定整理检查点，并保留全部既有消息与队列的 wasTemporary 标记。
        if (activeBranch.isNotEmpty &&
            (convRow.isTemporary || activeBranch.any((m) => m.wasTemporary))) {
          final head = activeBranch.last;
          var latestAt = head.createdAt;
          for (final msg in activeBranch) {
            if (msg.createdAt.isAfter(latestAt)) latestAt = msg.createdAt;
          }
          await _db
              .into(_db.memoryConsolidationCheckpoints)
              .insertOnConflictUpdate(
                MemoryConsolidationCheckpointsCompanion(
                  conversationId: Value(id),
                  lastMessageId: Value(head.id),
                  lastMessageAt: Value(latestAt),
                  messageCount: Value(activeBranch.length),
                  versionHash: Value(
                    'temp-exit:$id:${head.id}:${activeBranch.length}',
                  ),
                  updatedAt: Value(DateTime.now()),
                ),
              );
        }

        // 仅对非临时已完成消息重建 FTS，保留所有 wasTemporary == true 消息的检索隔离。
        for (final msg in allMessages) {
          if (msg.wasTemporary || msg.status == MessageStatus.streaming) {
            continue;
          }
          await upsertMessageSearchFts(
            _db,
            messageId: msg.id,
            conversationId: id,
            role: msg.role,
            status: msg.status,
            parts: msg.parts,
            wasTemporary: false,
          );
        }
      });
    },
  );

  Future<void> setSessionContextPolicy(
    String id,
    SessionContextPolicy policy,
  ) => _guard('保存会话上下文策略失败', () async {
    await _db.transaction(() async {
      final changed =
          await (_db.update(
            _db.conversations,
          )..where((t) => t.id.equals(id))).write(
            ConversationsCompanion.custom(
              sessionContextPolicyJson: Variable<String>(
                policy.isDefault ? null : jsonEncode(policy.toJson()),
              ),
              digestSourceVersion:
                  _db.conversations.digestSourceVersion + const Constant(1),
            ),
          );
      if (changed == 0) throw const OperationFailure('会话已不存在');
      await _invalidateConversationDigestTx(id);
      if (policy.personalizationDisabled || policy.disableMemory) {
        await _cancelPendingConsolidationJobsTx(id, '会话已停用记忆与个性化');
      }
    });
  });

  Future<void> _invalidateConversationDigestTx(String conversationId) async {
    await (_db.delete(
      _db.conversationDigests,
    )..where((t) => t.conversationId.equals(conversationId))).go();
  }

  Future<int> _bumpDigestSourceVersionTx(
    String conversationId, {
    DateTime? updatedAt,
  }) async {
    final changed =
        await (_db.update(
          _db.conversations,
        )..where((t) => t.id.equals(conversationId))).write(
          ConversationsCompanion.custom(
            digestSourceVersion:
                _db.conversations.digestSourceVersion + const Constant(1),
            updatedAt: updatedAt == null ? null : Variable<DateTime>(updatedAt),
          ),
        );
    await _invalidateConversationDigestTx(conversationId);
    return changed;
  }

  /// 计算消息落库时的有效临时标记：取入队/调用方传入、会话当前临时态与同轮派生父消息的并集。
  Future<bool> _resolveEffectiveWasTemporaryTx(ChatMessage message) async {
    if (message.wasTemporary) return true;
    final convRow = await (_db.select(
      _db.conversations,
    )..where((t) => t.id.equals(message.conversationId))).getSingleOrNull();
    if (convRow?.isTemporary ?? false) return true;
    if (message.role == ChatRole.user || message.parentId == null) {
      return false;
    }
    final parentRow = await (_db.select(
      _db.messages,
    )..where((t) => t.id.equals(message.parentId!))).getSingleOrNull();
    if (parentRow == null || !parentRow.wasTemporary) return false;
    return (message.runId != null && parentRow.runId == message.runId) ||
        message.role == ChatRole.tool ||
        (message.role == ChatRole.assistant &&
            (parentRow.role == ChatRole.user ||
                parentRow.role == ChatRole.tool)) ||
        (message.role == ChatRole.system &&
            message.runId != null &&
            parentRow.role == ChatRole.user);
  }

  Future<void> _cancelPendingConsolidationJobsTx(
    String conversationId,
    String reason,
  ) async {
    await (_db.update(_db.memoryConsolidationJobs)..where(
          (t) =>
              t.conversationId.equals(conversationId) &
              t.status.isIn([
                ConsolidationJobStatus.queued.name,
                ConsolidationJobStatus.running.name,
                ConsolidationJobStatus.awaitingApproval.name,
              ]),
        ))
        .write(
          MemoryConsolidationJobsCompanion(
            status: Value(ConsolidationJobStatus.cancelled.name),
            errorMessage: Value(reason),
            finishedAt: Value(DateTime.now()),
          ),
        );
  }

  Future<void> setAssistant(String id, String assistantId) =>
      _guard('保存会话助手失败', () async {
        await _db.transaction(() async {
          final changed =
              await (_db.update(
                _db.conversations,
              )..where((t) => t.id.equals(id))).write(
                ConversationsCompanion.custom(
                  assistantId: Variable<String>(assistantId),
                  digestSourceVersion:
                      _db.conversations.digestSourceVersion + const Constant(1),
                ),
              );
          if (changed == 0) throw const OperationFailure('会话已不存在');
          await _invalidateConversationDigestTx(id);
        });
      });

  Future<void> setModelSelection(String id, ModelSelection selection) {
    return _guard('保存会话模型失败', () async {
      final changed =
          await (_db.update(
            _db.conversations,
          )..where((t) => t.id.equals(id))).write(
            ConversationsCompanion(
              selectionJson: Value(jsonEncode(selection.toJson())),
            ),
          );
      if (changed == 0) throw const UnknownFailure('会话不存在或已删除');
    });
  }

  Future<void> renameConversation(String id, String title) {
    return _guard('重命名会话失败', () async {
      await _db.transaction(() async {
        await (_db.update(
          _db.conversations,
        )..where((t) => t.id.equals(id))).write(
          ConversationsCompanion.custom(
            title: Variable<String>(title),
            updatedAt: Variable<DateTime>(DateTime.now()),
            digestSourceVersion:
                _db.conversations.digestSourceVersion + const Constant(1),
          ),
        );
        await _invalidateConversationDigestTx(id);
      });
    });
  }

  /// 仅当标题仍是首条消息生成的兜底标题且会话非临时态时应用模型标题。
  Future<bool> setGeneratedTitleIfUnchanged(
    String id, {
    required String expectedTitle,
    required String title,
  }) {
    return _guard('保存自动标题失败', () async {
      return _db.transaction(() async {
        final changed =
            await (_db.update(_db.conversations)..where(
                  (t) =>
                      t.id.equals(id) &
                      t.title.equals(expectedTitle) &
                      t.isTemporary.equals(false),
                ))
                .write(
                  ConversationsCompanion.custom(
                    title: Variable<String>(title),
                    updatedAt: Variable<DateTime>(DateTime.now()),
                    digestSourceVersion:
                        _db.conversations.digestSourceVersion +
                        const Constant(1),
                  ),
                );
        if (changed == 1) {
          await _invalidateConversationDigestTx(id);
        }
        return changed == 1;
      });
    });
  }

  Future<void> setPinned(String id, {required bool pinned}) {
    return _guard('更新置顶状态失败', () async {
      await (_db.update(_db.conversations)..where((t) => t.id.equals(id)))
          .write(ConversationsCompanion(pinned: Value(pinned)));
    });
  }

  /// 普通会话清理独立文件；项目会话只解除资料关联并删除会话记录。
  ///
  /// 删除聊天仅清理该会话的未完成整理任务与检查点，不删除已形成的长期记忆。
  Future<void> deleteConversation(String id) {
    return _guard('删除会话失败', () async {
      final thread = await getThread(id);
      if (thread == null) return;
      final runs = await (_db.select(
        _db.agentRuns,
      )..where((t) => t.conversationId.equals(id))).get();
      if (runs.any(
        (run) =>
            run.status == RunStatus.running ||
            run.status == RunStatus.awaitingConfirmation ||
            run.status == RunStatus.awaitingUser,
      )) {
        throw const OperationFailure('请先停止或处理此会话的任务，再删除会话');
      }
      await _checkCommandTasksStopped(id, '删除会话');
      if (thread.conversation.projectId case final projectId?) {
        await _db.transaction(() async {
          await deleteConversationSearchFts(_db, id);
          await _cancelPendingConsolidationJobsTx(id, '原会话已删除');
          await (_db.delete(_db.composerDrafts)..where(
                (t) => t.scopeKey.equals(
                  composerDraftScopeKeyFor(conversationId: id),
                ),
              ))
              .go();
          await (_db.update(
            _db.attachments,
          )..where((t) => t.conversationId.equals(id))).write(
            AttachmentsCompanion(
              conversationId: const Value(null),
              projectId: Value(projectId),
            ),
          );
          await (_db.delete(
            _db.conversations,
          )..where((t) => t.id.equals(id))).go();
        });
        return;
      }
      final rows = await (_db.select(
        _db.attachments,
      )..where((t) => t.conversationId.equals(id))).get();
      Future<void> removeOwner() async {
        await deleteConversationSearchFts(_db, id);
        await _cancelPendingConsolidationJobsTx(id, '原会话已删除');
        await (_db.delete(_db.composerDrafts)..where(
              (t) => t.scopeKey.equals(
                composerDraftScopeKeyFor(conversationId: id),
              ),
            ))
            .go();
        await attachments?.deleteConversationFiles(id, [
          for (final row in rows) ...[row.localPath, ?row.extractedTextPath],
        ]);
        await (_db.delete(
          _db.attachments,
        )..where((t) => t.conversationId.equals(id))).go();
        await (_db.delete(
          _db.conversations,
        )..where((t) => t.id.equals(id))).go();
      }

      final workspaceId = thread.conversation.workspaceId;
      if (workspaceId == null) {
        await _db.transaction(removeOwner);
      } else {
        await workspaces.delete(workspaceId, deleteOwner: removeOwner);
      }
    });
  }

  Future<void> _checkCommandTasksStopped(String id, String operation) async {
    final tasks = await (_db.select(
      _db.commandTasks,
    )..where((t) => t.conversationId.equals(id))).get();
    if (tasks.any(
      (row) => CommandTask.fromJson(
        jsonDecode(row.configurationJson) as Map<String, dynamic>,
      ).status.active,
    )) {
      throw OperationFailure('请先停止此会话的后台任务，再$operation');
    }
  }

  /// 复制会话：新会话带同样的助手、模型覆盖与全部消息（含其他分支）。
  ///
  /// 普通会话复制独立文件；项目会话的副本复用项目目录及资料。
  Future<Conversation> duplicateConversation(String id) =>
      _cloneConversation(id, operationLabel: '复制会话', errorPrefix: '复制会话失败');

  /// 从指定 AI 消息（[untilMessageId]）分叉出一个独立新会话。
  ///
  /// 仅复制从根到 [untilMessageId] 的线性前缀及关联附件、工具记录与运行记录，
  /// 原会话与其他分支不受影响；若目标前缀包含未闭合工具调用或源会话正在运行则拒绝。
  Future<Conversation> forkConversation(
    String id, {
    required String untilMessageId,
  }) => _cloneConversation(
    id,
    untilMessageId: untilMessageId,
    operationLabel: '分叉会话',
    errorPrefix: '分叉会话失败',
  );

  /// 生成不叠加重复后缀的分叉会话标题（如 `标题（分支 1）` → `标题（分支 2）`）。
  static String forkConversationTitle(
    String sourceTitle,
    Set<String> existingTitles,
  ) {
    final trimmed = sourceTitle.trim().isEmpty ? '新会话' : sourceTitle.trim();
    final match = _forkTitleSuffixPattern.firstMatch(trimmed);
    final base = match == null
        ? trimmed
        : trimmed.substring(0, match.start).trimRight();
    final start = match == null
        ? 1
        : (int.tryParse(match.group(1) ?? '') ?? 0) + 1;
    var index = start < 1 ? 1 : start;
    while (true) {
      final candidate = '$base（分支 $index）';
      if (!existingTitles.contains(candidate)) return candidate;
      index++;
    }
  }

  static final _forkTitleSuffixPattern = RegExp(r'（分支\s+(\d+)）$');

  Future<Conversation> _cloneConversation(
    String id, {
    required String operationLabel,
    required String errorPrefix,
    String? untilMessageId,
  }) {
    final isFork = untilMessageId != null;
    return _guardWorkspace(errorPrefix, () async {
      final source = await getThread(id);
      if (source == null) {
        throw const UnknownFailure('会话不存在或已删除');
      }
      final runRows = await (_db.select(
        _db.agentRuns,
      )..where((t) => t.conversationId.equals(id))).get();
      if (runRows.any(
        (run) => const {
          RunStatus.running,
          RunStatus.awaitingConfirmation,
          RunStatus.awaitingUser,
        }.contains(run.status),
      )) {
        throw OperationFailure('请先结束或处理此会话的任务，再$operationLabel');
      }
      await _checkCommandTasksStopped(id, operationLabel);

      // Fork 场景仅截取从根到 untilMessageId 的线性前缀，并校验工具调用已全部闭合。
      final List<ChatMessage> selectedMessages;
      if (untilMessageId == null) {
        selectedMessages = source.messages;
      } else {
        final byId = {for (final m in source.messages) m.id: m};
        if (!byId.containsKey(untilMessageId)) {
          throw const OperationFailure('目标消息不存在，无法分叉会话');
        }
        final reversed = <ChatMessage>[];
        String? cursor = untilMessageId;
        final seen = <String>{};
        while (cursor != null && seen.add(cursor)) {
          final msg = byId[cursor];
          if (msg == null) break;
          reversed.add(msg);
          cursor = msg.parentId;
        }
        selectedMessages = reversed.reversed.toList(growable: false);
        final lastMsg = selectedMessages.last;
        if (lastMsg.role == ChatRole.user) {
          throw const OperationFailure('请从助手回复处分叉会话');
        }
        final pendingCalls = <String>{};
        for (final msg in selectedMessages) {
          for (final part in msg.parts) {
            if (part is ToolCallPart) {
              pendingCalls.add(part.toolCallId);
            } else if (part is ToolResultPart) {
              pendingCalls.remove(part.toolCallId);
            }
          }
        }
        if (pendingCalls.isNotEmpty) {
          throw const OperationFailure('该回复包含未完成的工具调用，无法从此处分叉');
        }
      }

      final selectedMessageIds = {for (final m in selectedMessages) m.id};
      final allCallRows = await (_db.select(
        _db.toolCalls,
      )..where((t) => t.runId.isIn([for (final r in runRows) r.id]))).get();

      final List<AgentRunRow> selectedRunRows;
      final List<ToolCallRow> selectedCallRows;
      if (!isFork) {
        selectedRunRows = runRows;
        selectedCallRows = allCallRows;
      } else {
        final directRunIds = {
          for (final m in selectedMessages)
            if (m.runId != null) m.runId!,
        };
        final directCallIds = <String>{
          for (final m in selectedMessages)
            for (final part in m.parts)
              if (part is ToolCallPart)
                part.toolCallId
              else if (part is ToolResultPart)
                part.toolCallId,
        };
        // 将已保留运行对应的子代理运行一并纳入（含嵌套扩展安全传递）。
        final includedRunIds = {...directRunIds};
        var expanded = true;
        while (expanded) {
          expanded = false;
          for (final run in runRows) {
            if (includedRunIds.contains(run.id)) continue;
            final parentId = run.parentRunId;
            if (parentId == null || !includedRunIds.contains(parentId)) {
              continue;
            }
            if (run.parentToolCallId != null &&
                !directCallIds.contains(run.parentToolCallId)) {
              continue;
            }
            includedRunIds.add(run.id);
            expanded = true;
          }
        }
        selectedRunRows = [
          for (final run in runRows)
            if (includedRunIds.contains(run.id)) run,
        ];
        final childRunIds = {
          for (final run in selectedRunRows)
            if (run.parentRunId != null) run.id,
        };
        selectedCallRows = [
          for (final call in allCallRows)
            if (includedRunIds.contains(call.runId) &&
                (childRunIds.contains(call.runId) ||
                    selectedMessageIds.contains(call.assistantMessageId)))
              call,
        ];
      }

      final runIds = {for (final run in selectedRunRows) run.id: generateId()};
      final callIds = {
        for (final call in selectedCallRows) call.id: generateId(),
      };
      final now = DateTime.now();
      final sessionId = generateId();
      final projectId = source.conversation.projectId;
      final allAttachmentRows = await (_db.select(
        _db.attachments,
      )..where((t) => t.conversationId.equals(id))).get();

      final List<AttachmentRow> attachmentRowsToCopy;
      if (projectId != null) {
        attachmentRowsToCopy = const [];
      } else if (!isFork) {
        attachmentRowsToCopy = allAttachmentRows;
      } else {
        final referencedAttachmentIds = <String>{
          for (final m in selectedMessages)
            for (final part in m.parts)
              if (part is ImagePart)
                part.attachmentId
              else if (part is DocumentPart)
                part.attachmentId,
          for (final call in selectedCallRows)
            ...toolCallFromRow(call).artifacts,
        };
        attachmentRowsToCopy = [
          for (final row in allAttachmentRows)
            if (referencedAttachmentIds.contains(row.id)) row,
        ];
      }

      if (projectId == null &&
          attachmentRowsToCopy.isNotEmpty &&
          attachments == null) {
        throw UnknownFailure('$operationLabel需要附件存储');
      }
      final attachmentIds = <String, String>{
        if (projectId != null)
          for (final attachment in await availableAttachmentsFor(id))
            attachment.id: attachment.id,
      };
      final copiedAttachments = <Attachment>[];
      final workspace = projectId == null
          ? await workspaces.create('会话工作区', id: sessionId)
          : await _projectWorkspace(projectId);

      final String newTitle;
      if (!isFork) {
        newTitle = '${source.conversation.title}（副本）';
      } else {
        final siblingQuery = _db.select(_db.conversations);
        if (projectId == null) {
          siblingQuery.where((t) => t.projectId.isNull());
        } else {
          siblingQuery.where((t) => t.projectId.equals(projectId));
        }
        final existingTitles = {
          for (final row in await siblingQuery.get()) row.title,
        };
        newTitle = forkConversationTitle(
          source.conversation.title,
          existingTitles,
        );
      }

      final copy = Conversation(
        id: sessionId,
        title: newTitle,
        assistantId: source.conversation.assistantId,
        permissions: source.conversation.permissions,
        conversationMode: source.conversation.conversationMode,
        workspaceId: workspace.id,
        workingDirectory: source.conversation.workingDirectory,
        projectId: projectId,
        modelSelectionOverride: source.conversation.modelSelectionOverride,
        isTemporary: source.conversation.isTemporary,
        assistantVisibilityRestricted:
            source.conversation.assistantVisibilityRestricted,
        sessionContextPolicy: source.conversation.sessionContextPolicy,
        createdAt: now,
        updatedAt: now,
      );
      try {
        if (projectId == null && source.conversation.workspaceId != null) {
          final sourceWorkspace = source.conversation.workspaceId!;
          await workspaces.copyFiles(sourceWorkspace, workspace);
        }
        for (final row in attachmentRowsToCopy) {
          final newId = generateId();
          final copied = await attachments!.copy(
            attachmentFromRow(row),
            conversationId: copy.id,
            id: newId,
          );
          attachmentIds[row.id] = newId;
          copiedAttachments.add(copied);
        }
        await _db.transaction(() async {
          await _db.into(_db.conversations).insert(conversationCompanion(copy));

          final sourceBranches = await (_db.select(
            _db.conversationBranches,
          )..where((t) => t.conversationId.equals(id))).get();
          final sourceLineage = BranchLineage([
            for (final b in sourceBranches)
              ConversationBranch(
                id: b.id,
                conversationId: b.conversationId,
                parentBranchId: b.parentBranchId,
                forkAfterMessageId: b.forkAfterMessageId,
                rootMessageId: b.rootMessageId,
                createdAt: b.createdAt,
              ),
          ]);
          final selectedTailBranchId = selectedMessages.isEmpty
              ? kRootBranchId
              : selectedMessages.last.branchId;
          final activeChain = sourceLineage.ancestorChain(
            source.activeBranchId,
          );
          final forkActiveBranchId = activeChain.contains(selectedTailBranchId)
              ? source.activeBranchId
              : selectedTailBranchId;
          final forkAncestorChain = sourceLineage.ancestorChain(
            forkActiveBranchId,
          );
          final branchIdMap = <String, String>{
            kRootBranchId: kRootBranchId,
            if (!isFork)
              for (final b in sourceBranches) b.id: generateId(),
          };

          // 旧消息 id → 新消息 id，用于重建父指针与当前分支指针。
          final idMap = {
            for (final message in selectedMessages) message.id: generateId(),
          };
          if (!isFork) {
            for (final b in sourceBranches) {
              final mappedBranchId = branchIdMap[b.id]!;
              final mappedParentBranchId =
                  branchIdMap[b.parentBranchId] ?? kRootBranchId;
              await _db
                  .into(_db.conversationBranches)
                  .insert(
                    ConversationBranchesCompanion.insert(
                      id: mappedBranchId,
                      conversationId: copy.id,
                      parentBranchId: Value(mappedParentBranchId),
                      forkAfterMessageId: Value(
                        b.forkAfterMessageId == null
                            ? null
                            : idMap[b.forkAfterMessageId!],
                      ),
                      rootMessageId: Value(
                        b.rootMessageId == null
                            ? null
                            : idMap[b.rootMessageId!],
                      ),
                      createdAt: b.createdAt,
                    ),
                  );
            }
          }
          final lastMessageIdByRun = <String, String>{};
          for (final message in selectedMessages) {
            if (message.runId case final runId?) {
              lastMessageIdByRun[runId] = message.id;
            }
            final newParts = _copyMessageParts(
              message.parts,
              attachmentIds,
              callIds,
              targetConversationId: copy.id,
              messageIdMap: idMap,
              branchIdMap: branchIdMap,
              isFork: isFork,
            );
            final newId = idMap[message.id]!;
            final targetBranchId = isFork
                ? kRootBranchId
                : (branchIdMap[message.branchId] ?? kRootBranchId);
            final effectiveWasTemporary =
                message.wasTemporary || source.conversation.isTemporary;
            await _db
                .into(_db.messages)
                .insert(
                  messageCompanion(
                    message.copyTo(
                      conversationId: copy.id,
                      id: newId,
                      parentId: message.parentId == null
                          ? null
                          : idMap[message.parentId!],
                      branchId: targetBranchId,
                      parts: newParts,
                      wasTemporary: effectiveWasTemporary,
                    ),
                  ).copyWith(
                    runId: Value(
                      message.runId == null ? null : runIds[message.runId],
                    ),
                  ),
                );
            await upsertMessageSearchFts(
              _db,
              messageId: newId,
              conversationId: copy.id,
              role: message.role,
              status: message.status,
              parts: newParts,
              wasTemporary: effectiveWasTemporary,
            );
          }

          String mappedMessage(String old) =>
              idMap[old] ??
              (throw OperationFailure('会话的运行消息引用不完整，无法$operationLabel'));
          final childRunIds = {
            for (final row in selectedRunRows)
              if (row.parentRunId != null) row.id,
          };
          for (final row in selectedRunRows) {
            final configuration = agentRunFromRow(row).configuration;
            final copiedConfiguration = configuration.toJson();
            if (configuration.workspace case final originalWorkspace?) {
              copiedConfiguration['workspace'] = {
                ...originalWorkspace.toJson(),
                'id': workspace.id,
                'name': workspace.name,
                'rootPath': workspace.rootPath,
                'kind': workspace.kind.name,
              };
            }
            final isChild = row.parentRunId != null;
            final newRunId = runIds[row.id]!;
            final fallbackCurrent =
                lastMessageIdByRun[row.id] ?? row.inputMessageId;
            final mappedCurrent = row.currentMessageId == null
                ? null
                : isChild
                ? (idMap[row.currentMessageId!] ?? 'subagent/$newRunId/current')
                : isFork
                ? (idMap[row.currentMessageId!] ?? idMap[fallbackCurrent])
                : mappedMessage(row.currentMessageId!);
            await _db
                .into(_db.agentRuns)
                .insert(
                  row
                      .toCompanion(false)
                      .copyWith(
                        id: Value(newRunId),
                        conversationId: Value(copy.id),
                        parentRunId: Value(
                          row.parentRunId == null
                              ? null
                              : runIds[row.parentRunId],
                        ),
                        parentToolCallId: Value(
                          row.parentToolCallId == null
                              ? null
                              : callIds[row.parentToolCallId],
                        ),
                        configurationJson: Value(
                          jsonEncode(copiedConfiguration),
                        ),
                        inputMessageId: Value(
                          isChild
                              ? (idMap[row.inputMessageId] ??
                                    'subagent/$newRunId/input')
                              : mappedMessage(row.inputMessageId),
                        ),
                        currentMessageId: Value(mappedCurrent),
                        activeToolCallId: Value(
                          row.activeToolCallId == null
                              ? null
                              : callIds[row.activeToolCallId],
                        ),
                      ),
                );
          }
          final requests = await (_db.select(
            _db.modelRequests,
          )..where((t) => t.conversationId.equals(id))).get();
          for (final request in requests) {
            if (request.purpose ==
                ModelRequestPurpose.memoryConsolidation.name) {
              continue;
            }
            if (isFork) {
              if (!runIds.containsKey(request.runId)) continue;
              if (request.purpose == ModelRequestPurpose.contextSummary.name ||
                  request.purpose ==
                      ModelRequestPurpose.turnPrefixSummary.name) {
                continue;
              }
              if (request.assistantMessageId != null &&
                  !idMap.containsKey(request.assistantMessageId)) {
                continue;
              }
            }
            await _db
                .into(_db.modelRequests)
                .insert(
                  request
                      .toCompanion(false)
                      .copyWith(
                        id: Value(generateId()),
                        conversationId: Value(copy.id),
                        runId: Value(runIds[request.runId]),
                        assistantMessageId: Value(
                          idMap[request.assistantMessageId],
                        ),
                        summaryId: const Value(null),
                        summaryJobId: const Value(null),
                        originRequestId: Value(
                          request.originRequestId ?? request.id,
                        ),
                        isInherited: const Value(true),
                        contextJson: const Value('{}'),
                      ),
                );
          }
          if (!isFork) {
            final archives = await (_db.select(
              _db.usageArchives,
            )..where((t) => t.conversationId.equals(id))).get();
            for (final archive in archives) {
              await _db
                  .into(_db.usageArchives)
                  .insert(
                    archive
                        .toCompanion(false)
                        .copyWith(conversationId: Value(copy.id)),
                  );
            }
          }
          // 摘要是分支派生缓存，副本/分叉按新的消息身份重新构建；长期记忆不复制。
          for (final row in selectedCallRows) {
            final record = toolCallFromRow(row);
            final isChildCall = childRunIds.contains(row.runId);
            final newRunId = runIds[row.runId]!;
            String? mappedPermissionJson;
            if (record.permission != null) {
              final permMap = Map<String, dynamic>.of(
                record.permission!.toJson(),
              );
              if (record.permission!.grantSourceCallId
                  case final sourceCallId?) {
                final mappedSource = callIds[sourceCallId];
                if (mappedSource != null) {
                  permMap['grantSourceCallId'] = mappedSource;
                } else if (isFork) {
                  permMap.remove('grantSourceCallId');
                } else {
                  throw const OperationFailure('授权记录引用不完整，无法复制');
                }
              }
              mappedPermissionJson = jsonEncode(permMap);
            }
            await _db
                .into(_db.toolCalls)
                .insert(
                  row
                      .toCompanion(false)
                      .copyWith(
                        id: Value(callIds[row.id]!),
                        permissionJson: Value(mappedPermissionJson),
                        runId: Value(newRunId),
                        assistantMessageId: Value(
                          isChildCall
                              ? (idMap[row.assistantMessageId] ??
                                    'subagent/$newRunId/msg/${callIds[row.id]}')
                              : mappedMessage(row.assistantMessageId),
                        ),
                        resultMessageId: Value(
                          row.resultMessageId == null
                              ? null
                              : isChildCall
                              ? idMap[row.resultMessageId!]
                              : isFork
                              ? idMap[row.resultMessageId!]
                              : mappedMessage(row.resultMessageId!),
                        ),
                        artifactsJson: Value(
                          jsonEncode([
                            for (final artId in record.artifacts)
                              attachmentIds[artId] ??
                                  (throw OperationFailure(
                                    '工具产物引用不完整，无法$operationLabel',
                                  )),
                          ]),
                        ),
                      ),
                );
          }

          final targetCurrentId = isFork
              ? untilMessageId
              : source.currentMessageId;
          final mappedCurrentId = targetCurrentId == null
              ? null
              : idMap[targetCurrentId];
          await (_db.update(
            _db.conversations,
          )..where((t) => t.id.equals(copy.id))).write(
            ConversationsCompanion(currentMessageId: Value(mappedCurrentId)),
          );
          // 将克隆/分叉会话的增量整理检查点锚定在已有消息末尾，防止 Dreaming 重复整理被复制的历史。
          if (!copy.isTemporary && selectedMessages.isNotEmpty) {
            final lastCopied = selectedMessages.last;
            await _db
                .into(_db.memoryConsolidationCheckpoints)
                .insertOnConflictUpdate(
                  MemoryConsolidationCheckpointsCompanion(
                    conversationId: Value(copy.id),
                    lastMessageId: Value(
                      mappedCurrentId ?? idMap[lastCopied.id],
                    ),
                    lastMessageAt: Value(lastCopied.createdAt),
                    messageCount: Value(selectedMessages.length),
                    versionHash: Value(
                      'clone:${copy.id}:${selectedMessages.length}',
                    ),
                    updatedAt: Value(now),
                  ),
                );
          }

          for (final attachment in copiedAttachments) {
            await _db
                .into(_db.attachments)
                .insert(attachmentCompanion(attachment));
          }

          final uiStates = await (_db.select(
            _db.generatedUiStates,
          )..where((t) => t.conversationId.equals(id))).get();
          if (isFork) {
            // Fork 扁平化为新会话根分支 ''：按源活跃分支祖先链解析每块生效状态，并使用确定性主键写入。
            final effectiveUi = sourceLineage
                .mergeLayeredStates<GeneratedUiStateRow>(
                  activeBranchId: forkActiveBranchId,
                  records: [
                    for (final row in uiStates)
                      if (idMap.containsKey(row.messageId) &&
                          forkAncestorChain.contains(row.branchScopeKey))
                        (
                          branchId: row.branchScopeKey,
                          key: row.blockId,
                          value: row,
                        ),
                  ],
                );
            for (final row in effectiveUi.values) {
              final newMessageId = idMap[row.messageId]!;
              await _db
                  .into(_db.generatedUiStates)
                  .insertOnConflictUpdate(
                    row
                        .toCompanion(false)
                        .copyWith(
                          id: Value(
                            GeneratedUiRepository.recordId(
                              conversationId: copy.id,
                              branchScopeKey: kRootBranchId,
                              blockId: row.blockId,
                            ),
                          ),
                          conversationId: Value(copy.id),
                          branchScopeKey: const Value(kRootBranchId),
                          messageId: Value(newMessageId),
                          // 副本/分叉隔离交互状态，不重放或继承未终结的工具动作。
                          actionStatesJson: const Value('{}'),
                        ),
                  );
            }
          } else {
            for (final row in uiStates) {
              final newMessageId = idMap[row.messageId];
              if (newMessageId == null) continue;
              final mappedBranchId =
                  branchIdMap[row.branchScopeKey] ?? kRootBranchId;
              await _db
                  .into(_db.generatedUiStates)
                  .insertOnConflictUpdate(
                    row
                        .toCompanion(false)
                        .copyWith(
                          id: Value(
                            GeneratedUiRepository.recordId(
                              conversationId: copy.id,
                              branchScopeKey: mappedBranchId,
                              blockId: row.blockId,
                            ),
                          ),
                          conversationId: Value(copy.id),
                          branchScopeKey: Value(mappedBranchId),
                          messageId: Value(newMessageId),
                          actionStatesJson: const Value('{}'),
                        ),
                  );
            }
          }

          final writingStates = await (_db.select(
            _db.writingBlockStates,
          )..where((t) => t.conversationId.equals(id))).get();
          if (isFork) {
            final effectiveWriting = sourceLineage
                .mergeLayeredStates<WritingBlockStateRow>(
                  activeBranchId: forkActiveBranchId,
                  records: [
                    for (final row in writingStates)
                      if (idMap.containsKey(row.messageId) &&
                          forkAncestorChain.contains(row.branchId))
                        (
                          branchId: row.branchId,
                          key: '${row.messageId}::${row.blockId}',
                          value: row,
                        ),
                  ],
                );
            for (final row in effectiveWriting.values) {
              final newMessageId = idMap[row.messageId]!;
              await _db
                  .into(_db.writingBlockStates)
                  .insertOnConflictUpdate(
                    row
                        .toCompanion(false)
                        .copyWith(
                          id: Value(
                            '${copy.id}::$kRootBranchId::$newMessageId::${row.blockId}',
                          ),
                          conversationId: Value(copy.id),
                          branchId: const Value(kRootBranchId),
                          messageId: Value(newMessageId),
                        ),
                  );
            }
          } else {
            for (final row in writingStates) {
              final newMessageId = idMap[row.messageId];
              if (newMessageId == null) continue;
              final mappedBranchId = branchIdMap[row.branchId] ?? kRootBranchId;
              await _db
                  .into(_db.writingBlockStates)
                  .insertOnConflictUpdate(
                    row
                        .toCompanion(false)
                        .copyWith(
                          id: Value(
                            '${copy.id}::$mappedBranchId::$newMessageId::${row.blockId}',
                          ),
                          conversationId: Value(copy.id),
                          branchId: Value(mappedBranchId),
                          messageId: Value(newMessageId),
                        ),
                  );
            }
          }
        });
      } catch (error, stack) {
        if (projectId != null) Error.throwWithStackTrace(error, stack);
        try {
          await workspaces.delete(
            workspace.id,
            deleteOwner: () async {
              await attachments?.deletePaths([
                for (final attachment in copiedAttachments) ...[
                  attachment.localPath,
                  ?attachment.extractedTextPath,
                ],
              ]);
            },
          );
        } on Failure catch (cleanup) {
          // A remote workspace must retain a reachable owner when cleanup fails.
          await _db
              .into(_db.conversations)
              .insertOnConflictUpdate(
                conversationCompanion(
                  copy.copyWith(title: '${copy.title}（未完成）'),
                ),
              );
          throw OperationFailure('${cleanup.userMessage}；未完成副本已保留，请重试删除');
        }
        Error.throwWithStackTrace(error, stack);
      }
      return copy;
    });
  }

  List<MessagePart> _copyMessageParts(
    List<MessagePart> parts,
    Map<String, String> attachmentIds,
    Map<String, String> callIds, {
    required String targetConversationId,
    required Map<String, String> messageIdMap,
    required Map<String, String> branchIdMap,
    required bool isFork,
  }) {
    return [
      for (final part in parts)
        switch (part) {
          ImagePart(:final attachmentId) => ImagePart(
            attachmentId:
                attachmentIds[attachmentId] ??
                (throw const UnknownFailure('复制会话的图片附件引用不存在')),
          ),
          DocumentPart(:final attachmentId) => DocumentPart(
            attachmentId:
                attachmentIds[attachmentId] ??
                (throw const UnknownFailure('复制会话的文档附件引用不存在')),
          ),
          ToolCallPart(:final toolCallId, :final providerData) => ToolCallPart(
            toolCallId:
                callIds[toolCallId] ??
                (throw const OperationFailure('工具调用引用不完整，无法复制')),
            providerData: providerData,
          ),
          ToolResultPart(:final toolCallId) => ToolResultPart(
            toolCallId:
                callIds[toolCallId] ??
                (throw const OperationFailure('工具结果引用不完整，无法复制')),
          ),
          UiEventPart() => _remapUiEventPart(
            part,
            targetConversationId: targetConversationId,
            messageIdMap: messageIdMap,
            branchIdMap: branchIdMap,
            isFork: isFork,
          ),
          _ => part,
        },
    ];
  }

  UiEventPart _remapUiEventPart(
    UiEventPart part, {
    required String targetConversationId,
    required Map<String, String> messageIdMap,
    required Map<String, String> branchIdMap,
    required bool isFork,
  }) {
    final rawSnapshot = part.meta?['frozenDraftSnapshot'];
    if (rawSnapshot is! Map) return part;
    final decoded = FrozenWritingDraftSnapshot.fromJson(
      Map<String, dynamic>.from(rawSnapshot),
    );
    if (decoded.target.messageId.isEmpty) return part;
    final mappedMessageId = messageIdMap[decoded.target.messageId];
    final nextMeta = Map<String, dynamic>.of(part.meta!);
    if (mappedMessageId == null) {
      // 目标消息未被纳入副本时移除快照引用，避免副本对账回写原会话草稿。
      nextMeta.remove('frozenDraftSnapshot');
    } else {
      final mappedBranchId = isFork
          ? kRootBranchId
          : (branchIdMap[decoded.target.branchId] ?? kRootBranchId);
      final remapped = FrozenWritingDraftSnapshot(
        target: WritingBlockTargetRef(
          conversationId: targetConversationId,
          branchId: mappedBranchId,
          messageId: mappedMessageId,
          blockId: decoded.target.blockId,
          draftId: decoded.target.draftId,
          title: decoded.target.title,
          selectedVersionId: decoded.target.selectedVersionId,
        ),
        baseVersionId: decoded.baseVersionId,
        contentDigest: decoded.contentDigest,
        frozenContent: decoded.frozenContent,
        frozenAt: decoded.frozenAt,
      );
      nextMeta['frozenDraftSnapshot'] = remapped.toJson();
    }
    return UiEventPart(
      kind: part.kind,
      uiId: part.uiId,
      blockId: part.blockId,
      title: part.title,
      revision: part.revision,
      actionId: part.actionId,
      summary: part.summary,
      fields: part.fields,
      observationText: part.observationText,
      frozenAt: part.frozenAt,
      uiCount: part.uiCount,
      fieldCount: part.fieldCount,
      meta: nextMeta.isEmpty ? null : nextMeta,
    );
  }

  // --- 分支血缘 ---

  /// 查询会话的全部持久化分支血缘记录。
  Future<List<ConversationBranch>> listBranches(String conversationId) =>
      _guard('读取会话分支血缘失败', () async {
        final rows =
            await (_db.select(_db.conversationBranches)
                  ..where((t) => t.conversationId.equals(conversationId))
                  ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
                .get();
        return [
          for (final row in rows)
            ConversationBranch(
              id: row.id,
              conversationId: row.conversationId,
              parentBranchId: row.parentBranchId,
              forkAfterMessageId: row.forkAfterMessageId,
              rootMessageId: row.rootMessageId,
              createdAt: row.createdAt,
            ),
        ];
      });

  Future<BranchLineage> getBranchLineage(String conversationId) async =>
      BranchLineage(await listBranches(conversationId));

  /// 在写入消息的同一事务内解析持久化分支标识：
  /// - 线性追加（parentId 下尚无兄弟消息）：沿用父消息的 `branchId`，不创建新分支记录；
  /// - 创建兄弟分叉（parentId 下已存在其他子节点）：既有兄弟及其子树 `branchId` 保持不变，
  ///   仅为本次新兄弟消息分配新的持久 UUID 并写入 `conversation_branches`。
  Future<ChatMessage> _resolveAndPersistBranchTx(ChatMessage message) async {
    if (message.branchId.isNotEmpty) return message;
    String parentBranchId = kRootBranchId;
    if (message.parentId case final parentId?) {
      final parentRow = await (_db.select(
        _db.messages,
      )..where((t) => t.id.equals(parentId))).getSingleOrNull();
      parentBranchId = parentRow?.branchId ?? kRootBranchId;
    }
    final existingSiblingQuery = _db.select(_db.messages)
      ..where((t) {
        final sameConv = t.conversationId.equals(message.conversationId);
        final sameParent = message.parentId == null
            ? t.parentId.isNull()
            : t.parentId.equals(message.parentId!);
        return sameConv & sameParent;
      })
      ..limit(1);
    final hasSibling = (await existingSiblingQuery.get()).isNotEmpty;
    if (!hasSibling) {
      return parentBranchId == message.branchId
          ? message
          : message.copyWith(branchId: parentBranchId);
    }
    final newBranchId = generateId();
    await _db
        .into(_db.conversationBranches)
        .insert(
          ConversationBranchesCompanion.insert(
            id: newBranchId,
            conversationId: message.conversationId,
            parentBranchId: Value(parentBranchId),
            forkAfterMessageId: Value(message.parentId),
            rootMessageId: Value(message.id),
            createdAt: message.createdAt,
          ),
        );
    return message.copyWith(branchId: newBranchId);
  }

  // --- 消息 ---

  /// 写入一条消息并更新会话当前位置（发送、回答落库共用）。
  ///
  /// 同一事务内完成临时标记合并、分支血缘分配、消息写入、FTS 维护、
  /// 会话 currentMessageId/updatedAt 与概览版本递增。
  Future<ChatMessage> appendMessage(
    ChatMessage message, {
    bool updateTitle = false,
  }) {
    return _guard('写入消息失败', () async {
      late ChatMessage persisted;
      await _db.transaction(() async {
        final effectiveWasTemporary = await _resolveEffectiveWasTemporaryTx(
          message,
        );
        persisted = await _resolveAndPersistBranchTx(
          message.copyWith(wasTemporary: effectiveWasTemporary),
        );
        await _db.into(_db.messages).insert(messageCompanion(persisted));
        await upsertMessageSearchFts(
          _db,
          messageId: persisted.id,
          conversationId: persisted.conversationId,
          role: persisted.role,
          status: persisted.status,
          parts: persisted.parts,
          wasTemporary: effectiveWasTemporary,
        );
        await (_db.update(
          _db.conversations,
        )..where((t) => t.id.equals(persisted.conversationId))).write(
          ConversationsCompanion.custom(
            currentMessageId: Variable<String>(persisted.id),
            updatedAt: Variable<DateTime>(persisted.createdAt),
            title: updateTitle
                ? Variable<String>(
                    effectiveWasTemporary
                        ? neutralTemporaryConversationTitle
                        : defaultTitleForMessage(persisted),
                  )
                : null,
            digestSourceVersion:
                _db.conversations.digestSourceVersion + const Constant(1),
          ),
        );
        await _invalidateConversationDigestTx(persisted.conversationId);
        if (!effectiveWasTemporary &&
            persisted.status == MessageStatus.completed &&
            (persisted.role == ChatRole.user ||
                persisted.role == ChatRole.assistant) &&
            persisted.text.trim().isNotEmpty) {
          await _markConsolidationPendingIfEnabledTx(
            conversationId: persisted.conversationId,
            messageId: persisted.id,
            activityAt: persisted.createdAt,
          );
        }
        if (persisted.runId case final runId?) {
          await (_db.update(
            _db.agentRuns,
          )..where((t) => t.id.equals(runId))).write(
            AgentRunsCompanion(
              currentMessageId: Value(persisted.id),
              activeToolCallId: const Value(null),
            ),
          );
        }
      });
      return persisted;
    });
  }

  /// 落库助手消息的最终内容（流式结束后调用一次；流式中间态不写入 FTS5 避免高频写放大）。
  Future<void> updateMessage({
    required String messageId,
    required List<MessagePart> parts,
    required MessageStatus status,
    int? thinkingDurationMs,
  }) {
    return _guard('更新消息失败', () async {
      await _db.transaction(() async {
        final existing = await (_db.select(
          _db.messages,
        )..where((t) => t.id.equals(messageId))).getSingleOrNull();
        if (existing == null) return;
        final conv =
            await (_db.select(_db.conversations)
                  ..where((t) => t.id.equals(existing.conversationId)))
                .getSingleOrNull();
        final effectiveWasTemporary =
            existing.wasTemporary || (conv?.isTemporary ?? false);
        await (_db.update(
          _db.messages,
        )..where((t) => t.id.equals(messageId))).write(
          MessagesCompanion(
            partsJson: Value(encodeMessageParts(parts)),
            status: Value(status),
            thinkingDurationMs: Value(thinkingDurationMs),
            wasTemporary: effectiveWasTemporary && !existing.wasTemporary
                ? const Value(true)
                : const Value.absent(),
          ),
        );
        if (status == MessageStatus.streaming) return;
        await upsertMessageSearchFts(
          _db,
          messageId: existing.id,
          conversationId: existing.conversationId,
          role: existing.role,
          status: status,
          parts: parts,
          wasTemporary: effectiveWasTemporary,
        );
        await _bumpDigestSourceVersionTx(
          existing.conversationId,
          updatedAt: status == MessageStatus.completed ? DateTime.now() : null,
        );
        if (!effectiveWasTemporary &&
            status == MessageStatus.completed &&
            (existing.role == ChatRole.user ||
                existing.role == ChatRole.assistant) &&
            extractIndexableMessageText(
              role: existing.role,
              status: status,
              parts: parts,
            ).trim().isNotEmpty) {
          await _markConsolidationPendingIfEnabledTx(
            conversationId: existing.conversationId,
            messageId: existing.id,
            activityAt: DateTime.now(),
          );
        }
      });
    });
  }

  /// 消息落库事务内检查自动记忆整理开关，若启用则同步持久化待整理水位与空闲到期时间。
  Future<void> _markConsolidationPendingIfEnabledTx({
    required String conversationId,
    required String messageId,
    required DateTime activityAt,
  }) async {
    final configRow = await (_db.select(
      _db.personalizationConfigs,
    )..where((t) => t.id.equals('global'))).getSingleOrNull();
    var idleMinutes = const DreamingConfig().idleMinutes;
    if (configRow != null && configRow.payloadJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(configRow.payloadJson);
        if (decoded is Map<String, dynamic>) {
          final settings = GlobalPersonalizationSettings.fromJson(decoded);
          if (!settings.personalizationEnabled ||
              !settings.memoryEnabled ||
              settings.memoryWriteDisabled ||
              settings.dreaming.updateMode == MemoryUpdateMode.explicitOnly) {
            return;
          }
          idleMinutes = settings.dreaming.idleMinutes;
        }
      } on FormatException {
        // 配置损坏时沿用默认空闲阈值，由调度器执行前再次复核策略。
      }
    }
    await MemoryConsolidationRepository.markConversationPendingTx(
      _db,
      conversationId: conversationId,
      lastMessageId: messageId,
      activityAt: activityAt,
      dueAt: activityAt.add(Duration(minutes: idleMinutes)),
    );
  }

  /// 软打断发生在尚未产出任何可见内容前时，删除空流式占位消息并回退分支指针，
  /// 避免对话列表与分支树留下空壳助手气泡。
  Future<void> discardEmptyStreamingMessage({
    required String messageId,
    required String conversationId,
    required String? previousMessageId,
    String? runId,
  }) {
    return _guard('清理空流式消息失败', () async {
      await _db.transaction(() async {
        final existing = await (_db.select(
          _db.messages,
        )..where((t) => t.id.equals(messageId))).getSingleOrNull();
        if (existing == null || existing.status != MessageStatus.streaming) {
          return;
        }
        await (_db.delete(
          _db.messages,
        )..where((t) => t.id.equals(messageId))).go();
        await (_db.delete(
          _db.conversationBranches,
        )..where((t) => t.rootMessageId.equals(messageId))).go();
        await (_db.update(_db.conversations)..where(
              (t) =>
                  t.id.equals(conversationId) &
                  t.currentMessageId.equals(messageId),
            ))
            .write(
              ConversationsCompanion(
                currentMessageId: Value(previousMessageId),
              ),
            );
        await _bumpDigestSourceVersionTx(conversationId);
        if (runId != null) {
          await (_db.update(_db.agentRuns)..where(
                (t) =>
                    t.id.equals(runId) & t.currentMessageId.equals(messageId),
              ))
              .write(
                AgentRunsCompanion(currentMessageId: Value(previousMessageId)),
              );
        }
      });
    });
  }

  /// 响应收口与整轮调用原子保存；重启不依赖尚未派发调用的内存缓冲。
  Future<void> completeToolTurn({
    required String messageId,
    required String runId,
    required List<MessagePart> parts,
    required List<ToolCallRecord> calls,
    int? thinkingDurationMs,
  }) => _guard(
    '保存模型响应失败',
    () => _db.transaction(() async {
      await updateMessage(
        messageId: messageId,
        parts: parts,
        status: MessageStatus.completed,
        thinkingDurationMs: thinkingDurationMs,
      );
      for (final call in calls) {
        await _db.into(_db.toolCalls).insert(toolCallCompanion(call));
      }
      await (_db.update(_db.agentRuns)..where((t) => t.id.equals(runId))).write(
        AgentRunsCompanion(currentMessageId: Value(messageId)),
      );
    }),
  );

  /// 装配上下文用的工具记录：消息里的 ToolCallPart/ToolResultPart 只存记录 id，
  /// 参数与结果按 id 批量读回。缺失的 id 不出现在结果里。
  Future<Map<String, ToolCallRecord>> toolCallsByIds(Iterable<String> ids) {
    final wanted = ids.toSet();
    if (wanted.isEmpty) return Future.value(const {});
    return _guard('读取工具记录失败', () async {
      final rows = await (_db.select(
        _db.toolCalls,
      )..where((t) => t.id.isIn(wanted))).get();
      return {for (final row in rows) row.id: toolCallFromRow(row)};
    });
  }

  /// 工具结果与结果消息在同一事务提交（design 第五部分 §3.3）。
  ///
  /// 事务内完成：结果消息落库、记录回填 resultMessageId、会话当前位置前移与概览版本递增，
  /// 避免「结果已记、消息缺失」或反过来的中间态。
  Future<ToolCallRecord> saveToolResult({
    required String toolCallId,
    required ChatMessage message,
  }) {
    return _guard('保存工具结果失败', () async {
      await _db.transaction(() async {
        final effectiveWasTemporary = await _resolveEffectiveWasTemporaryTx(
          message,
        );
        final persisted = await _resolveAndPersistBranchTx(
          message.copyWith(wasTemporary: effectiveWasTemporary),
        );
        await _db.into(_db.messages).insert(messageCompanion(persisted));
        await upsertMessageSearchFts(
          _db,
          messageId: persisted.id,
          conversationId: persisted.conversationId,
          role: persisted.role,
          status: persisted.status,
          parts: persisted.parts,
          wasTemporary: effectiveWasTemporary,
        );
        final changed =
            await (_db.update(
              _db.toolCalls,
            )..where((t) => t.id.equals(toolCallId))).write(
              ToolCallsCompanion(resultMessageId: Value(persisted.id)),
            );
        if (changed == 0) {
          throw const UnknownFailure('工具记录不存在');
        }
        await (_db.update(
          _db.conversations,
        )..where((t) => t.id.equals(persisted.conversationId))).write(
          ConversationsCompanion.custom(
            currentMessageId: Variable<String>(persisted.id),
            updatedAt: Variable<DateTime>(persisted.createdAt),
            digestSourceVersion:
                _db.conversations.digestSourceVersion + const Constant(1),
          ),
        );
        await _invalidateConversationDigestTx(persisted.conversationId);
        if (!effectiveWasTemporary &&
            persisted.status == MessageStatus.completed &&
            (persisted.role == ChatRole.user ||
                persisted.role == ChatRole.assistant) &&
            persisted.text.trim().isNotEmpty) {
          await _markConsolidationPendingIfEnabledTx(
            conversationId: persisted.conversationId,
            messageId: persisted.id,
            activityAt: persisted.createdAt,
          );
        }
        if (persisted.runId case final runId?) {
          await (_db.update(
            _db.agentRuns,
          )..where((t) => t.id.equals(runId))).write(
            AgentRunsCompanion(
              currentMessageId: Value(persisted.id),
              activeToolCallId: const Value(null),
            ),
          );
        }
      });
      final stored = await toolCallsByIds([toolCallId]);
      final record = stored[toolCallId];
      if (record == null) throw const UnknownFailure('工具记录不存在');
      return record;
    });
  }

  /// 把当前分支指针移到指定消息（分支切换与重新生成的落点）。
  ///
  /// 同事务递增 `digestSourceVersion`、失效 `conversation_digests` 并更新会话活跃时间 `updatedAt`；
  /// [touchUpdatedAt] 参数保留以兼容既有调用方签名。
  Future<void> setCurrentMessage(
    String conversationId,
    String messageId, {
    bool touchUpdatedAt = true,
  }) {
    return _guard('切换分支失败', () async {
      await _db.transaction(() async {
        await (_db.update(
          _db.conversations,
        )..where((t) => t.id.equals(conversationId))).write(
          ConversationsCompanion.custom(
            currentMessageId: Variable<String>(messageId),
            updatedAt: Variable<DateTime>(DateTime.now()),
            digestSourceVersion:
                _db.conversations.digestSourceVersion + const Constant(1),
          ),
        );
        await _invalidateConversationDigestTx(conversationId);
      });
    });
  }

  // --- 附件 ---

  Future<void> saveAttachment(Attachment attachment) {
    return _guard('保存附件失败', () async {
      String? projectId = attachment.projectId;
      if (attachment.conversationId case final conversationId?) {
        final owner = await (_db.select(
          _db.conversations,
        )..where((t) => t.id.equals(conversationId))).getSingleOrNull();
        if (owner == null) throw const OperationFailure('附件所属会话已不存在');
        if (projectId != null && projectId != owner.projectId) {
          throw const OperationFailure('附件不属于当前项目');
        }
        projectId = owner.projectId;
      } else if (projectId == null) {
        throw const OperationFailure('附件需要所属会话或项目');
      }
      await _db
          .into(_db.attachments)
          .insertOnConflictUpdate(
            attachmentCompanion(attachment)
                .copyWith(projectId: Value(projectId)),
          );
    });
  }

  /// 更新附件的文本抽取结果（S2 的 PDF/DOCX 抽取落库）。

  Future<List<Attachment>> attachmentsFor(String conversationId) =>
      _availableAttachmentsFor(conversationId);

  /// 项目资料不随来源会话消失；上下文仍只解析当前消息树中的引用。
  Future<List<Attachment>> _availableAttachmentsFor(String conversationId) =>
      _guard('读取会话资料失败', () async {
        final owner = await (_db.select(
          _db.conversations,
        )..where((t) => t.id.equals(conversationId))).getSingleOrNull();
        if (owner == null) throw const OperationFailure('会话已不存在');
        final query = _db.select(_db.attachments)
          ..where(
            (t) =>
                t.conversationId.equals(conversationId) |
                (owner.projectId == null
                    ? const Constant(false)
                    : t.projectId.equals(owner.projectId!)),
          );
        return (await query.get()).map(attachmentFromRow).toList();
      });

  /// 记录文档抽取结果：成功的文本路径或失败原因（二者互斥）。
  Future<void> updateAttachmentExtraction(
    String attachmentId, {
    String? extractedTextPath,
    String? error,
  }) {
    return _guard('保存附件抽取结果失败', () async {
      await (_db.update(
        _db.attachments,
      )..where((t) => t.id.equals(attachmentId))).write(
        AttachmentsCompanion(
          extractedTextPath: Value(extractedTextPath),
          extractionError: Value(extractedTextPath == null ? error : null),
        ),
      );
    });
  }

  // --- 内部 ---

  Selectable<TypedResult> _threadQuery(String conversationId) {
    // 联表订阅跟踪两张表；left join 保留尚无消息的会话。
    // model_requests 仅取 id 与 usage_json，避免拉取与跨 isolate 传输大体积 context_json。
    return _db.select(_db.conversations).join([
        leftOuterJoin(
          _db.messages,
          _db.messages.conversationId.equalsExp(_db.conversations.id),
        ),
        leftOuterJoin(
          _db.modelRequests,
          _db.modelRequests.assistantMessageId.equalsExp(_db.messages.id),
          useColumns: false,
        ),
      ])
      ..addColumns([_db.modelRequests.id, _db.modelRequests.usageJson])
      ..where(_db.conversations.id.equals(conversationId))
      ..orderBy([OrderingTerm.asc(_db.messages.createdAt)]);
  }

  ConversationThread? _threadFromRows(List<TypedResult> rows) {
    if (rows.isEmpty) return null;
    return _buildThread(rows.first.readTable(_db.conversations), [
      for (final row in rows)
        if (row.readTableOrNull(_db.messages) case final message?)
          messageFromRowWithUsage(
            message,
            requestId: row.read(_db.modelRequests.id),
            usageJson: row.read(_db.modelRequests.usageJson),
          ),
    ]);
  }

  ConversationThread _buildThread(
    ConversationRow row,
    List<ChatMessage> messages, {
    Conversation? conversation,
  }) {
    return ConversationThread(
      conversation: conversation ?? conversationFromRow(row),
      messages: messages,
      branch: _resolveActiveBranch(messages, row.currentMessageId),
      currentMessageId: row.currentMessageId,
    );
  }

  static List<ChatMessage> _resolveActiveBranch(
    List<ChatMessage> messages,
    String? currentMessageId,
  ) {
    if (currentMessageId == null || messages.isEmpty) return const [];
    final byId = {for (final message in messages) message.id: message};
    final reversedBranch = <ChatMessage>[];
    String? cursor = currentMessageId;
    final seen = <String>{};
    while (cursor != null && seen.add(cursor)) {
      final message = byId[cursor];
      if (message == null) break;
      reversedBranch.add(message);
      cursor = message.parentId;
    }
    return reversedBranch.reversed.toList(growable: false);
  }

  static String defaultTitleForMessage(ChatMessage message) {
    if (message.wasTemporary) return neutralTemporaryConversationTitle;
    return _rawTitleExcerptForMessage(message);
  }

  static String _rawTitleExcerptForMessage(ChatMessage message) {
    final text = message.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (text.isEmpty) return '新会话';
    final runes = text.runes.toList();
    return runes.length <= 30
        ? text
        : '${String.fromCharCodes(runes.take(30))}…';
  }

  Future<T> _guard<T>(String message, Future<T> Function() action) async {
    try {
      return await action();
    } on Failure {
      rethrow;
    } on Exception catch (e, st) {
      AppLogger.error('$message (${e.runtimeType})', null, st);
      throw StorageFailure(message, cause: e);
    }
  }
}

extension ProjectConversations on ConversationRepository {
  Stream<List<Conversation>> watchStandaloneConversations() =>
      watchConversations().map(
        (items) => [
          for (final item in items)
            if (item.projectId == null) item,
        ],
      );

  Stream<List<Conversation>> watchProjectConversations(String projectId) =>
      _watchConversations((t) => t.projectId.equals(projectId));

  Future<Conversation> createProjectConversation(
    String projectId, {
    String title = '新会话',
    PermissionSelection permissions = const PermissionSelection(),
    ConversationMode conversationMode = ConversationMode.agent,
    String? assistantId,
    ModelSelection? modelSelectionOverride,
    bool isTemporary = false,
    SessionContextPolicy sessionContextPolicy = const SessionContextPolicy(),
  }) => _createConversation(
    projectId: projectId,
    title: title,
    permissions: permissions,
    conversationMode: conversationMode,
    assistantId: assistantId,
    modelSelectionOverride: modelSelectionOverride,
    isTemporary: isTemporary,
    sessionContextPolicy: sessionContextPolicy,
  );

  Future<List<Attachment>> availableAttachmentsFor(String conversationId) =>
      attachmentsFor(conversationId);
}

extension ConversationWorkingDirectoryX on ConversationRepository {
  /// 保存会话自定义工作目录（cwd）；传 null 恢复默认工作区目录。
  Future<void> setWorkingDirectory(String id, String? workingDirectory) =>
      _guard('保存会话工作目录失败', () async {
        final changed =
            await (_db.update(
              _db.conversations,
            )..where((t) => t.id.equals(id))).write(
              ConversationsCompanion(workingDirectory: Value(workingDirectory)),
            );
        if (changed == 0) throw const OperationFailure('会话已不存在');
      });
}

@Riverpod(keepAlive: true)
Future<ConversationRepository> conversationRepository(Ref ref) async {
  final database = await ref.watch(appDatabaseProvider.future);
  final storage = await ref.watch(attachmentStorageProvider.future);
  return ConversationRepository(
    database,
    attachments: storage,
    workspaces: await ref.watch(workspaceRepositoryProvider.future),
  );
}

class _CachedThreadMessage {
  const _CachedThreadMessage({
    required this.row,
    required this.requestId,
    required this.usageJson,
    required this.message,
  });

  final MessageRow row;
  final String? requestId;
  final String? usageJson;
  final ChatMessage message;
}
