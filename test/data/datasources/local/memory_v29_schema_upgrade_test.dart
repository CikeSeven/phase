import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/repositories/personalization_repository.dart';

void main() {
  test('schema v28 → v29 保数据升级补齐检查点调度冷却列并保留旧用户近期会话设置', () async {
    final dir = Directory.systemTemp.createTempSync('phase_v29_upgrade');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    final hexKey = '0123456789abcdef' * 4;
    final dbPath = p.join(dir.path, 'phase.sqlite');

    // 先建一个干净的加密库，再通过同一加密连接将表结构回退至 v28 并设置 user_version = 28。
    final bootstrap = openAppDatabase(
      path: dbPath,
      hexKey: hexKey,
      background: false,
    );
    await bootstrap.customStatement('PRAGMA foreign_keys = OFF;');
    await bootstrap.customStatement(
      'DROP TABLE IF EXISTS memory_consolidation_checkpoints;',
    );
    await bootstrap.customStatement('''
      CREATE TABLE memory_consolidation_checkpoints (
        conversation_id TEXT NOT NULL PRIMARY KEY,
        last_message_id TEXT,
        last_message_at INTEGER,
        message_count INTEGER NOT NULL DEFAULT 0,
        version_hash TEXT NOT NULL DEFAULT '',
        updated_at INTEGER NOT NULL
      );
    ''');
    await bootstrap.customStatement('''
      INSERT INTO conversations (id, title, created_at, updated_at)
      VALUES ('c-old', '旧会话', 1700000000, 1700000000);
    ''');
    await bootstrap.customStatement('''
      INSERT INTO memory_consolidation_checkpoints
        (conversation_id, last_message_id, message_count, version_hash, updated_at)
      VALUES ('c-old', 'm-old-1', 6, 'h-old', 1700000000);
    ''');
    await bootstrap.customStatement(
      '''
      INSERT OR REPLACE INTO personalization_configs (id, payload_json, updated_at)
      VALUES ('global', ?, 1700000000);
    ''',
      [
        jsonEncode({
          'personalizationEnabled': true,
          'memoryEnabled': true,
          'recall': {'recentConversationsEnabled': true},
        }),
      ],
    );
    await bootstrap.customStatement('PRAGMA user_version = 28;');
    await bootstrap.close();

    final upgraded = openAppDatabase(
      path: dbPath,
      hexKey: hexKey,
      background: false,
    );
    addTearDown(upgraded.close);

    final versionRow = await upgraded
        .customSelect('PRAGMA user_version')
        .getSingle();
    expect(versionRow.read<int>('user_version'), upgraded.schemaVersion);
    expect(upgraded.schemaVersion, greaterThanOrEqualTo(29));

    final cols = {
      for (final row
          in await upgraded
              .customSelect(
                'PRAGMA table_info("memory_consolidation_checkpoints")',
              )
              .get())
        row.read<String>('name'),
    };
    expect(
      cols,
      containsAll([
        'pending_last_message_id',
        'pending_message_count',
        'due_at',
        'last_activity_at',
        'failed_batch_hash',
        'consecutive_failures',
        'next_retry_at',
        'last_failure_reason',
      ]),
    );

    final existingCp = await upgraded
        .customSelect(
          "SELECT last_message_id, message_count, consecutive_failures FROM memory_consolidation_checkpoints WHERE conversation_id = 'c-old'",
        )
        .getSingle();
    expect(existingCp.read<String>('last_message_id'), 'm-old-1');
    expect(existingCp.read<int>('message_count'), 6);
    expect(existingCp.read<int>('consecutive_failures'), 0);

    // 旧配置未显式存 recentConversationLimit 时回填旧默认值 10，不强行切走旧用户行为。
    final settings = await PersonalizationRepository(upgraded).load();
    expect(settings.recall.recentConversationLimit, 10);
  });
}
