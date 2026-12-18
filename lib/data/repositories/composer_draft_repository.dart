import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../datasources/local/app_database.dart';

part 'composer_draft_repository.g.dart';

/// 计算会话对应的输入栏草稿槽位键，确保普通新会话、临时新会话、项目新会话与各已有会话互不串扰。
String composerDraftScopeKeyFor({
  String? conversationId,
  String? projectId,
  bool isTemporary = false,
}) {
  if (conversationId != null) return 'conversation:$conversationId';
  if (projectId != null) {
    return isTemporary ? 'project:$projectId:temporary' : 'project:$projectId';
  }
  return isTemporary ? 'new:temporary' : 'new';
}

/// 聊天输入栏未发送文字草稿仓储（加密库 `composer_drafts` 表）。
///
/// 职责边界：
/// - 输入：会话槽位键 `scopeKey` 与草稿正文；
/// - 输出：启动时全量草稿映射，以及幂等的写入/删除操作；
/// - 副作用：读写加密本地 SQLite，不缓存业务状态。
class ComposerDraftRepository {
  ComposerDraftRepository(this._db);

  final AppDatabase _db;

  Future<Map<String, String>> loadAll() {
    return _guard('读取输入草稿失败', () async {
      final rows = await _db.select(_db.composerDrafts).get();
      return {
        for (final row in rows)
          if (row.content.isNotEmpty) row.scopeKey: row.content,
      };
    });
  }

  Future<void> save(String scopeKey, String content) {
    return _guard('保存输入草稿失败', () async {
      if (content.isEmpty) {
        await (_db.delete(
          _db.composerDrafts,
        )..where((t) => t.scopeKey.equals(scopeKey))).go();
        return;
      }
      await _db
          .into(_db.composerDrafts)
          .insertOnConflictUpdate(
            ComposerDraftsCompanion(
              scopeKey: Value(scopeKey),
              content: Value(content),
              updatedAt: Value(DateTime.now()),
            ),
          );
    });
  }

  Future<void> delete(String scopeKey) {
    return _guard('清理输入草稿失败', () async {
      await (_db.delete(
        _db.composerDrafts,
      )..where((t) => t.scopeKey.equals(scopeKey))).go();
    });
  }

  Future<T> _guard<T>(String message, Future<T> Function() action) async {
    try {
      return await action();
    } on Failure {
      rethrow;
    } on Exception catch (error) {
      throw StorageFailure(message, cause: error);
    }
  }
}

@Riverpod(keepAlive: true)
Future<ComposerDraftRepository> composerDraftRepository(Ref ref) async =>
    ComposerDraftRepository(await ref.watch(appDatabaseProvider.future));
