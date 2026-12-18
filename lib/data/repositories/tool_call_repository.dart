import 'dart:collection';

import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../core/utils/logger.dart';
import '../datasources/local/app_database.dart';
import '../models/tool_call_record.dart';
import '../models/tool_permission.dart';
import 'row_mappers.dart';

part 'tool_call_repository.g.dart';

/// 工具调用记录的读写：状态流转按 design 第二部分 §5 的状态机推进。
///
/// 参数在记录创建时确定，执行期间不再修改；新的尝试使用新记录。
class ToolCallRepository {
  ToolCallRepository(this._db);

  /// 用户确认的默认期限（design 第一部分 §5.3）。
  static const confirmationTimeout = Duration(seconds: 60);

  /// 终态工具记录的受限 LRU 缓存：回看历史消息时免 SQLite 重查与高度闪跳。
  static const _maxTerminalCache = 512;
  static final _caches = Expando<LinkedHashMap<String, ToolCallRecord>>();

  final AppDatabase _db;

  LinkedHashMap<String, ToolCallRecord> get _terminalCache =>
      _caches[this] ??= LinkedHashMap<String, ToolCallRecord>();

  static bool _isCacheableTerminal(ToolCallRecord record) =>
      record.resultMessageId != null &&
      switch (record.status) {
        ToolCallStatus.succeeded ||
        ToolCallStatus.failed ||
        ToolCallStatus.rejected ||
        ToolCallStatus.cancelled => true,
        _ => false,
      };

  void _remember(ToolCallRecord record) {
    if (!_isCacheableTerminal(record)) return;
    final cache = _terminalCache;
    cache.remove(record.id);
    cache[record.id] = record;
    while (cache.length > _maxTerminalCache) {
      cache.remove(cache.keys.first);
    }
  }

  /// 同步读取已缓存的终态记录；未命中或替身实现返回 null。
  static ToolCallRecord? peekCached(ToolCallRepository repository, String id) {
    final cache = _caches[repository];
    if (cache == null) return null;
    final cached = cache.remove(id);
    if (cached == null) return null;
    cache[id] = cached;
    return cached;
  }

  /// 同步读取一批已缓存的终态记录；未命中项留空，供消息列表首帧零闪跳渲染。
  static Map<String, ToolCallRecord> peekManyCached(
    ToolCallRepository repository,
    Iterable<String> ids,
  ) {
    final result = <String, ToolCallRecord>{};
    for (final id in ids) {
      final cached = peekCached(repository, id);
      if (cached != null) result[id] = cached;
    }
    return result;
  }

  /// 批量监听一组工具调用记录；若全部命中终态缓存则直接同步返回，避免历史回看重复查库。
  Stream<Map<String, ToolCallRecord>> watchByIds(List<String> ids) {
    if (ids.isEmpty) return Stream.value(const <String, ToolCallRecord>{});
    final uniqueIds = ids.toSet().toList(growable: false);
    final allCached = <String, ToolCallRecord>{};
    var missing = false;
    for (final id in uniqueIds) {
      final cached = peekCached(this, id);
      if (cached != null) {
        allCached[id] = cached;
      } else {
        missing = true;
      }
    }
    if (!missing) return Stream.value(Map.unmodifiable(allCached));

    List<ToolCallRow>? lastRows;
    return (_db.select(_db.toolCalls)..where((t) => t.id.isIn(uniqueIds)))
        .watch()
        .where((rows) {
          if (lastRows != null && _sameToolRows(lastRows!, rows)) return false;
          lastRows = rows;
          return true;
        })
        .map((rows) {
          final map = <String, ToolCallRecord>{};
          for (final row in rows) {
            final record = toolCallFromRow(row);
            _remember(record);
            map[record.id] = record;
          }
          return Map<String, ToolCallRecord>.unmodifiable(map);
        });
  }

