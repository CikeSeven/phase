import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../core/utils/logger.dart';
import '../../features/chat/branch_lineage.dart';
import '../../features/generative_ui/models/ui_action.dart';
import '../../features/generative_ui/models/ui_state_record.dart';
import '../datasources/local/app_database.dart';
import '../models/conversation_branch.dart';

part 'generated_ui_repository.g.dart';

/// 生成式 UI 交互状态仓储（持久化于独立 `generated_ui_states` 表，按分支隔离）。
///
/// 职责边界：
/// - 输入：会话 ID、分支键、块 ID 与 [GeneratedUiStateRecord]
/// - 输出：按块 ID 索引的状态流或查询结果
/// - 副作用：读写 SQLite `generated_ui_states` 表；重启恢复时将未收口动作置为未完成
class GeneratedUiRepository {
  GeneratedUiRepository(this._db);

  final AppDatabase _db;

  /// 生成确定性主键，保证同会话同分支同块幂等 upsert。
  static String recordId({
    required String conversationId,
    required String branchScopeKey,
    required String blockId,
  }) => '$conversationId::$branchScopeKey::$blockId';

  /// 解析指定分支回溯到根分支 `''` 的有序祖先链（近到远）。
  Future<List<String>> _resolveAncestorChain(
    String conversationId,
    String branchScopeKey,
  ) async {
    if (branchScopeKey.isEmpty) return const [kRootBranchId];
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
    return lineage.ancestorChain(branchScopeKey);
  }

