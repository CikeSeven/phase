import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../core/utils/logger.dart';
import '../../features/chat/branch_lineage.dart';
import '../datasources/local/app_database.dart';
import '../models/conversation_branch.dart';
import '../models/writing_block.dart';

part 'writing_block_repository.g.dart';

/// 可编辑文案块状态仓储（持久化于 `writing_block_states` 表，按持久化分支血缘继承并 Copy-on-Write 隔离）。
///
/// 职责边界：
/// - 输入：会话 ID、分支 ID、消息 ID、块 ID 与 [WritingBlockStateRecord]
/// - 输出：按 `(messageId, blockId)` 键控的状态流或查询结果（严格隔离跨消息同名 `blockId`）
/// - 副作用：读写 SQLite `writing_block_states` 表，冲突检测时保留本地手改稿不覆写
class WritingBlockRepository {
  WritingBlockRepository(this._db);

  final AppDatabase _db;

  /// 会话内存索引键：严格包含 `messageId` 与 `blockId`，防止跨消息重复 `blockId` 冲突。
  static String stateMapKey({
    required String messageId,
    required String blockId,
  }) => '$messageId::$blockId';

  Future<List<String>> _resolveAncestorChain(
    String conversationId,
    String branchId,
  ) async {
    if (branchId.isEmpty) return const [kRootBranchId];
    final rows = await (_db.select(
      _db.conversationBranches,
    )..where((t) => t.conversationId.equals(conversationId))).get();
    final lineage = BranchLineage([
      for (final row in rows)
        ConversationBranch(
          id: row.id,
          conversationId: row.conversationId,
          parentBranchId: row.parentBranchId,
          forkAfterMessageId: row.forkAfterMessageId,
          rootMessageId: row.rootMessageId,
          createdAt: row.createdAt,
        ),
    ]);
    return lineage.ancestorChain(branchId);
  }

