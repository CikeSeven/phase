import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../core/utils/id.dart';
import '../datasources/local/app_database.dart';
import '../models/memory_consolidation.dart';
import '../models/token_usage.dart';

part 'memory_consolidation_repository.g.dart';

/// 异步记忆整理（Dreaming）的持久化检查点与任务队列仓储。
///
/// 职责边界：
/// - 输入：会话检查点更新、幂等整理任务入队/状态流转/审批状态更新与统计查询；
/// - 输出：持久化任务记录、待审批候选清单与按日聚合统计；
/// - 副作用：读写 `memory_consolidation_checkpoints` 与 `memory_consolidation_jobs` 表。
class MemoryConsolidationRepository {
  MemoryConsolidationRepository(this.db);

  final AppDatabase db;
  final Map<String, Future<void>> _jobDecisionLocks = {};

  /// 按任务 ID 串行执行候选审批/拒绝等状态变更，避免同一任务多条候选并发覆盖彼此决定。
  Future<T> runSerializedForJob<T>(String jobId, Future<T> Function() action) {
    final previous = _jobDecisionLocks[jobId] ?? Future<void>.value();
    final completer = Completer<void>();
    final chained = previous.then((_) => completer.future);
    _jobDecisionLocks[jobId] = chained;

    Future<T> run() async {
      try {
        await previous;
        return await action();
      } finally {
        if (!completer.isCompleted) completer.complete();
        if (identical(_jobDecisionLocks[jobId], chained)) {
          _jobDecisionLocks.remove(jobId);
        }
      }
    }

    return run();
  }

  /// 读取会话已推进的增量检查点；仅有待整理/冷却调度元数据而尚未完成过任意批次时返回 null。
  Future<MemoryConsolidationCheckpoint?> getCheckpoint(String conversationId) =>
      _guard(() async {
        final row =
            await (db.select(db.memoryConsolidationCheckpoints)
                  ..where((t) => t.conversationId.equals(conversationId)))
                .getSingleOrNull();
        if (row == null) return null;
        if (row.lastMessageId == null && row.messageCount == 0) return null;
        return _checkpointFromRow(row);
      });

  /// 读取会话的完整持久化调度与冷却状态（包含尚未推进检查点时的待整理水位、到期时间与失败冷却）。
  Future<MemoryConsolidationCheckpoint?> getScheduleState(
    String conversationId,
  ) => _guard(() async {
    final row = await (db.select(
      db.memoryConsolidationCheckpoints,
    )..where((t) => t.conversationId.equals(conversationId))).getSingleOrNull();
    return row == null ? null : _checkpointFromRow(row);
  });

  Future<void> saveCheckpoint(MemoryConsolidationCheckpoint checkpoint) =>
      _guard(() async {
        await db
            .into(db.memoryConsolidationCheckpoints)
            .insertOnConflictUpdate(
              MemoryConsolidationCheckpointsCompanion(
                conversationId: Value(checkpoint.conversationId),
                lastMessageId: Value(checkpoint.lastMessageId),
                lastMessageAt: Value(checkpoint.lastMessageAt),
                messageCount: Value(checkpoint.messageCount),
                versionHash: Value(checkpoint.versionHash),
                pendingLastMessageId: Value(checkpoint.pendingLastMessageId),
                pendingMessageCount: Value(checkpoint.pendingMessageCount),
                dueAt: Value(checkpoint.dueAt),
                lastActivityAt: Value(checkpoint.lastActivityAt),
                failedBatchHash: Value(checkpoint.failedBatchHash),
                consecutiveFailures: Value(checkpoint.consecutiveFailures),
                nextRetryAt: Value(checkpoint.nextRetryAt),
                lastFailureReason: Value(checkpoint.lastFailureReason),
                updatedAt: Value(checkpoint.updatedAt),
              ),
            );
      });

