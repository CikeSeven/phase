import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../core/utils/id.dart';
import '../datasources/local/app_database.dart';
import '../models/side_ask.dart';

part 'side_ask_repository.g.dart';

/// 侧问线程与消息的数据访问边界（按所属主会话隔离，独立于主线消息树）。
class SideAskRepository {
  SideAskRepository(this._db);

  final AppDatabase _db;

  /// 根据首条提问提炼简洁标题（压缩空白、上限 36 字）。
  static String deriveTitle(String rawQuestion) {
    final normalized = rawQuestion.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.isEmpty) return '侧问';
    final runes = normalized.runes.toList();
    if (runes.length <= 36) return normalized;
    return '${String.fromCharCodes(runes.take(36))}…';
  }

  /// 生成用于侧问列表预览的单行摘要（压缩空白、上限 96 字）。
  static String derivePreview(String rawText) {
    final normalized = rawText.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.isEmpty) return '';
    final runes = normalized.runes.toList();
    if (runes.length <= 96) return normalized;
    return '${String.fromCharCodes(runes.take(96))}…';
  }

  Stream<List<SideAskThread>> watchThreads(String conversationId) async* {
    try {
      final query = _db.select(_db.sideAskThreads)
        ..where((t) => t.conversationId.equals(conversationId))
        ..orderBy([
          (t) => OrderingTerm.desc(t.updatedAt),
          (t) => OrderingTerm.desc(t.createdAt),
        ]);
      yield* query.watch().map((rows) => rows.map(_threadFromRow).toList());
    } on Failure {
      rethrow;
    } on Exception catch (error) {
      throw StorageFailure('读取侧问列表失败，请重试', cause: error);
    }
  }

  Future<List<SideAskThread>> listThreads(String conversationId) =>
      _guard('读取侧问列表失败', () async {
        final rows =
            await (_db.select(_db.sideAskThreads)
                  ..where((t) => t.conversationId.equals(conversationId))
                  ..orderBy([
                    (t) => OrderingTerm.desc(t.updatedAt),
                    (t) => OrderingTerm.desc(t.createdAt),
                  ]))
                .get();
        return rows.map(_threadFromRow).toList();
      });

  Future<SideAskThread?> getThread(String threadId) =>
      _guard('读取侧问失败', () async {
        final row = await (_db.select(
          _db.sideAskThreads,
        )..where((t) => t.id.equals(threadId))).getSingleOrNull();
        return row == null ? null : _threadFromRow(row);
      });

  Stream<List<SideAskMessage>> watchMessages(String threadId) async* {
    try {
      final query = _db.select(_db.sideAskMessages)
        ..where((t) => t.threadId.equals(threadId))
        ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]);
      yield* query.watch().map((rows) => rows.map(_messageFromRow).toList());
    } on Failure {
      rethrow;
    } on Exception catch (error) {
      throw StorageFailure('读取侧问消息失败，请重试', cause: error);
    }
  }

  Future<List<SideAskMessage>> getMessages(String threadId) =>
      _guard('读取侧问消息失败', () async {
        final rows =
            await (_db.select(_db.sideAskMessages)
                  ..where((t) => t.threadId.equals(threadId))
                  ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
                .get();
        return rows.map(_messageFromRow).toList();
      });

  Future<SideAskThread> createThread({
    required String conversationId,
    required String title,
    bool includeMainContext = true,
    String lastPreview = '',
  }) => _guard('创建侧问失败', () async {
    final now = DateTime.now();
    final thread = SideAskThread(
      id: generateId(),
      conversationId: conversationId,
      title: title.trim().isEmpty ? '侧问' : title.trim(),
      lastPreview: derivePreview(lastPreview),
      includeMainContext: includeMainContext,
      createdAt: now,
      updatedAt: now,
    );
    await _db
        .into(_db.sideAskThreads)
        .insert(
          SideAskThreadsCompanion.insert(
            id: thread.id,
            conversationId: thread.conversationId,
            title: thread.title,
            lastPreview: Value(thread.lastPreview),
            includeMainContext: Value(thread.includeMainContext),
            createdAt: thread.createdAt,
            updatedAt: thread.updatedAt,
          ),
        );
    return thread;
  });

  Future<void> setIncludeMainContext(
    String threadId,
    bool includeMainContext,
  ) => _guard('更新侧问上下文设置失败', () async {
    await (_db.update(
      _db.sideAskThreads,
    )..where((t) => t.id.equals(threadId))).write(
      SideAskThreadsCompanion(includeMainContext: Value(includeMainContext)),
    );
  });

  Future<SideAskMessage> insertMessage({
    required String threadId,
    required SideAskRole role,
    required String content,
    String? reasoning,
    SideAskMessageStatus status = SideAskMessageStatus.completed,
    String? errorMessage,
    bool touchPreview = true,
  }) => _guard('保存侧问消息失败', () async {
    final now = DateTime.now();
    final message = SideAskMessage(
      id: generateId(),
      threadId: threadId,
      role: role,
      content: content,
      reasoning: reasoning,
      status: status,
      errorMessage: errorMessage,
      createdAt: now,
    );
    await _db.transaction(() async {
      await _db
          .into(_db.sideAskMessages)
          .insert(
            SideAskMessagesCompanion.insert(
              id: message.id,
              threadId: message.threadId,
              role: message.role,
              content: Value(message.content),
              reasoning: Value(message.reasoning),
              status: Value(message.status),
              errorMessage: Value(message.errorMessage),
              createdAt: message.createdAt,
            ),
          );
      final preview = derivePreview(content);
      await (_db.update(
        _db.sideAskThreads,
      )..where((t) => t.id.equals(threadId))).write(
        SideAskThreadsCompanion(
          updatedAt: Value(now),
          lastPreview: touchPreview && preview.isNotEmpty
              ? Value(preview)
              : const Value.absent(),
        ),
      );
    });
    return message;
  });

  Future<void> updateMessage(
    String messageId, {
    required String threadId,
    required String content,
    String? reasoning,
    required SideAskMessageStatus status,
    String? errorMessage,
  }) => _guard('更新侧问消息失败', () async {
    final now = DateTime.now();
    await _db.transaction(() async {
      final changed =
          await (_db.update(
            _db.sideAskMessages,
          )..where((t) => t.id.equals(messageId))).write(
            SideAskMessagesCompanion(
              content: Value(content),
              reasoning: Value(
                reasoning == null || reasoning.trim().isEmpty
                    ? null
                    : reasoning,
              ),
              status: Value(status),
              errorMessage: Value(errorMessage),
            ),
          );
      if (changed == 0) return;
      final preview = derivePreview(content);
      await (_db.update(
        _db.sideAskThreads,
      )..where((t) => t.id.equals(threadId))).write(
        SideAskThreadsCompanion(
          updatedAt: Value(now),
          lastPreview: preview.isNotEmpty
              ? Value(preview)
              : const Value.absent(),
        ),
      );
    });
  });

  Future<void> deleteThread(String threadId) => _guard('删除侧问失败', () async {
    await (_db.delete(
      _db.sideAskThreads,
    )..where((t) => t.id.equals(threadId))).go();
  });

  SideAskThread _threadFromRow(SideAskThreadRow row) => SideAskThread(
    id: row.id,
    conversationId: row.conversationId,
    title: row.title,
    lastPreview: row.lastPreview,
    includeMainContext: row.includeMainContext,
    createdAt: row.createdAt,
    updatedAt: row.updatedAt,
  );

  SideAskMessage _messageFromRow(SideAskMessageRow row) => SideAskMessage(
    id: row.id,
    threadId: row.threadId,
    role: row.role,
    content: row.content,
    reasoning: row.reasoning,
    status: row.status,
    errorMessage: row.errorMessage,
    createdAt: row.createdAt,
  );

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
Future<SideAskRepository> sideAskRepository(Ref ref) async =>
    SideAskRepository(await ref.watch(appDatabaseProvider.future));

@riverpod
Stream<List<SideAskThread>> sideAskThreads(
  Ref ref,
  String conversationId,
) async* {
  final repository = await ref.watch(sideAskRepositoryProvider.future);
  yield* repository.watchThreads(conversationId);
}

@riverpod
Stream<List<SideAskMessage>> sideAskMessages(Ref ref, String threadId) async* {
  final repository = await ref.watch(sideAskRepositoryProvider.future);
  yield* repository.watchMessages(threadId);
}