  /// 监听当前会话指定分支下的所有生成式 UI 交互状态（按持久化分支祖先链继承并就近覆写，key 为 `blockId`）。
  Stream<Map<String, GeneratedUiStateRecord>> watchByConversation(
    String conversationId, {
    String branchScopeKey = '',
  }) async* {
    final chain = await _resolveAncestorChain(conversationId, branchScopeKey);
    final query = _db.select(_db.generatedUiStates)
      ..where(
        (t) =>
            t.conversationId.equals(conversationId) &
            t.branchScopeKey.isIn(chain),
      )
      ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]);

    yield* query.watch().map((rows) => _mergeRowsByChain(rows, chain));
  }

  /// 查询当前会话指定分支下的所有生成式 UI 交互状态（沿持久化祖先链合并）。
  Future<Map<String, GeneratedUiStateRecord>> listByConversation(
    String conversationId, {
    String branchScopeKey = '',
  }) {
    return _guard('读取界面状态失败', () async {
      final chain = await _resolveAncestorChain(conversationId, branchScopeKey);
      final rows =
          await (_db.select(_db.generatedUiStates)
                ..where(
                  (t) =>
                      t.conversationId.equals(conversationId) &
                      t.branchScopeKey.isIn(chain),
                )
                ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]))
              .get();
      return _mergeRowsByChain(rows, chain);
    });
  }

  /// 查询单个块在当前分支下的交互状态（沿祖先链从近到远查找首个命中）。
  Future<GeneratedUiStateRecord?> getByBlock({
    required String conversationId,
    required String blockId,
    String branchScopeKey = '',
  }) {
    return _guard('读取界面块状态失败', () async {
      final chain = await _resolveAncestorChain(conversationId, branchScopeKey);
      for (final scope in chain) {
        final id = recordId(
          conversationId: conversationId,
          branchScopeKey: scope,
          blockId: blockId,
        );
        final row = await (_db.select(
          _db.generatedUiStates,
        )..where((t) => t.id.equals(id))).getSingleOrNull();
        if (row != null) return _fromRow(row);
      }
      return null;
    });
  }

  Map<String, GeneratedUiStateRecord> _mergeRowsByChain(
    List<GeneratedUiStateRow> rows,
    List<String> chain,
  ) {
    final depthByBranch = <String, int>{
      for (var i = 0; i < chain.length; i++) chain[i]: i,
    };
    final bestDepth = <String, int>{};
    final map = <String, GeneratedUiStateRecord>{};
    for (final row in rows) {
      final depth = depthByBranch[row.branchScopeKey];
      if (depth == null) continue;
      final current = bestDepth[row.blockId];
      if (current == null || depth < current) {
        bestDepth[row.blockId] = depth;
        map[row.blockId] = _fromRow(row);
      }
    }
    return Map.unmodifiable(map);
  }

  /// 写入或更新单个 UI 块的交互状态。
  Future<void> upsert(GeneratedUiStateRecord record) {
    return _guard('保存界面状态失败', () async {
      await _db
          .into(_db.generatedUiStates)
          .insertOnConflictUpdate(_toCompanion(record));
    });
  }

  /// 会话打开或重启恢复时收口仍处于「等待确认 / 执行中」的界面内工具动作，避免自动重放。
  Future<int> settleInFlightActions(String conversationId) {
    return _guard('收口未完成界面动作失败', () async {
      final rows = await (_db.select(
        _db.generatedUiStates,
      )..where((t) => t.conversationId.equals(conversationId))).get();
      var settledCount = 0;
      await _db.transaction(() async {
        for (final row in rows) {
          final record = _fromRow(row);
          if (!record.actionStates.values.any((a) => a.isBusy)) continue;
          final settledActions = <String, UiToolActionState>{
            for (final entry in record.actionStates.entries)
              entry.key: entry.value.settleForRestart(),
          };
          final updated = record.copyWith(
            actionStates: settledActions,
            updatedAt: DateTime.now(),
          );
          await _db
              .into(_db.generatedUiStates)
              .insertOnConflictUpdate(_toCompanion(updated));
          settledCount++;
        }
      });
      return settledCount;
    });
  }

  /// 删除某分支下指定块的状态记录（例如重置或清理）。
  Future<void> deleteByBlock({
    required String conversationId,
    required String blockId,
    String branchScopeKey = '',
  }) {
    return _guard('删除界面状态失败', () async {
      final id = recordId(
        conversationId: conversationId,
        branchScopeKey: branchScopeKey,
        blockId: blockId,
      );
      await (_db.delete(
        _db.generatedUiStates,
      )..where((t) => t.id.equals(id))).go();
    });
  }

  GeneratedUiStateRecord _fromRow(GeneratedUiStateRow row) {
    return GeneratedUiStateRecord(
      id: row.id,
      conversationId: row.conversationId,
      messageId: row.messageId,
      branchScopeKey: row.branchScopeKey,
      uiId: row.uiId,
      blockId: row.blockId,
      revision: row.revision,
      values: _decodeMap(row.stateJson),
      submitted: row.submitted,
      submittedValues: row.submittedValuesJson == null
          ? null
          : _decodeMap(row.submittedValuesJson!),
      actionStates: _decodeActionStates(row.actionStatesJson),
      dataSnapshots: _decodeDataSnapshots(row.dataSnapshotsJson),
      migratedFromBlockId: row.migratedFromBlockId,
      migrationSummary: _decodeMigrationSummary(row.migrationSummaryJson),
      updatedAt: row.updatedAt,
    );
  }

  GeneratedUiStatesCompanion _toCompanion(GeneratedUiStateRecord record) {
    return GeneratedUiStatesCompanion(
      id: Value(record.id),
      conversationId: Value(record.conversationId),
      messageId: Value(record.messageId),
      branchScopeKey: Value(record.branchScopeKey),
      uiId: Value(record.uiId),
      blockId: Value(record.blockId),
      revision: Value(record.revision),
      stateJson: Value(jsonEncode(record.values)),
      submitted: Value(record.submitted),
      submittedValuesJson: Value(
        record.submittedValues == null
            ? null
            : jsonEncode(record.submittedValues),
      ),
      actionStatesJson: Value(
        jsonEncode({
          for (final e in record.actionStates.entries) e.key: e.value.toJson(),
        }),
      ),
      dataSnapshotsJson: Value(
        jsonEncode({
          for (final e in record.dataSnapshots.entries) e.key: e.value.toJson(),
        }),
      ),
      migratedFromBlockId: Value(record.migratedFromBlockId),
      migrationSummaryJson: Value(
        record.migrationSummary == null
            ? null
            : jsonEncode(record.migrationSummary!.toJson()),
      ),
      updatedAt: Value(record.updatedAt),
    );
  }

  static Map<String, Object?> _decodeMap(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return {for (final e in decoded.entries) e.key.toString(): e.value};
      }
    } on FormatException {
      // 容忍损坏记录，回退空状态
    }
    return const {};
  }

  static Map<String, UiToolActionState> _decodeActionStates(String raw) {
    final map = _decodeMap(raw);
    final result = <String, UiToolActionState>{};
    for (final entry in map.entries) {
      if (entry.value is Map) {
        result[entry.key] = UiToolActionState.fromJson(
          Map<String, dynamic>.from(entry.value! as Map),
        );
      }
    }
    return result;
  }

  static Map<String, UiDataSnapshot> _decodeDataSnapshots(String raw) {
    final map = _decodeMap(raw);
    final result = <String, UiDataSnapshot>{};
    for (final entry in map.entries) {
      if (entry.value is Map) {
        result[entry.key] = UiDataSnapshot.fromJson(
          Map<String, dynamic>.from(entry.value! as Map),
        );
      }
    }
    return result;
  }

  static UiMigrationSummary? _decodeMigrationSummary(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return UiMigrationSummary.fromJson(Map<String, dynamic>.from(decoded));
      }
    } on FormatException {
      return null;
    }
    return null;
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
Future<GeneratedUiRepository> generatedUiRepository(Ref ref) async {
  final database = await ref.watch(appDatabaseProvider.future);
  return GeneratedUiRepository(database);
}

@riverpod
Stream<Map<String, GeneratedUiStateRecord>> conversationUiStates(
  Ref ref,
  String conversationId, {
  String branchScopeKey = '',
}) async* {
  final repo = await ref.watch(generatedUiRepositoryProvider.future);
  yield* repo.watchByConversation(
    conversationId,
    branchScopeKey: branchScopeKey,
  );
}