  /// 监听当前分支下全部文案块状态（沿分支祖先链就近继承，key 为 `$messageId::$blockId`）。
  Stream<Map<String, WritingBlockStateRecord>> watchByConversation(
    String conversationId, {
    String branchId = kRootBranchId,
  }) async* {
    final chain = await _resolveAncestorChain(conversationId, branchId);
    final query = _db.select(_db.writingBlockStates)
      ..where(
        (t) => t.conversationId.equals(conversationId) & t.branchId.isIn(chain),
      )
      ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]);

    yield* query.watch().map((rows) => _mergeRowsByChain(rows, chain));
  }

  /// 查询当前分支下全部文案块状态（沿分支祖先链就近合并）。
  Future<Map<String, WritingBlockStateRecord>> listByConversation(
    String conversationId, {
    String branchId = kRootBranchId,
  }) {
    return _guard('读取文案块状态失败', () async {
      final chain = await _resolveAncestorChain(conversationId, branchId);
      final rows =
          await (_db.select(_db.writingBlockStates)
                ..where(
                  (t) =>
                      t.conversationId.equals(conversationId) &
                      t.branchId.isIn(chain),
                )
                ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]))
              .get();
      return _mergeRowsByChain(rows, chain);
    });
  }

  /// 按祖先链查找单个文案块在当前分支生效的记录。
  Future<WritingBlockStateRecord?> getByBlock({
    required String conversationId,
    required String messageId,
    required String blockId,
    String branchId = kRootBranchId,
  }) {
    return _guard('读取文案块记录失败', () async {
      final chain = await _resolveAncestorChain(conversationId, branchId);
      for (final scope in chain) {
        final id = WritingBlockStateRecord.recordId(
          conversationId: conversationId,
          branchId: scope,
          messageId: messageId,
          blockId: blockId,
        );
        final row = await (_db.select(
          _db.writingBlockStates,
        )..where((t) => t.id.equals(id))).getSingleOrNull();
        if (row != null) return _fromRow(row);
      }
      return null;
    });
  }

  /// Copy-on-Write 写入：若源记录归属祖先分支，自动复制写入目标 `branchId`，不篡改父/兄弟分支。
  Future<WritingBlockStateRecord> upsertOnBranch(
    WritingBlockStateRecord record, {
    required String targetBranchId,
  }) {
    return _guard('保存文案块状态失败', () async {
      final normalized = record.copyWith(
        id: WritingBlockStateRecord.recordId(
          conversationId: record.conversationId,
          branchId: targetBranchId,
          messageId: record.messageId,
          blockId: record.blockId,
        ),
        branchId: targetBranchId,
        updatedAt: DateTime.now(),
      );
      await _db
          .into(_db.writingBlockStates)
          .insertOnConflictUpdate(_toCompanion(normalized));
      return normalized;
    });
  }

  /// 保存用户本地手改草稿（Copy-on-Write 到当前分支）。
  Future<WritingBlockStateRecord> saveLocalDraft({
    required String conversationId,
    required String branchId,
    required String messageId,
    required String blockId,
    required String draftId,
    required String originalContent,
    required String localDraftText,
    String? baseVersionId,
  }) {
    return _guard('保存本地草稿失败', () async {
      return _db.transaction(() async {
        final existing = await getByBlock(
          conversationId: conversationId,
          messageId: messageId,
          blockId: blockId,
          branchId: branchId,
        );
        final now = DateTime.now();
        final base =
            existing ??
            WritingBlockStateRecord(
              id: WritingBlockStateRecord.recordId(
                conversationId: conversationId,
                branchId: branchId,
                messageId: messageId,
                blockId: blockId,
              ),
              conversationId: conversationId,
              messageId: messageId,
              branchId: branchId,
              draftId: draftId,
              blockId: blockId,
              versions: [
                WritingBlockVersion(
                  versionId: 'v1',
                  source: WritingBlockVersionSource.assistant,
                  content: originalContent,
                  createdAt: now,
                ),
              ],
              activeVersionId: 'v1',
              updatedAt: now,
            );
        final activeContent = base.activeVersion?.content ?? originalContent;
        final isSameAsActive = localDraftText == activeContent;
        final updated = base.copyWith(
          localDraftText: isSameAsActive ? null : localDraftText,
          clearLocalDraft: isSameAsActive,
          localDraftBaseVersionId: isSameAsActive
              ? null
              : (baseVersionId ?? base.activeVersionId),
          clearLocalDraftBase: isSameAsActive,
          updatedAt: now,
        );
        return upsertOnBranch(updated, targetBranchId: branchId);
      });
    });
  }

  /// 切换当前查看/编辑的选中版本（零模型请求）。
  Future<WritingBlockStateRecord?> switchActiveVersion({
    required String conversationId,
    required String branchId,
    required String messageId,
    required String blockId,
    required String versionId,
    bool clearLocalDraft = true,
  }) {
    return _guard('切换文案版本失败', () async {
      return _db.transaction(() async {
        final existing = await getByBlock(
          conversationId: conversationId,
          messageId: messageId,
          blockId: blockId,
          branchId: branchId,
        );
        if (existing == null) return null;
        if (!existing.versions.any((v) => v.versionId == versionId)) {
          return existing;
        }
        final updated = existing.copyWith(
          activeVersionId: versionId,
          clearLocalDraft: clearLocalDraft,
          clearLocalDraftBase: clearLocalDraft,
          clearConflictPending: existing.conflictPendingVersionId == versionId,
          updatedAt: DateTime.now(),
        );
        return upsertOnBranch(updated, targetBranchId: branchId);
      });
    });
  }

  /// 记录 AI 润色/重写返回的新版本；若用户在生成期间并发修改了手改稿，绝不覆盖，仅挂冲突提示。
  Future<WritingBlockStateRecord> recordAssistantRevision({
    required String conversationId,
    required String branchId,
    required String messageId,
    required String blockId,
    required String draftId,
    required String originalContent,
    required String newContent,
    required WritingBlockVersionSource source,
    String? frozenBaseContent,
    String? parentVersionId,
    String? note,
  }) {
    return _guard('记录文案新版本失败', () async {
      return _db.transaction(() async {
        final existing = await getByBlock(
          conversationId: conversationId,
          messageId: messageId,
          blockId: blockId,
          branchId: branchId,
        );
        final now = DateTime.now();
        final base =
            existing ??
            WritingBlockStateRecord(
              id: WritingBlockStateRecord.recordId(
                conversationId: conversationId,
                branchId: branchId,
                messageId: messageId,
                blockId: blockId,
              ),
              conversationId: conversationId,
              messageId: messageId,
              branchId: branchId,
              draftId: draftId,
              blockId: blockId,
              versions: [
                WritingBlockVersion(
                  versionId: 'v1',
                  source: WritingBlockVersionSource.assistant,
                  content: originalContent,
                  createdAt: now,
                ),
              ],
              activeVersionId: 'v1',
              updatedAt: now,
            );

        final nextNum = base.versions.length + 1;
        final newVersionId = 'v$nextNum';
        final nextVersions = [
          ...base.versions,
          WritingBlockVersion(
            versionId: newVersionId,
            parentVersionId: parentVersionId ?? base.activeVersionId,
            source: source,
            content: newContent,
            note: note,
            createdAt: now,
          ),
        ];

        final currentDraft = base.localDraftText;
        final hasConcurrentUserEdit =
            currentDraft != null &&
            (frozenBaseContent == null || currentDraft != frozenBaseContent) &&
            currentDraft != newContent;

        final updated = hasConcurrentUserEdit
            // 并发手改保护：主体继续停留在用户手改稿，挂起新版本供用户对比抉择
            ? base.copyWith(
                versions: nextVersions,
                conflictPendingVersionId: newVersionId,
                updatedAt: now,
              )
            : base.copyWith(
                versions: nextVersions,
                activeVersionId: newVersionId,
                clearLocalDraft: true,
                clearLocalDraftBase: true,
                clearConflictPending: true,
                updatedAt: now,
              );
        return upsertOnBranch(updated, targetBranchId: branchId);
      });
    });
  }

  /// 解决并发冲突：切换为迟到的 AI 新版，或保留当前用户手改稿并清除冲突横幅。
  Future<WritingBlockStateRecord?> resolveConflict({
    required String conversationId,
    required String branchId,
    required String messageId,
    required String blockId,
    required bool adoptNewVersion,
  }) {
    return _guard('处理文案版本冲突失败', () async {
      return _db.transaction(() async {
        final existing = await getByBlock(
          conversationId: conversationId,
          messageId: messageId,
          blockId: blockId,
          branchId: branchId,
        );
        if (existing == null) return null;
        final pendingId = existing.conflictPendingVersionId;
        if (pendingId == null) return existing;
        final updated = adoptNewVersion
            ? existing.copyWith(
                activeVersionId: pendingId,
                clearLocalDraft: true,
                clearLocalDraftBase: true,
                clearConflictPending: true,
                updatedAt: DateTime.now(),
              )
            : existing.copyWith(
                clearConflictPending: true,
                updatedAt: DateTime.now(),
              );
        return upsertOnBranch(updated, targetBranchId: branchId);
      });
    });
  }

  Map<String, WritingBlockStateRecord> _mergeRowsByChain(
    List<WritingBlockStateRow> rows,
    List<String> chain,
  ) {
    final depthByBranch = <String, int>{
      for (var i = 0; i < chain.length; i++) chain[i]: i,
    };
    final bestDepth = <String, int>{};
    final map = <String, WritingBlockStateRecord>{};
    for (final row in rows) {
      final depth = depthByBranch[row.branchId];
      if (depth == null) continue;
      final key = stateMapKey(messageId: row.messageId, blockId: row.blockId);
      final current = bestDepth[key];
      if (current == null || depth < current) {
        bestDepth[key] = depth;
        map[key] = _fromRow(row);
      }
    }
    return Map.unmodifiable(map);
  }

  WritingBlockStateRecord _fromRow(WritingBlockStateRow row) {
    return WritingBlockStateRecord(
      id: row.id,
      conversationId: row.conversationId,
      messageId: row.messageId,
      branchId: row.branchId,
      draftId: row.draftId,
      blockId: row.blockId,
      versions: WritingBlockStateRecord.decodeVersions(row.versionsJson),
      activeVersionId: row.activeVersionId,
      localDraftText: row.localDraftText,
      localDraftBaseVersionId: row.localDraftBaseVersionId,
      conflictPendingVersionId: row.conflictPendingVersionId,
      updatedAt: row.updatedAt,
    );
  }

  WritingBlockStatesCompanion _toCompanion(WritingBlockStateRecord record) {
    return WritingBlockStatesCompanion(
      id: Value(record.id),
      conversationId: Value(record.conversationId),
      messageId: Value(record.messageId),
      branchId: Value(record.branchId),
      draftId: Value(record.draftId),
      blockId: Value(record.blockId),
      versionsJson: Value(
        WritingBlockStateRecord.encodeVersions(record.versions),
      ),
      activeVersionId: Value(record.activeVersionId),
      localDraftText: Value(record.localDraftText),
      localDraftBaseVersionId: Value(record.localDraftBaseVersionId),
      conflictPendingVersionId: Value(record.conflictPendingVersionId),
      updatedAt: Value(record.updatedAt),
    );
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
Future<WritingBlockRepository> writingBlockRepository(Ref ref) async {
  final database = await ref.watch(appDatabaseProvider.future);
  return WritingBlockRepository(database);
}

@riverpod
Stream<Map<String, WritingBlockStateRecord>> conversationWritingBlockStates(
  Ref ref,
  String conversationId, {
  String branchId = kRootBranchId,
}) async* {
  final repo = await ref.watch(writingBlockRepositoryProvider.future);
  yield* repo.watchByConversation(conversationId, branchId: branchId);
}
