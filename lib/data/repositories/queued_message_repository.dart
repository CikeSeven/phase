import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../core/utils/id.dart';
import '../../core/utils/logger.dart';
import '../../features/chat/chat_message_queue.dart';
import '../datasources/local/app_database.dart';
import '../datasources/local/conversation_search_fts.dart';
import '../models/attachment.dart';
import '../models/chat_message.dart';
import '../models/conversation_branch.dart';
import '../models/message_part.dart';
import '../models/writing_block.dart';
import 'row_mappers.dart';

part 'queued_message_repository.g.dart';

/// 持久化待发/引导消息队列仓储（对应 Drift `queued_chat_messages` 表）。
///
/// 职责边界：
/// - 持久化入队与 Steer 条目（含 `branchId`、客户端幂等 `id` 与独立 `frozenDraftSnapshotJson`）；
/// - 重启恢复时强制将全部遗留队列置 `paused = true` 并降级未送出 `steering` 为 `queue`（绝不静默发包）；
/// - 消费时在同一 SQLite 事务内执行「幂等写入 `messages` + 删除 `queued_chat_messages`」，杜绝重复发送。
class QueuedMessageRepository {
  QueuedMessageRepository(this._db);

  final AppDatabase _db;

  Future<void> upsert(
    QueuedChatMessage item, {
    int position = 0,
    bool paused = false,
  }) {
    return _guard('保存排队消息失败', () async {
      await _db
          .into(_db.queuedChatMessages)
          .insertOnConflictUpdate(
            QueuedChatMessagesCompanion(
              id: Value(item.id),
              conversationId: Value(item.conversationId),
              branchId: Value(item.branchId),
              kind: Value(item.kind.name),
              content: Value(item.text),
              attachmentIdsJson: Value(_encodeAttachments(item.attachments)),
              frozenDraftSnapshotJson: Value(
                FrozenWritingDraftSnapshot.encodeNullable(
                  item.frozenDraftSnapshot,
                ),
              ),
              position: Value(position),
              paused: Value(paused),
              createdAt: Value(item.createdAt),
            ),
          );
    });
  }

  /// 全量同步某会话在内存中的最新队列快照到 SQLite（保持顺序与 `paused` 标记一致）。
  ///
  /// [preserveIds] 为当前已出队但尚未提交消费事务的在途条目 ID，同步时严禁提前删除，
  /// 保证应用在落库提交前崩溃也能通过重启恢复找回。
  Future<void> syncConversation(
    String conversationId,
    ConversationMessageQueueState state, {
    Set<String> preserveIds = const {},
  }) {
    return _guard('同步会话队列失败', () async {
      await _db.transaction(() async {
        await (_db.delete(_db.queuedChatMessages)..where(
              (t) => preserveIds.isEmpty
                  ? t.conversationId.equals(conversationId)
                  : t.conversationId.equals(conversationId) &
                        t.id.isNotIn(preserveIds),
            ))
            .go();
        var pos = 0;
        for (final item in state.pendingSteers) {
          await _db
              .into(_db.queuedChatMessages)
              .insert(
                QueuedChatMessagesCompanion(
                  id: Value(item.id),
                  conversationId: Value(item.conversationId),
                  branchId: Value(item.branchId),
                  kind: const Value('steering'),
                  content: Value(item.text),
                  attachmentIdsJson: Value(
                    _encodeAttachments(item.attachments),
                  ),
                  frozenDraftSnapshotJson: Value(
                    FrozenWritingDraftSnapshot.encodeNullable(
                      item.frozenDraftSnapshot,
                    ),
                  ),
                  position: Value(pos++),
                  paused: Value(state.paused),
                  createdAt: Value(item.createdAt),
                ),
                mode: InsertMode.insertOrReplace,
              );
        }
        for (final item in state.queuedMessages) {
          await _db
              .into(_db.queuedChatMessages)
              .insert(
                QueuedChatMessagesCompanion(
                  id: Value(item.id),
                  conversationId: Value(item.conversationId),
                  branchId: Value(item.branchId),
                  kind: const Value('queue'),
                  content: Value(item.text),
                  attachmentIdsJson: Value(
                    _encodeAttachments(item.attachments),
                  ),
                  frozenDraftSnapshotJson: Value(
                    FrozenWritingDraftSnapshot.encodeNullable(
                      item.frozenDraftSnapshot,
                    ),
                  ),
                  position: Value(pos++),
                  paused: Value(state.paused),
                  createdAt: Value(item.createdAt),
                ),
                mode: InsertMode.insertOrReplace,
              );
        }
      });
    });
  }

  Future<void> deleteById(String id) {
    return _guard('删除排队消息失败', () async {
      await (_db.delete(
        _db.queuedChatMessages,
      )..where((t) => t.id.equals(id))).go();
    });
  }