  static bool _sameToolRows(List<ToolCallRow> a, List<ToolCallRow> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<ToolCallRecord> create(ToolCallRecord record) {
    return _guard('创建工具记录失败', () async {
      await _db.into(_db.toolCalls).insert(toolCallCompanion(record));
      _remember(record);
      return record;
    });
  }

  Future<ToolCallRecord> getById(String id) {
    final cached = peekCached(this, id);
    if (cached != null) return Future.value(cached);
    return _guard('读取工具记录失败', () async {
      final row = await (_db.select(
        _db.toolCalls,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (row == null) {
        throw const UnknownFailure('工具记录不存在');
      }
      final record = toolCallFromRow(row);
      _remember(record);
      return record;
    });
  }

  Stream<ToolCallRecord> watchById(String id) {
    final cached = peekCached(this, id);
    if (cached != null) return Stream.value(cached);
    ToolCallRow? lastRow;
    ToolCallRecord? lastRecord;
    return (_db.select(_db.toolCalls)..where((t) => t.id.equals(id)))
        .watchSingleOrNull()
        .where((row) => row != null)
        .cast<ToolCallRow>()
        .where((row) {
          // Drift 的表级通知会在其他工具更新时触发重查；行内容未变则直接跳过。
          if (lastRow == row) return false;
          lastRow = row;
          return true;
        })
        .map((row) {
          final record = toolCallFromRow(row);
          _remember(record);
          lastRecord = record;
          return lastRecord!;
        });
  }

  Future<List<ToolCallRecord>> getByRun(String runId) {
    return _guard('读取工具记录失败', () async {
      final rows =
          await (_db.select(_db.toolCalls)
                ..where((t) => t.runId.equals(runId))
                ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
              .get();
      return rows.map(toolCallFromRow).toList();
    });
  }

  /// 进入等待确认；有期限时从请求时刻起算，重新打开应用不重新计时；无期限时保持 null。
  Future<ToolCallRecord> requestConfirmation(
    String id, {
    bool hasTimeout = true,
  }) {
    return _apply(id, '请求确认失败', (record) {
      if (record.status == ToolCallStatus.awaitingConfirmation) return record;
      final now = DateTime.now();
      return record.copyWith(
        status: ToolCallStatus.awaitingConfirmation,
        confirmationRequestedAt: record.confirmationRequestedAt ?? now,
        confirmationExpiresAt: hasTimeout
            ? (record.confirmationExpiresAt ?? now.add(confirmationTimeout))
            : null,
      );
    });
  }

  /// 记录用户决定；批准后由执行方推进到 executing。
  Future<ToolCallRecord> recordDecision(String id, ToolDecision decision) {
    return _apply(id, '记录确认决定失败', (record) {
      if (record.status != ToolCallStatus.awaitingConfirmation) {
        throw const OperationFailure('本次确认已经结束');
      }
      final now = DateTime.now();
      final expiresAt = record.confirmationExpiresAt;
      if (expiresAt != null && !expiresAt.isAfter(now)) {
        decision = ToolDecision.expired;
      }
      return record.copyWith(
        decision: decision,
        decidedAt: now,
        status: switch (decision) {
          ToolDecision.approved ||
          ToolDecision.approvedForRun => ToolCallStatus.prepared,
          ToolDecision.rejected => ToolCallStatus.rejected,
          ToolDecision.expired => ToolCallStatus.rejected,
        },
        result: decision.isApproved
            ? null
            : (decision == ToolDecision.expired
                  ? '确认已过期，没有执行。'
                  : '用户拒绝了本次动作，没有执行。'),
        finishedAt: decision.isApproved ? null : now,
      );
    });
  }

  Future<ToolCallRecord> recordPermission(
    String id,
    ToolPermissionDecision permission,
  ) {
    return _apply(id, '保存工具权限判定失败', (record) {
      if (record.status != ToolCallStatus.prepared &&
          record.status != ToolCallStatus.awaitingConfirmation) {
        throw const OperationFailure('此动作已不再等待权限判定');
      }
      return record.copyWith(permission: permission);
    });
  }

  /// 直接执行前的落库：先保存 executing，再派发外部动作。
  Future<ToolCallRecord> markExecuting(String id) {
    return _guard(
      '更新工具状态失败',
      () => _db.transaction(() async {
        final record = await getById(id);
        if (record.status != ToolCallStatus.prepared) {
          throw const OperationFailure('此动作已不再等待派发');
        }
        final executing = record.copyWith(
          status: ToolCallStatus.executing,
          startedAt: DateTime.now(),
        );
        await (_db.update(
          _db.toolCalls,
        )..where((t) => t.id.equals(id))).write(toolCallCompanion(executing));
        await (_db.update(_db.agentRuns)
              ..where((t) => t.id.equals(record.runId)))
            .write(AgentRunsCompanion(activeToolCallId: Value(id)));
        return executing;
      }),
    );
  }

  Future<ToolCallRecord> markSucceeded(
    String id, {
    String? result,
    List<String> artifacts = const [],
    String? errorCode,
  }) {
    return _apply(id, '记录工具结果失败', (record) {
      return record.copyWith(
        status: ToolCallStatus.succeeded,
        result: result,
        artifacts: artifacts,
        errorCode: errorCode,
        finishedAt: DateTime.now(),
      );
    });
  }

  Future<ToolCallRecord> markFailed(
    String id, {
    String? result,
    String? errorCode,
    List<String> artifacts = const [],
  }) {
    return _apply(id, '记录工具失败结果失败', (record) {
      return record.copyWith(
        status: ToolCallStatus.failed,
        result: result,
        artifacts: artifacts,
        errorCode: errorCode,
        finishedAt: DateTime.now(),
      );
    });
  }

  Future<ToolCallRecord> markRejected(
    String id, {
    ToolDecision? decision,
    ToolPermissionDecision? permission,
    String? result,
    String? errorCode,
  }) {
    return _apply(id, '记录拒绝失败', (record) {
      return record.copyWith(
        status: ToolCallStatus.rejected,
        decision: decision,
        permission: permission,
        result: result,
        errorCode: errorCode,
        finishedAt: DateTime.now(),
      );
    });
  }

  Future<ToolCallRecord> markCancelled(
    String id, {
    String? result,
    List<String>? artifacts,
    String? errorCode,
  }) {
    return _apply(id, '记录取消失败', (record) {
      return record.copyWith(
        status: ToolCallStatus.cancelled,
        result: result ?? '本次调用已取消，未继续执行。',
        artifacts: artifacts ?? record.artifacts,
        errorCode: errorCode ?? record.errorCode,
        finishedAt: DateTime.now(),
      );
    });
  }

  Future<ToolCallRecord> _apply(
    String id,
    String failureMessage,
    ToolCallRecord Function(ToolCallRecord record) change,
  ) {
    return _guard(failureMessage, () async {
      return _db.transaction(() async {
        final row = await (_db.select(
          _db.toolCalls,
        )..where((t) => t.id.equals(id))).getSingle();
        final updated = change(toolCallFromRow(row));
        await (_db.update(
          _db.toolCalls,
        )..where((t) => t.id.equals(id))).write(toolCallCompanion(updated));
        return updated;
      });
    });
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
Future<ToolCallRepository> toolCallRepository(Ref ref) async {
  final database = await ref.watch(appDatabaseProvider.future);
  return ToolCallRepository(database);
}
