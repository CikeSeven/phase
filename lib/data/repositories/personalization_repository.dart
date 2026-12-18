import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../datasources/local/app_database.dart';
import '../models/personalization.dart';

part 'personalization_repository.g.dart';

/// 全局个性化配置仓储（用户档案、自定义指令、交流风格、记忆/会话参考策略、预算与 Dreaming）。
///
/// 数据持久化在 SQLCipher 加密库 `personalization_configs` 表中，避免将用户个人背景存入明文偏好文件。
class PersonalizationRepository {
  PersonalizationRepository(this.db);

  static const defaultConfigId = 'global';
  final AppDatabase db;

  Stream<GlobalPersonalizationSettings> watch() async* {
    try {
      yield* (db.select(db.personalizationConfigs)
            ..where((t) => t.id.equals(defaultConfigId)))
          .watchSingleOrNull()
          .map(_decodeRow);
    } on Failure {
      rethrow;
    } on Exception catch (error) {
      throw StorageFailure('读取个性化配置失败', cause: error);
    }
  }

  Future<GlobalPersonalizationSettings> load() => _guard(() async {
    final row = await (db.select(
      db.personalizationConfigs,
    )..where((t) => t.id.equals(defaultConfigId))).getSingleOrNull();
    return _decodeRow(row);
  });

  Future<GlobalPersonalizationSettings> save(
    GlobalPersonalizationSettings settings,
  ) => _guard(() async {
    final now = DateTime.now();
    final next = settings.copyWith(updatedAt: now);
    await db
        .into(db.personalizationConfigs)
        .insertOnConflictUpdate(
          PersonalizationConfigsCompanion(
            id: const Value(defaultConfigId),
            payloadJson: Value(jsonEncode(next.toJson())),
            updatedAt: Value(now),
          ),
        );
    return next;
  });

  /// 便捷局部更新：在事务内读取最新配置后应用变更，避免并发写覆盖。
  Future<GlobalPersonalizationSettings> update(
    GlobalPersonalizationSettings Function(
      GlobalPersonalizationSettings current,
    )
    transform,
  ) => _guard(
    () => db.transaction(() async {
      final current = await load();
      final next = transform(current);
      return save(next);
    }),
  );

  GlobalPersonalizationSettings _decodeRow(PersonalizationConfigRow? row) {
    if (row == null || row.payloadJson.isEmpty) {
      return const GlobalPersonalizationSettings();
    }
    try {
      final decoded = jsonDecode(row.payloadJson);
      if (decoded is Map<String, dynamic>) {
        return GlobalPersonalizationSettings.fromJson(
          decoded,
          updatedAt: row.updatedAt,
        );
      }
    } on FormatException {
      // 损坏时回退安全默认值，不阻断启动或对话。
    }
    return const GlobalPersonalizationSettings();
  }

  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on Failure {
      rethrow;
    } on Exception catch (error) {
      throw StorageFailure('读写个性化配置失败', cause: error);
    }
  }
}

@Riverpod(keepAlive: true)
Future<PersonalizationRepository> personalizationRepository(Ref ref) async =>
    PersonalizationRepository(await ref.watch(appDatabaseProvider.future));

@riverpod
Stream<GlobalPersonalizationSettings> personalizationSettings(Ref ref) async* {
  yield* (await ref.watch(personalizationRepositoryProvider.future)).watch();
}