  Future<void> deleteConversation(
    String conversationId, {
    Set<String> preserveIds = const {},
  }) {
    return _guard('清理会话排队消息失败', () async {
      await (_db.delete(_db.queuedChatMessages)..where(
            (t) => preserveIds.isEmpty
                ? t.conversationId.equals(conversationId)
                : t.conversationId.equals(conversationId) &
                      t.id.isNotIn(preserveIds),
          ))
          .go();
    });
  }

  /// 应用重启恢复：读取全部未消费排队消息，将遗留 `steering` 降为 `queue`，并统一强制 `paused = true`。
  Future<Map<String, ConversationMessageQueueState>>
  loadAllForRestartRecovery() {
    return _guard('恢复持久化消息队列失败', () async {
      return _db.transaction(() async {
        final rows =
            await (_db.select(_db.queuedChatMessages)..orderBy([
                  (t) => OrderingTerm.asc(t.position),
                  (t) => OrderingTerm.asc(t.createdAt),
                ]))
                .get();
        if (rows.isEmpty) return const {};

        // 统一强制落库 paused = true、kind = 'queue'，保证再次重启亦不会静默发包
        await _db
            .update(_db.queuedChatMessages)
            .write(
              const QueuedChatMessagesCompanion(
                kind: Value('queue'),
                paused: Value(true),
              ),
            );

        final grouped = <String, List<QueuedChatMessage>>{};
        for (final row in rows) {
          grouped
              .putIfAbsent(row.conversationId, () => [])
              .add(_fromRow(row, forceQueue: true));
        }
        return {
          for (final entry in grouped.entries)
            entry.key: ConversationMessageQueueState(
              pendingSteers: const [],
              queuedMessages: List.unmodifiable(entry.value),
              paused: true,
            ),
        };
      });
    });
  }

  /// 原子防重消费：在同一 SQLite 事务内幂等写入 `messages`（以 `queued.id` 为消息 ID 防重）
  /// 并删除 `queued_chat_messages` 行，同时刷新会话 `currentMessageId` 及可选 `agent_runs.current_message_id`。
  ///
  /// 返回 `inserted == true` 表示首次写入；若已存在同 ID 消息则仅清理残留队列行，避免重复发送。
  Future<({ChatMessage message, bool inserted})> consumeAndPersistMessageTx({
    required QueuedChatMessage queued,
    required String? parentId,
    required List<MessagePart> parts,
    String? runId,
    bool verifyBranch = true,
  }) {
    return _guard('原子消费排队消息失败', () async {
      return _db.transaction(() async {
        final existing = await (_db.select(
          _db.messages,
        )..where((t) => t.id.equals(queued.id))).getSingleOrNull();
        if (existing != null) {
          await (_db.delete(
            _db.queuedChatMessages,
          )..where((t) => t.id.equals(queued.id))).go();
          return (message: messageFromRow(existing), inserted: false);
        }

        // 校验会话当前末尾指针与父消息持久分支 ID（禁止将原分支的排队消息与冻结草稿误投到已切换的分支）。
        if (verifyBranch) {
          final convRow =
              await (_db.select(_db.conversations)
                    ..where((t) => t.id.equals(queued.conversationId)))
                  .getSingleOrNull();
          if (convRow == null) {
            throw const OperationFailure('会话已不存在');
          }
          if (convRow.currentMessageId != parentId) {
            throw const OperationFailure('当前分支已切换或会话进度已变化，已暂停发送');
          }
        }
        var resolvedBranchId = queued.branchId;
        if (parentId != null) {
          final parentRow = await (_db.select(
            _db.messages,
          )..where((t) => t.id.equals(parentId))).getSingleOrNull();
          if (parentRow != null) {
            if (verifyBranch && parentRow.branchId != queued.branchId) {
              throw const OperationFailure('当前分支与待发送消息所属分支不一致，已暂停发送');
            }
            resolvedBranchId = parentRow.branchId;
          }
        } else if (verifyBranch && queued.branchId != kRootBranchId) {
          throw const OperationFailure('当前分支与待发送消息所属分支不一致，已暂停发送');
        }
        final now = DateTime.now();
        // 若 parentId 下已存在兄弟消息（如重生成回退后先消费了引导消息），分配独立兄弟分支并写入血缘表，
        // 保持与 ConversationRepository._resolveAndPersistBranchTx 相同的持久分支不变量。
        final existingSiblingQuery = _db.select(_db.messages)
          ..where((t) {
            final sameConv = t.conversationId.equals(queued.conversationId);
            final sameParent = parentId == null
                ? t.parentId.isNull()
                : t.parentId.equals(parentId);
            return sameConv & sameParent;
          })
          ..limit(1);
        final hasSibling = (await existingSiblingQuery.get()).isNotEmpty;
        if (hasSibling) {
          final parentBranchId = resolvedBranchId;
          final newBranchId = generateId();
          await _db
              .into(_db.conversationBranches)
              .insert(
                ConversationBranchesCompanion.insert(
                  id: newBranchId,
                  conversationId: queued.conversationId,
                  parentBranchId: Value(parentBranchId),
                  forkAfterMessageId: Value(parentId),
                  rootMessageId: Value(queued.id),
                  createdAt: now,
                ),
              );
          resolvedBranchId = newBranchId;
        }
        final message = ChatMessage(
          id: queued.id,
          conversationId: queued.conversationId,
          parentId: parentId,
          branchId: resolvedBranchId,
          role: ChatRole.user,
          status: MessageStatus.completed,
          parts: parts,
          createdAt: now,
        );
        await _db.into(_db.messages).insert(messageCompanion(message));
        await upsertMessageSearchFts(
          _db,
          messageId: message.id,
          conversationId: message.conversationId,
          role: message.role,
          status: message.status,
          parts: message.parts,
        );
        await (_db.update(
          _db.conversations,
        )..where((t) => t.id.equals(queued.conversationId))).write(
          ConversationsCompanion(
            currentMessageId: Value(message.id),
            updatedAt: Value(now),
          ),
        );
        if (runId != null) {
          await (_db.update(_db.agentRuns)..where((t) => t.id.equals(runId)))
              .write(AgentRunsCompanion(currentMessageId: Value(message.id)));
        }
        await (_db.delete(
          _db.queuedChatMessages,
        )..where((t) => t.id.equals(queued.id))).go();
        return (message: message, inserted: true);
      });
    });
  }

