import 'dart:async';

import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../core/utils/logger.dart';
import '../datasources/local/app_database.dart';
import '../models/assistant.dart';
import '../models/memory_entry.dart';
import '../models/personalization.dart';
import 'row_mappers.dart';

part 'assistant_repository.g.dart';

/// 助手的读写；删除助手不删除已有会话。
class AssistantRepository {
  AssistantRepository(this._db);

  final AppDatabase _db;

  Stream<List<Assistant>> watchAssistants() {
    final query = _db.select(_db.assistants)
      ..orderBy([
        (t) => OrderingTerm.desc(t.id.equals(defaultAssistantId)),
        (t) => OrderingTerm.asc(t.createdAt),
      ]);
    return query.watch().map((rows) => rows.map(assistantFromRow).toList());
  }

  Future<List<Assistant>> getAssistants() async {
    final rows =
        await (_db.select(_db.assistants)..orderBy([
              (t) => OrderingTerm.desc(t.id.equals(defaultAssistantId)),
              (t) => OrderingTerm.asc(t.createdAt),
            ]))
            .get();
    return rows.map(assistantFromRow).toList();
  }

  Future<Assistant?> getById(String id) async {
    final row = await (_db.select(
      _db.assistants,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : assistantFromRow(row);
  }

  /// 确保内置助手存在；已存在时保留用户编辑。
  ///
  /// 全新创建默认助手时落库空覆盖 `const AssistantContextPolicy()`（JSON `'{}'`），
  /// 使其默认继承全局个性化与记忆策略，而非回退旧版禁用记忆。
  Future<Assistant> ensureDefault() async {
    return _guard('创建默认助手失败', () async {
      final existing = await getById(defaultAssistantId);
      if (existing != null) return existing;
      final assistant = Assistant(
        id: defaultAssistantId,
        name: defaultAssistantName,
        systemPrompt: '',
        contextPolicy: const AssistantContextPolicy(),
        createdAt: DateTime.now(),
      );
      await _db.into(_db.assistants).insert(assistantCompanion(assistant));
      return assistant;
    });
  }

  Future<Assistant> save(Assistant assistant) {
    return _guard('保存助手失败', () async {
      await _db
          .into(_db.assistants)
          .insertOnConflictUpdate(assistantCompanion(assistant));
      return assistant;
    });
  }

  /// 删除助手并把引用它的会话置空，会话本身保留。
  ///
  /// 若被删除助手属于私有或受限可见性助手，先将关联会话标记为
  /// `assistantVisibilityRestricted = true`，再清空 `assistantId` 并递增
  /// `digestSourceVersion`，避免解除绑定后历史对话意外对所有助手可见。
  Future<void> delete(String id) {
    return _guard('删除助手失败', () async {
      if (id == defaultAssistantId) {
        throw const OperationFailure('默认助手不能删除');
      }
      await _db.transaction(() async {
        final targetRow = await (_db.select(
          _db.assistants,
        )..where((t) => t.id.equals(id))).getSingleOrNull();
        final isRestricted =
            targetRow != null &&
            _isVisibilityRestrictedAssistant(assistantFromRow(targetRow));

        final affectedConvs = await (_db.select(
          _db.conversations,
        )..where((t) => t.assistantId.equals(id))).get();

        if (affectedConvs.isNotEmpty) {
          await (_db.update(
            _db.conversations,
          )..where((t) => t.assistantId.equals(id))).write(
            ConversationsCompanion.custom(
              assistantVisibilityRestricted: isRestricted
                  ? const Variable<bool>(true)
                  : null,
              assistantId: const Variable<String>(null),
              digestSourceVersion:
                  _db.conversations.digestSourceVersion + const Constant(1),
            ),
          );
          final affectedIds = [for (final conv in affectedConvs) conv.id];
          await (_db.delete(
            _db.conversationDigests,
          )..where((t) => t.conversationId.isIn(affectedIds))).go();
        }
        await (_db.delete(_db.assistants)..where((t) => t.id.equals(id))).go();
      });
    });
  }

  static bool _isVisibilityRestrictedAssistant(Assistant assistant) {
    if (assistant.conversationPrivacyEnabled) return true;
    final resolved = assistant.resolvedContextPolicy;
    if (resolved.personalizationEnabled == false) return true;
    if (resolved.recentConversationsEnabled == false) return true;
    if (resolved.crossConversationSearchEnabled == false) return true;
    if (resolved.memoryReadScope == MemoryAccessScope.none ||
        resolved.memoryReadScope == MemoryAccessScope.assistantOnly) {
      return true;
    }
    if (assistant.contextPolicy == null &&
        (assistant.memoryScope == MemoryScope.disabled ||
            assistant.memoryScope == MemoryScope.assistant)) {
      return true;
    }
    return false;
  }

  Future<T> _guard<T>(String message, Future<T> Function() action) async {
    try {
      return await action();
    } on Failure {
      rethrow;
    } on Exception catch (e, st) {
      AppLogger.error('$message (${e.runtimeType})', null, st);
      throw UnknownFailure(message, cause: e);
    }
  }
}

@Riverpod(keepAlive: true)
Future<AssistantRepository> assistantRepository(Ref ref) async {
  final database = await ref.watch(appDatabaseProvider.future);
  return AssistantRepository(database);
}
