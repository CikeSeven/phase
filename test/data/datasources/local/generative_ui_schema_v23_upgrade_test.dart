import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/database_key.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:sqlite3/sqlite3.dart' as raw;

const _hexKey =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

void main() {
  test(
    'schema 22 → 23 加密迁移保留已有助手并新增 generative_ui_enabled 与 generated_ui_states',
    () async {
      final dir = Directory.systemTemp.createTempSync('phase_v23_upgrade');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/phase.sqlite';

      var db = openAppDatabase(path: path, hexKey: _hexKey, background: false);
      final assistants = AssistantRepository(db);
      final created = await assistants.save(
        Assistant(
          id: 'asst-legacy',
          name: '测试助手',
          systemPrompt: '简明',
          createdAt: DateTime(2026, 12, 17, 10),
        ),
      );
      await db.close();

      // 模拟真实 v22 库：移除 generated_ui_states 与 assistants.generative_ui_enabled
      final fixture = raw.sqlite3.open(path)..execute(sqliteKeyPragma(_hexKey));
      try {
        fixture.execute('PRAGMA foreign_keys = OFF');
        fixture.execute('DROP TABLE IF EXISTS generated_ui_states');
        fixture.execute(
          'CREATE TABLE assistants_v22 ('
          'id TEXT NOT NULL PRIMARY KEY, '
          'name TEXT NOT NULL, '
          'system_prompt TEXT NOT NULL DEFAULT \'\', '
          'default_selection_json TEXT NULL, '
          'mcp_server_ids_json TEXT NOT NULL DEFAULT \'[]\', '
          'memory_scope TEXT NOT NULL DEFAULT \'disabled\', '
          'skill_ids_json TEXT NOT NULL DEFAULT \'[]\', '
          'created_at INTEGER NOT NULL)',
        );
        fixture.execute(
          'INSERT INTO assistants_v22 '
          'SELECT id, name, system_prompt, default_selection_json, '
          'mcp_server_ids_json, memory_scope, skill_ids_json, created_at '
          'FROM assistants',
        );
        fixture.execute('DROP TABLE assistants');
        fixture.execute('ALTER TABLE assistants_v22 RENAME TO assistants');
        fixture.execute('PRAGMA user_version = 22');
        fixture.execute('PRAGMA foreign_keys = ON');
      } finally {
        fixture.close();
      }

      // 连续两次打开验证 v22 → v23 迁移幂等与默认值完整
      for (var reopen = 0; reopen < 2; reopen++) {
        db = openAppDatabase(path: path, hexKey: _hexKey, background: false);
        try {
          expect(
            (await db.customSelect('PRAGMA user_version').getSingle())
                .data
                .values
                .single,
            db.schemaVersion,
          );
          final tables = {
            for (final row
                in await db
                    .customSelect(
                      "SELECT name FROM sqlite_master WHERE type = 'table'",
                    )
                    .get())
              row.read<String>('name'),
          };
          expect(tables, contains('generated_ui_states'));

          final cols = {
            for (final row
                in await db
                    .customSelect('PRAGMA table_info("assistants")')
                    .get())
              row.read<String>('name'),
          };
          expect(cols, contains('generative_ui_enabled'));

          final restored = await AssistantRepository(db).getById(created.id);
          expect(restored, isNotNull);
          expect(restored!.name, '测试助手');
          expect(restored.generativeUiEnabled, isTrue);
        } finally {
          await db.close();
        }
      }
    },
  );
}