  QueuedChatMessage _fromRow(
    QueuedChatMessageRow row, {
    bool forceQueue = false,
  }) {
    final attachments = _decodeAttachments(row.attachmentIdsJson);
    return QueuedChatMessage(
      id: row.id,
      conversationId: row.conversationId,
      branchId: row.branchId.isEmpty ? kRootBranchId : row.branchId,
      text: row.content,
      attachments: attachments,
      createdAt: row.createdAt,
      kind: forceQueue || row.kind != 'steering'
          ? QueuedMessageKind.queue
          : QueuedMessageKind.steering,
      frozenDraftSnapshot: FrozenWritingDraftSnapshot.decodeNullable(
        row.frozenDraftSnapshotJson,
      ),
    );
  }

  static String _encodeAttachments(List<Attachment> attachments) {
    if (attachments.isEmpty) return '[]';
    return jsonEncode([
      for (final a in attachments)
        {
          'id': a.id,
          if (a.conversationId != null) 'conversationId': a.conversationId,
          if (a.projectId != null) 'projectId': a.projectId,
          'kind': a.kind.name,
          'name': a.name,
          'mimeType': a.mimeType,
          'size': a.size,
          'localPath': a.localPath,
          'createdAt': a.createdAt.toIso8601String(),
          if (a.sha256 != null) 'sha256': a.sha256,
          if (a.extractedTextPath != null)
            'extractedTextPath': a.extractedTextPath,
          if (a.extractionError != null) 'extractionError': a.extractionError,
          if (a.width != null) 'width': a.width,
          if (a.height != null) 'height': a.height,
        },
    ]);
  }

  static List<Attachment> _decodeAttachments(String raw) {
    if (raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final result = <Attachment>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final id = map['id'] as String?;
        final name = map['name'] as String?;
        final mimeType = map['mimeType'] as String?;
        final localPath = map['localPath'] as String?;
        if (id == null ||
            name == null ||
            mimeType == null ||
            localPath == null) {
          continue;
        }
        result.add(
          Attachment(
            id: id,
            conversationId: map['conversationId'] as String?,
            projectId: map['projectId'] as String?,
            kind: attachmentKindFromName(map['kind'] as String? ?? 'file'),
            name: name,
            mimeType: mimeType,
            size: (map['size'] as num?)?.toInt() ?? 0,
            localPath: localPath,
            createdAt:
                DateTime.tryParse(map['createdAt'] as String? ?? '') ??
                DateTime.now(),
            sha256: map['sha256'] as String?,
            extractedTextPath: map['extractedTextPath'] as String?,
            extractionError: map['extractionError'] as String?,
            width: (map['width'] as num?)?.toInt(),
            height: (map['height'] as num?)?.toInt(),
          ),
        );
      }
      return result;
    } on Object {
      return const [];
    }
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

@Riverpod(keepAlive: true)
Future<QueuedMessageRepository> queuedMessageRepository(Ref ref) async {
  final db = await ref.watch(appDatabaseProvider.future);
  return QueuedMessageRepository(db);
}
