import 'package:drift/drift.dart';

import 'app_database.dart';

/// Schema 26 → 27 保数据升级：
/// 为 `model_requests` 新增可空 `timing_json` 列，持久化每次模型请求的首字延迟、解码时长与生成速度口径。
Future<void> upgradeRequestTimingSchema(
  AppDatabase db,
  Migrator migrator,
) async {
  final cols = {
    for (final row
        in await db.customSelect('PRAGMA table_info("model_requests")').get())
      row.read<String>('name'),
  };
  if (!cols.contains('timing_json')) {
    await migrator.addColumn(db.modelRequests, db.modelRequests.timingJson);
  }
}