  /// 消息落库事务内原子更新待整理水位与到期时间（不依赖退出回调或进程内计时器）。
  static Future<void> markConversationPendingTx(
    AppDatabase db, {
    required String conversationId,
    required String lastMessageId,
    required DateTime activityAt,
    required DateTime dueAt,
    bool incrementPendingCount = true,
  }) async {
    final existing = await (db.select(
      db.memoryConsolidationCheckpoints,
    )..where((t) => t.conversationId.equals(conversationId))).getSingleOrNull();
    if (existing == null) {
      await db
          .into(db.memoryConsolidationCheckpoints)
          .insert(
            MemoryConsolidationCheckpointsCompanion(
              conversationId: Value(conversationId),
              lastMessageId: const Value(null),
              lastMessageAt: const Value(null),
              messageCount: const Value(0),
              versionHash: const Value(''),
              pendingLastMessageId: Value(lastMessageId),
              pendingMessageCount: Value(incrementPendingCount ? 1 : 0),
              dueAt: Value(dueAt),
              lastActivityAt: Value(activityAt),
              consecutiveFailures: const Value(0),
              updatedAt: Value(activityAt),
            ),
          );
      return;
    }
    final nextPendingCount = incrementPendingCount
        ? existing.pendingMessageCount + 1
        : existing.pendingMessageCount;
    // 若当前正在失败冷却期内，新消息只更新待整理水位与活动时间，不提前打断冷却截止点。
    final nextDueAt =
        existing.nextRetryAt != null && existing.nextRetryAt!.isAfter(dueAt)
        ? existing.nextRetryAt
        : dueAt;
    await (db.update(
      db.memoryConsolidationCheckpoints,
    )..where((t) => t.conversationId.equals(conversationId))).write(
      MemoryConsolidationCheckpointsCompanion(
        pendingLastMessageId: Value(lastMessageId),
        pendingMessageCount: Value(nextPendingCount),
        dueAt: Value(nextDueAt),
        lastActivityAt: Value(activityAt),
        updatedAt: Value(activityAt),
      ),
    );
  }

  /// 更新会话待整理到期时间（支持切会话缩短延迟、切回重置空闲计时或清空到期标记）。
  Future<void> rescheduleDueAt(
    String conversationId, {
    required DateTime? dueAt,
    bool onlyIfEarlier = false,
    String? pendingLastMessageId,
    DateTime? now,
  }) => _guard(() async {
    final existing = await (db.select(
      db.memoryConsolidationCheckpoints,
    )..where((t) => t.conversationId.equals(conversationId))).getSingleOrNull();
    final current = now ?? DateTime.now();
    if (existing == null) {
      if (dueAt == null) return;
      await db
          .into(db.memoryConsolidationCheckpoints)
          .insert(
            MemoryConsolidationCheckpointsCompanion(
              conversationId: Value(conversationId),
              messageCount: const Value(0),
              versionHash: const Value(''),
              pendingLastMessageId: Value(pendingLastMessageId),
              pendingMessageCount: const Value(0),
              dueAt: Value(dueAt),
              lastActivityAt: Value(current),
              consecutiveFailures: const Value(0),
              updatedAt: Value(current),
            ),
          );
      return;
    }
    DateTime? effectiveDue = dueAt;
    if (onlyIfEarlier && existing.dueAt != null && dueAt != null) {
      effectiveDue = existing.dueAt!.isBefore(dueAt) ? existing.dueAt : dueAt;
    }
    if (effectiveDue != null &&
        existing.nextRetryAt != null &&
        existing.nextRetryAt!.isAfter(effectiveDue)) {
      effectiveDue = existing.nextRetryAt;
    }
    await (db.update(
      db.memoryConsolidationCheckpoints,
    )..where((t) => t.conversationId.equals(conversationId))).write(
      MemoryConsolidationCheckpointsCompanion(
        pendingLastMessageId: pendingLastMessageId != null
            ? Value(pendingLastMessageId)
            : const Value.absent(),
        dueAt: Value(effectiveDue),
        updatedAt: Value(current),
      ),
    );
  });

  /// 确认会话已无未整理增量时清空待整理水位与到期时间（保留已推进的检查点）。
  Future<void> clearPendingState(String conversationId, {DateTime? now}) =>
      _guard(() async {
        await (db.update(
          db.memoryConsolidationCheckpoints,
        )..where((t) => t.conversationId.equals(conversationId))).write(
          MemoryConsolidationCheckpointsCompanion(
            pendingLastMessageId: const Value(null),
            pendingMessageCount: const Value(0),
            dueAt: const Value(null),
            updatedAt: Value(now ?? DateTime.now()),
          ),
        );
      });

