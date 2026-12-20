import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/repositories/assistant_repository.dart';

void main() {
  test(
    'schema v31 → v32 保数据升级补齐 assistants.conversation_privacy_enabled 列并持久化往返',
    () async {
      final dir = Directory.systemTemp.createTempSync('phase_v32_upgrade');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });

      final hexKey = '0123456789abcdef' * 4;
      final dbPath = p.join(dir.path, 'phase.sqlite');

      final bootstrap = openAppDatabase(
        path: dbPath,
        hexKey: hexKey,
        background: false,
      );
      await bootstrap.customStatement('PRAGMA foreign_keys = OFF;');
      await bootstrap.customStatement('DROP TABLE IF EXISTS assistants;');
      await bootstrap.customStatement('''
      CREATE TABLE assistants (
        id TEXT NOT NULL PRIMARY KEY,
        name TEXT NOT NULL,
        avatar TEXT,
        bio TEXT NOT NULL DEFAULT '',
        identity TEXT NOT NULL DEFAULT '',
        persona TEXT NOT NULL DEFAULT '',
        style_override TEXT,
        system_prompt TEXT NOT NULL DEFAULT '',
        default_selection_json TEXT,
        mcp_server_ids_json TEXT NOT NULL DEFAULT '[]',
        memory_scope TEXT NOT NULL DEFAULT 'disabled',
        context_policy_json TEXT,
        skill_ids_json TEXT NOT NULL DEFAULT '[]',
        generative_ui_enabled INTEGER NOT NULL DEFAULT 1,
        behavior_template_config_json TEXT,
        writing_block_enabled INTEGER NOT NULL DEFAULT 1,
        created_at INTEGER NOT NULL
      );
    ''');
      await bootstrap.customStatement('''
      INSERT INTO assistants (
        id, name, bio, identity, persona, system_prompt,
        mcp_server_ids_json, memory_scope, context_policy_json,
        skill_ids_json, generative_ui_enabled, writing_block_enabled, created_at
      )
      VALUES (
        'a-legacy-31', '旧版助手', '升级前助手', '', '', '保持简洁',
        '[]', 'assistantAndGlobal', '{}',
        '[]', 1, 1, 1700000000
      );
    ''');
      await bootstrap.customStatement('PRAGMA user_version = 31;');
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
      expect(upgraded.schemaVersion, greaterThanOrEqualTo(32));

      final repo = AssistantRepository(upgraded);
      final loaded = await repo.getById('a-legacy-31');
      expect(loaded, isNotNull);
      expect(loaded!.name, '旧版助手');
      expect(loaded.bio, '升级前助手');
      expect(loaded.conversationPrivacyEnabled, isFalse);

      await repo.save(loaded.copyWith(conversationPrivacyEnabled: true));
      final updated = await repo.getById('a-legacy-31');
      expect(updated, isNotNull);
      expect(updated!.conversationPrivacyEnabled, isTrue);

      await repo.save(
        Assistant(
          id: 'a-new-private',
          name: '新建隐私助手',
          systemPrompt: '',
          conversationPrivacyEnabled: true,
          createdAt: DateTime(2026, 12, 20),
        ),
      );
      final created = await repo.getById('a-new-private');
      expect(created, isNotNull);
      expect(created!.conversationPrivacyEnabled, isTrue);
    },
  );
}