  /// 记录检查点首批整理失败的冷却时间（与批次幂等去重解耦，永不永久拉黑）。
  Future<MemoryConsolidationCheckpoint> recordBatchFailure({
    required String conversationId,
    required String batchHash,
    required DateTime now,
    required Duration cooldown,
    String? reason,
  }) => _guard(
    () => db.transaction(() async {
      final existing =
          await (db.select(db.memoryConsolidationCheckpoints)
                ..where((t) => t.conversationId.equals(conversationId)))
              .getSingleOrNull();
      final nextCount =
          existing != null && existing.failedBatchHash == batchHash
          ? existing.consecutiveFailures + 1
          : 1;
      final retryAt = now.add(cooldown);
      if (existing == null) {
        final next = MemoryConsolidationCheckpoint(
          conversationId: conversationId,
          messageCount: 0,
          versionHash: '',
          dueAt: retryAt,
          failedBatchHash: batchHash,
          consecutiveFailures: nextCount,
          nextRetryAt: retryAt,
          lastFailureReason: reason,
          updatedAt: now,
        );
        await saveCheckpoint(next);
        return next;
      }
      await (db.update(
        db.memoryConsolidationCheckpoints,
      )..where((t) => t.conversationId.equals(conversationId))).write(
        MemoryConsolidationCheckpointsCompanion(
          dueAt: Value(retryAt),
          failedBatchHash: Value(batchHash),
          consecutiveFailures: Value(nextCount),
          nextRetryAt: Value(retryAt),
          lastFailureReason: Value(reason),
          updatedAt: Value(now),
        ),
      );
      final updated = await (db.select(
        db.memoryConsolidationCheckpoints,
      )..where((t) => t.conversationId.equals(conversationId))).getSingle();
      return _checkpointFromRow(updated);
    }),
  );

  /// 清除会话的失败冷却与连续失败计数（成功推进检查点或用户手动恢复时调用）。
  Future<void> clearBatchFailure(String conversationId, {DateTime? now}) =>
      _guard(() async {
        await (db.update(
          db.memoryConsolidationCheckpoints,
        )..where((t) => t.conversationId.equals(conversationId))).write(
          MemoryConsolidationCheckpointsCompanion(
            failedBatchHash: const Value(null),
            consecutiveFailures: const Value(0),
            nextRetryAt: const Value(null),
            lastFailureReason: const Value(null),
            updatedAt: Value(now ?? DateTime.now()),
          ),
        );
      });

  /// 查询所有持久化了到期时间的待整理会话检查点（按到期时间升序，供重启与回前台补查）。
  Future<List<MemoryConsolidationCheckpoint>> listPendingCheckpoints({
    DateTime? dueBefore,
    int limit = 50,
  }) => _guard(() async {
    final query = db.select(db.memoryConsolidationCheckpoints)
      ..where((t) {
        final hasDue = t.dueAt.isNotNull();
        return dueBefore == null
            ? hasDue
            : hasDue & t.dueAt.isSmallerOrEqualValue(dueBefore);
      })
      ..orderBy([(t) => OrderingTerm.asc(t.dueAt)])
      ..limit(limit);
    final rows = await query.get();
    return rows.map(_checkpointFromRow).toList();
  });

  /// 查询存在失败重试记录的会话 ID（供手动触发统一恢复积压）。
  Future<List<String>> listFailedRetryableConversationIds({int limit = 20}) =>
      _guard(() async {
        final rows =
            await (db.select(db.memoryConsolidationCheckpoints)
                  ..where((t) => t.consecutiveFailures.isBiggerThanValue(0))
                  ..orderBy([(t) => OrderingTerm.asc(t.nextRetryAt)])
                  ..limit(limit))
                .get();
        return [for (final row in rows) row.conversationId];
      });

  /// 按幂等键入队：
  /// - 已在排队、运行、待审批、已完成或已拒绝的任务保持去重；
  /// - 因预算上限或暂态故障进入 `failed` / `cancelled` 的任务允许重新入队，
  ///   若旧尝试已产生用量/费用则归档旧行保留统计，再插入新排队任务。
  Future<({MemoryConsolidationJob job, bool inserted})> enqueueIfAbsent(
    MemoryConsolidationJob job,
  ) => _guard(
    () => db.transaction(() async {
      final existing =
          await (db.select(db.memoryConsolidationJobs)
                ..where((t) => t.idempotencyKey.equals(job.idempotencyKey)))
              .getSingleOrNull();
      if (existing != null) {
        final existingJob = _jobFromRow(existing);
        final recoverable =
            existingJob.status == ConsolidationJobStatus.failed ||
            existingJob.status == ConsolidationJobStatus.cancelled;
        if (!recoverable) {
          return (job: existingJob, inserted: false);
        }
        final shouldArchive =
            existingJob.status == ConsolidationJobStatus.failed ||
            existing.usageJson != null ||
            (existing.estimatedCostUsd != null &&
                existing.estimatedCostUsd! > 0);
        if (!shouldArchive) {
          final requeued = MemoryConsolidationJob(
            id: existingJob.id,
            idempotencyKey: existingJob.idempotencyKey,
            conversationId: job.conversationId,
            assistantId: job.assistantId,
            projectId: job.projectId,
            scopeSnapshot: job.scopeSnapshot,
            messageIds: job.messageIds,
            sourceVersionHash: job.sourceVersionHash,
            status: ConsolidationJobStatus.queued,
            createdAt: job.createdAt,
          );
          await (db.update(db.memoryConsolidationJobs)
                ..where((t) => t.id.equals(existingJob.id)))
              .write(_jobCompanion(requeued));
          return (job: requeued, inserted: true);
        }
        await (db.update(
          db.memoryConsolidationJobs,
        )..where((t) => t.id.equals(existingJob.id))).write(
          MemoryConsolidationJobsCompanion(
            idempotencyKey: Value(
              '${existingJob.idempotencyKey}:attempt:${existingJob.id}',
            ),
          ),
        );
      }
      await db.into(db.memoryConsolidationJobs).insert(_jobCompanion(job));
      return (job: job, inserted: true);
    }),
  );

  /// 原子领取单条 `queued` 任务并转为 `running`；
  /// 同会话已有 `running` 任务、任务已被其他执行者领取或状态非 `queued` 时返回 null。
  Future<MemoryConsolidationJob?> claimQueuedJob(
    String id, {
    DateTime? startedAt,
  }) => _guard(
    () => db.transaction(() async {
      final candidate = await (db.select(
        db.memoryConsolidationJobs,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (candidate == null ||
          candidate.status != ConsolidationJobStatus.queued.name) {
        return null;
      }
      final activeForConversation =
          await (db.select(db.memoryConsolidationJobs)
                ..where(
                  (t) =>
                      t.conversationId.equals(candidate.conversationId) &
                      t.status.equals(ConsolidationJobStatus.running.name),
                )
                ..limit(1))
              .getSingleOrNull();
      if (activeForConversation != null) return null;

      final now = startedAt ?? DateTime.now();
      final claimToken = generateId();
      final nextScope = <String, dynamic>{
        ..._jobFromRow(candidate).scopeSnapshot,
        MemoryConsolidationJob.claimTokenKey: claimToken,
      };
      final updated =
          await (db.update(db.memoryConsolidationJobs)..where(
                (t) =>
                    t.id.equals(id) &
                    t.status.equals(ConsolidationJobStatus.queued.name),
              ))
              .write(
                MemoryConsolidationJobsCompanion(
                  status: Value(ConsolidationJobStatus.running.name),
                  scopeSnapshotJson: Value(jsonEncode(nextScope)),
                  startedAt: Value(now),
                  errorMessage: const Value(null),
                  finishedAt: const Value(null),
                ),
              );
      if (updated == 0) return null;
      final row = await (db.select(
        db.memoryConsolidationJobs,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      return row == null ? null : _jobFromRow(row);
    }),
  );

  /// 校验任务在当前事务或数据库中仍归指定 [claimToken] 所有且处于 `running` 状态。
  Future<bool> isRunningJobOwned(String id, {required String claimToken}) =>
      _guard(() async {
        if (claimToken.isEmpty) return false;
        final row = await (db.select(
          db.memoryConsolidationJobs,
        )..where((t) => t.id.equals(id))).getSingleOrNull();
        if (row == null || row.status != ConsolidationJobStatus.running.name) {
          return false;
        }
        return _jobFromRow(row).claimToken == claimToken;
      });

  /// 仅当任务仍处于 `running` 且归当前 [claimToken] 所有时原子更新，防止已取消或被重新领取的旧执行回写状态。
  ///
  /// 事务内先二次核验 JSON 内的 `claimToken`，SQL `WHERE` 再同时约束 `id`、`status = running`
  /// 与 `scopeSnapshotJson` 中的 `"_claimToken":"<token>"`，失去所有权时绝不写回。
  Future<bool> updateRunningJobIfOwned(
    MemoryConsolidationJob job, {
    required String claimToken,
  }) => _guard(
    () => db.transaction(() async {
      if (claimToken.isEmpty) return false;
      final row = await (db.select(
        db.memoryConsolidationJobs,
      )..where((t) => t.id.equals(job.id))).getSingleOrNull();
      if (row == null || row.status != ConsolidationJobStatus.running.name) {
        return false;
      }
      if (_jobFromRow(row).claimToken != claimToken) {
        return false;
      }
      final tokenFragment =
          '${jsonEncode(MemoryConsolidationJob.claimTokenKey)}:${jsonEncode(claimToken)}';
      final nextScope = <String, dynamic>{
        ...job.scopeSnapshot,
        MemoryConsolidationJob.claimTokenKey: claimToken,
      };
      final updated =
          await (db.update(db.memoryConsolidationJobs)..where((t) {
                final base =
                    t.id.equals(job.id) &
                    t.status.equals(ConsolidationJobStatus.running.name) &
                    t.scopeSnapshotJson.equals(row.scopeSnapshotJson);
                return row.scopeSnapshotJson.contains(tokenFragment)
                    ? base & t.scopeSnapshotJson.contains(tokenFragment)
                    : base;
              }))
              .write(_jobCompanion(job.copyWith(scopeSnapshot: nextScope)));
      return updated > 0;
    }),
  );

  /// 统计同一会话与同一增量批次（[sourceVersionHash]）自最新记录起的连续失败次数与最近失败时间。
  ///
  /// 忽略被策略收紧或分支变更主动取消（`cancelled`）的记录；遇非 `failed` 状态即终止累计。
  Future<({int count, DateTime? lastFailedAt})> getBatchFailureBackoff(
    String conversationId,
    String sourceVersionHash,
  ) => _guard(() async {
    final rows =
        await (db.select(db.memoryConsolidationJobs)
              ..where(
                (t) =>
                    t.conversationId.equals(conversationId) &
                    t.sourceVersionHash.equals(sourceVersionHash),
              )
              ..orderBy([
                (t) => OrderingTerm.desc(t.createdAt),
                (t) => OrderingTerm.desc(t.finishedAt),
              ]))
            .get();
    var count = 0;
    DateTime? lastFailedAt;
    for (final row in rows) {
      final status = ConsolidationJobStatus.fromName(row.status);
      if (status == ConsolidationJobStatus.cancelled) continue;
      if (status == ConsolidationJobStatus.failed) {
        count++;
        final failedAt = row.finishedAt ?? row.startedAt ?? row.createdAt;
        if (lastFailedAt == null || failedAt.isAfter(lastFailedAt)) {
          lastFailedAt = failedAt;
        }
        continue;
      }
      break;
    }
    return (count: count, lastFailedAt: lastFailedAt);
  });

  /// 统计同一会话与同一消息批次最近连续失败次数，供指数退避与连续失败 3 次暂停入队。
  Future<int> countConsecutiveFailures(
    String conversationId,
    String sourceVersionHash,
  ) async =>
      (await getBatchFailureBackoff(conversationId, sourceVersionHash)).count;

  /// 在数据库事务中读取最新任务并更新单条候选的审批结果，避免覆盖同任务其他候选的最新决定。
  Future<bool> recordCandidateOpDecision({
    required String jobId,
    required String opId,
    required bool approved,
    bool allowRejectedStatus = false,
    CandidateOpResolutionStatus? resolutionStatus,
    String? resolutionDetail,
  }) => _guard(
    () => db.transaction(() async {
      final row = await (db.select(
        db.memoryConsolidationJobs,
      )..where((t) => t.id.equals(jobId))).getSingleOrNull();
      if (row == null) return false;
      final latest = _jobFromRow(row);
      final idx = latest.candidateOps.indexWhere((o) => o.id == opId);
      if (idx < 0 || latest.candidateOps[idx].approved != null) {
        return false;
      }
      final effectiveResolution =
          resolutionStatus ??
          (approved
              ? CandidateOpResolutionStatus.approved
              : CandidateOpResolutionStatus.rejected);
      final trimmedDetail = resolutionDetail?.trim();
      final nextOps = [...latest.candidateOps];
      nextOps[idx] = nextOps[idx].copyWith(
        approved: approved,
        resolutionStatus: effectiveResolution,
        resolutionDetail: (trimmedDetail == null || trimmedDetail.isEmpty)
            ? null
            : trimmedDetail,
      );
      final stillPending = nextOps.any((o) => o.approved == null);
      final anyApproved = nextOps.any((o) => o.approved == true);
      final allUserRejected = nextOps.every(
        (o) => o.effectiveStatus == CandidateOpResolutionStatus.rejected,
      );
      final allExpiredOrInvalidated = nextOps.every(
        (o) =>
            o.effectiveStatus == CandidateOpResolutionStatus.expired ||
            o.effectiveStatus == CandidateOpResolutionStatus.invalidated,
      );
      final anyFailed = nextOps.any(
        (o) => o.effectiveStatus == CandidateOpResolutionStatus.failed,
      );
      final ConsolidationJobStatus nextStatus;
      if (stillPending) {
        nextStatus = ConsolidationJobStatus.awaitingApproval;
      } else if (anyApproved) {
        nextStatus = ConsolidationJobStatus.completed;
      } else if (allUserRejected && allowRejectedStatus) {
        nextStatus = ConsolidationJobStatus.rejected;
      } else if (anyFailed) {
        nextStatus = ConsolidationJobStatus.failed;
      } else if (allExpiredOrInvalidated) {
        nextStatus = ConsolidationJobStatus.cancelled;
      } else if (allowRejectedStatus) {
        nextStatus = ConsolidationJobStatus.rejected;
      } else {
        nextStatus = ConsolidationJobStatus.completed;
      }
      await (db.update(
        db.memoryConsolidationJobs,
      )..where((t) => t.id.equals(jobId))).write(
        MemoryConsolidationJobsCompanion(
          candidateOpsJson: Value(encodeCandidateOps(nextOps)),
          status: Value(nextStatus.name),
          finishedAt: Value(stillPending ? null : DateTime.now()),
        ),
      );
      return true;
    }),
  );

  Future<MemoryConsolidationJob?> getJob(String id) => _guard(() async {
    final row = await (db.select(
      db.memoryConsolidationJobs,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : _jobFromRow(row);
  });

  Future<void> updateJob(MemoryConsolidationJob job) => _guard(() async {
    await (db.update(
      db.memoryConsolidationJobs,
    )..where((t) => t.id.equals(job.id))).write(_jobCompanion(job));
  });

  Future<List<MemoryConsolidationJob>> listQueuedJobs({int limit = 10}) =>
      _guard(() async {
        final rows =
            await (db.select(db.memoryConsolidationJobs)
                  ..where(
                    (t) => t.status.equals(ConsolidationJobStatus.queued.name),
                  )
                  ..orderBy([(t) => OrderingTerm.asc(t.createdAt)])
                  ..limit(limit))
                .get();
        return rows.map(_jobFromRow).toList();
      });

  Future<List<MemoryConsolidationJob>> listAwaitingApprovalJobs() =>
      _guard(() async {
        final rows =
            await (db.select(db.memoryConsolidationJobs)
                  ..where(
                    (t) => t.status.equals(
                      ConsolidationJobStatus.awaitingApproval.name,
                    ),
                  )
                  ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
                .get();
        return rows.map(_jobFromRow).toList();
      });

  Stream<List<MemoryConsolidationJob>> watchAwaitingApprovalJobs() async* {
    try {
      yield* (db.select(db.memoryConsolidationJobs)
            ..where(
              (t) =>
                  t.status.equals(ConsolidationJobStatus.awaitingApproval.name),
            )
            ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
          .watch()
          .map((rows) => rows.map(_jobFromRow).toList());
    } on Failure {
      rethrow;
    } on Exception catch (error) {
      throw StorageFailure('读取待审批记忆整理任务失败', cause: error);
    }
  }

  Stream<List<MemoryConsolidationJob>> watchRecentJobs({
    int limit = 50,
  }) async* {
    try {
      yield* (db.select(db.memoryConsolidationJobs)
            ..orderBy([(t) => OrderingTerm.desc(t.createdAt)])
            ..limit(limit))
          .watch()
          .map((rows) => rows.map(_jobFromRow).toList());
    } on Failure {
      rethrow;
    } on Exception catch (error) {
      throw StorageFailure('读取记忆整理任务失败', cause: error);
    }
  }

  Stream<MemoryConsolidationJob?> watchJob(String id) async* {
    try {
      yield* (db.select(db.memoryConsolidationJobs)
            ..where((t) => t.id.equals(id)))
          .watchSingleOrNull()
          .map((row) => row == null ? null : _jobFromRow(row));
    } on Failure {
      rethrow;
    } on Exception catch (error) {
      throw StorageFailure('读取记忆整理任务详情失败', cause: error);
    }
  }

  /// 启动恢复：把进程中断遗留的 `running` 任务重置为 `queued`，避免任务永久卡死。
  Future<int> recoverInterruptedJobs() => _guard(() async {
    return (db.update(db.memoryConsolidationJobs)
          ..where((t) => t.status.equals(ConsolidationJobStatus.running.name)))
        .write(
          MemoryConsolidationJobsCompanion(
            status: Value(ConsolidationJobStatus.queued.name),
          ),
        );
  });

  /// 关闭自动整理或收紧策略时取消所有尚未完成的排队任务。
  Future<int> cancelPendingJobs({String? conversationId, String? reason}) =>
      _guard(() async {
        final query = db.update(db.memoryConsolidationJobs)
          ..where((t) {
            final pending = t.status.isIn([
              ConsolidationJobStatus.queued.name,
              ConsolidationJobStatus.running.name,
            ]);
            if (conversationId == null) return pending;
            return pending & t.conversationId.equals(conversationId);
          });
        return query.write(
          MemoryConsolidationJobsCompanion(
            status: Value(ConsolidationJobStatus.cancelled.name),
            errorMessage: Value(reason ?? '已取消整理任务'),
            finishedAt: Value(DateTime.now()),
          ),
        );
      });

  /// 汇总自动整理的请求次数、当日用量、费用、失败数与平均耗时。
  Future<MemoryConsolidationStats> loadStats({DateTime? now}) =>
      _guard(() async {
        final current = now ?? DateTime.now();
        final startOfDay = DateTime(current.year, current.month, current.day);
        final rows = await db.select(db.memoryConsolidationJobs).get();
        var completed = 0;
        var failed = 0;
        var running = 0;
        var queued = 0;
        var awaitingJobs = 0;
        var awaitingOps = 0;
        var todayPrompt = 0;
        var todayOutput = 0;
        var todayCost = 0.0;
        var totalCost = 0.0;
        var latencySum = 0;
        var latencyCount = 0;
        DateTime? lastRunAt;

        for (final row in rows) {
          final job = _jobFromRow(row);
          final lastActivity = job.finishedAt ?? job.startedAt ?? job.createdAt;
          if (lastRunAt == null || lastActivity.isAfter(lastRunAt)) {
            lastRunAt = lastActivity;
          }
          if (job.status == ConsolidationJobStatus.completed) completed++;
          if (job.status == ConsolidationJobStatus.failed) failed++;
          if (job.status == ConsolidationJobStatus.running) running++;
          if (job.status == ConsolidationJobStatus.queued) queued++;
          if (job.status == ConsolidationJobStatus.awaitingApproval) {
            awaitingJobs++;
            awaitingOps += job.pendingOps.length;
          }
          if (job.latencyMs != null && job.latencyMs! > 0) {
            latencySum += job.latencyMs!;
            latencyCount++;
          }
          final cost = job.estimatedCostUsd ?? 0.0;
          totalCost += cost;
          // 按实际请求执行开始时间（回退至完成/入队时间）归集每日用量，避免跨天排队启动的请求漏计。
          final usageAt = job.startedAt ?? job.finishedAt ?? job.createdAt;
          if (!usageAt.isBefore(startOfDay)) {
            todayCost += cost;
            todayPrompt += job.usage?.promptTokens ?? 0;
            todayOutput += job.usage?.outputTokens ?? 0;
          }
        }
        return MemoryConsolidationStats(
          totalJobs: rows.length,
          completedJobs: completed,
          failedJobs: failed,
          runningJobs: running,
          queuedJobs: queued,
          pendingApprovalJobs: awaitingJobs,
          pendingCandidateOps: awaitingOps,
          todayPromptTokens: todayPrompt,
          todayOutputTokens: todayOutput,
          todayEstimatedCostUsd: todayCost,
          totalEstimatedCostUsd: totalCost,
          averageLatencyMs: latencyCount == 0
              ? null
              : (latencySum / latencyCount).round(),
          lastRunAt: lastRunAt,
        );
      });

  MemoryConsolidationCheckpoint _checkpointFromRow(
    MemoryConsolidationCheckpointRow row,
  ) => MemoryConsolidationCheckpoint(
    conversationId: row.conversationId,
    lastMessageId: row.lastMessageId,
    lastMessageAt: row.lastMessageAt,
    messageCount: row.messageCount,
    versionHash: row.versionHash,
    pendingLastMessageId: row.pendingLastMessageId,
    pendingMessageCount: row.pendingMessageCount,
    dueAt: row.dueAt,
    lastActivityAt: row.lastActivityAt,
    failedBatchHash: row.failedBatchHash,
    consecutiveFailures: row.consecutiveFailures,
    nextRetryAt: row.nextRetryAt,
    lastFailureReason: row.lastFailureReason,
    updatedAt: row.updatedAt,
  );

  MemoryConsolidationJob _jobFromRow(MemoryConsolidationJobRow row) {
    Map<String, dynamic> scopeMap = const {};
    try {
      final decoded = jsonDecode(row.scopeSnapshotJson);
      if (decoded is Map<String, dynamic>) scopeMap = decoded;
    } on FormatException {
      scopeMap = const {};
    }
    List<String> messageIds = const [];
    try {
      final decoded = jsonDecode(row.messageIdsJson);
      if (decoded is List) {
        messageIds = [
          for (final item in decoded)
            if (item is String) item,
        ];
      }
    } on FormatException {
      messageIds = const [];
    }
    TokenUsage? usage;
    if (row.usageJson != null && row.usageJson!.isNotEmpty) {
      try {
        final decoded = jsonDecode(row.usageJson!);
        if (decoded is Map<String, dynamic>) {
          usage = TokenUsage.fromJson(decoded);
        }
      } on FormatException {
        usage = null;
      }
    }
    return MemoryConsolidationJob(
      id: row.id,
      idempotencyKey: row.idempotencyKey,
      conversationId: row.conversationId,
      assistantId: row.assistantId,
      projectId: row.projectId,
      scopeSnapshot: scopeMap,
      messageIds: messageIds,
      sourceVersionHash: row.sourceVersionHash,
      status: ConsolidationJobStatus.fromName(row.status),
      candidateOps: decodeCandidateOps(row.candidateOpsJson),
      modelProfileId: row.modelProfileId,
      modelId: row.modelId,
      usage: usage,
      latencyMs: row.latencyMs,
      estimatedCostUsd: row.estimatedCostUsd,
      errorMessage: row.errorMessage,
      createdAt: row.createdAt,
      startedAt: row.startedAt,
      finishedAt: row.finishedAt,
    );
  }

  MemoryConsolidationJobsCompanion _jobCompanion(MemoryConsolidationJob job) =>
      MemoryConsolidationJobsCompanion(
        id: Value(job.id),
        idempotencyKey: Value(job.idempotencyKey),
        conversationId: Value(job.conversationId),
        assistantId: Value(job.assistantId),
        projectId: Value(job.projectId),
        scopeSnapshotJson: Value(jsonEncode(job.scopeSnapshot)),
        messageIdsJson: Value(jsonEncode(job.messageIds)),
        sourceVersionHash: Value(job.sourceVersionHash),
        status: Value(job.status.name),
        candidateOpsJson: Value(encodeCandidateOps(job.candidateOps)),
        modelProfileId: Value(job.modelProfileId),
        modelId: Value(job.modelId),
        usageJson: Value(
          job.usage == null ? null : jsonEncode(job.usage!.toJson()),
        ),
        latencyMs: Value(job.latencyMs),
        estimatedCostUsd: Value(job.estimatedCostUsd),
        errorMessage: Value(job.errorMessage),
        createdAt: Value(job.createdAt),
        startedAt: Value(job.startedAt),
        finishedAt: Value(job.finishedAt),
      );

  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on Failure {
      rethrow;
    } on Exception catch (error) {
      throw StorageFailure('读写记忆整理队列失败', cause: error);
    }
  }
}

@Riverpod(keepAlive: true)
Future<MemoryConsolidationRepository> memoryConsolidationRepository(
  Ref ref,
) async =>
    MemoryConsolidationRepository(await ref.watch(appDatabaseProvider.future));

@riverpod
Stream<List<MemoryConsolidationJob>> consolidationJobs(Ref ref) async* {
  yield* (await ref.watch(memoryConsolidationRepositoryProvider.future))
      .watchRecentJobs();
}

@riverpod
Stream<MemoryConsolidationJob?> consolidationJob(Ref ref, String jobId) async* {
  yield* (await ref.watch(memoryConsolidationRepositoryProvider.future))
      .watchJob(jobId);
}

@riverpod
Stream<List<MemoryConsolidationJob>> awaitingApprovalConsolidationJobs(
  Ref ref,
) async* {
  yield* (await ref.watch(memoryConsolidationRepositoryProvider.future))
      .watchAwaitingApprovalJobs();
}

@riverpod
Future<MemoryConsolidationStats> memoryConsolidationStats(Ref ref) async {
  // 同时监听近期任务与全量待审批任务变化，确保任意任务状态变更时统计实时刷新。
  ref.watch(consolidationJobsProvider);
  ref.watch(awaitingApprovalConsolidationJobsProvider);
  return (await ref.watch(memoryConsolidationRepositoryProvider.future))
      .loadStats();
}
