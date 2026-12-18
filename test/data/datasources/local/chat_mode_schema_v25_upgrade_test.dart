import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/database_key.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/conversation_branch.dart';
import 'package:phase/data/models/conversation_mode.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:sqlite3/sqlite3.dart' as raw;

const _hexKey =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

void main() {
  for (final background in [false, true]) {
    test(
      'schema 24 → 25 加密迁移保留旧会话为 Agent、消息归属根分支、建齐三张新表与索引且重复打开幂等 ($background)',
      () async {
        final dir = Directory.systemTemp.createTempSync(
          'phase_v25_upgrade_${background ? 'bg' : 'fg'}',
        );
        addTearDown(() => dir.deleteSync(recursive: true));
        final path = '${dir.path}/phase.sqlite';

        var db = openAppDatabase(
          path: path,
          hexKey: _hexKey,
          background: false,
        );
        final workspaces = WorkspaceRepository(db, dir);
        final conversations = ConversationRepository(
          db,
          workspaces: workspaces,
        );
        final assistants = AssistantRepository(db);
        final now = DateTime(2026, 12, 1);

        await assistants.save(
          Assistant(
            id: 'a-legacy',
            name: '旧版自定义助手',
            systemPrompt: '你是资深工程师',
            createdAt: now,
          ),
        );
        final conv = await conversations.createConversation(
          title: '旧会话',
          assistantId: 'a-legacy',
        );
        await conversations.appendMessage(
          ChatMessage(
            id: 'm-1',
            conversationId: conv.id,
            role: ChatRole.user,
            parts: const [TextPart(text: '旧分支消息')],
            createdAt: now,
          ),
        );
        await db.close();

        // 回退至真实 v24 结构：移除 v25 新增列与 3 张新表，恢复 user_version = 24。
        final fixture = raw.sqlite3.open(path)
          ..execute(sqliteKeyPragma(_hexKey));
        try {
          fixture.execute('PRAGMA foreign_keys = OFF');
          for (final index in [
            'idx_conversation_branches_conv',
            'idx_messages_branch',
            'idx_writing_block_states_conv',
            'idx_writing_block_states_msg',
            'idx_writing_block_states_unique',
            'idx_queued_chat_messages_conv',
          ]) {
            fixture.execute('DROP INDEX IF EXISTS $index');
          }
          for (final table in [
            'conversation_branches',
            'writing_block_states',
            'queued_chat_messages',
            'composer_drafts',
          ]) {
            fixture.execute('DROP TABLE IF EXISTS $table');
          }
          fixture.execute(
            'ALTER TABLE conversations DROP COLUMN conversation_mode',
          );
          fixture.execute('ALTER TABLE messages DROP COLUMN branch_id');
          fixture.execute(
            'ALTER TABLE assistants DROP COLUMN behavior_template_config_json',
          );
          fixture.execute(
            'ALTER TABLE assistants DROP COLUMN writing_block_enabled',
          );
          fixture.execute('PRAGMA user_version = 24');
          fixture.execute('PRAGMA foreign_keys = ON');
        } finally {
          fixture.close();
        }

        // 打开触发 v24 → v25 迁移，并验证升级后数据语义与完整性。
        for (var attempt = 0; attempt < 2; attempt++) {
          db = openAppDatabase(
            path: path,
            hexKey: _hexKey,
            background: background,
          );
          try {
            final upgradedWorkspaces = WorkspaceRepository(db, dir);
            final upgradedConvs = ConversationRepository(
              db,
              workspaces: upgradedWorkspaces,
            );
            final upgradedAssistants = AssistantRepository(db);

            final thread = await upgradedConvs.getThread(conv.id);
            expect(thread, isNotNull);
            // 旧会话迁移必须保留原有 Agent 行为。
            expect(
              thread!.conversation.conversationMode,
              ConversationMode.agent,
            );
            expect(thread.messages, hasLength(1));
            expect(thread.messages.single.branchId, kRootBranchId);

            final assistant = await upgradedAssistants.getById('a-legacy');
            expect(assistant, isNotNull);
            expect(assistant!.systemPrompt, '你是资深工程师');
            expect(assistant.behaviorTemplateConfig, isNull);
            expect(assistant.writingBlockEnabled, isTrue);

            final tables = {
              for (final row
                  in await db
                      .customSelect(
                        "SELECT name FROM sqlite_master WHERE type = 'table'",
                      )
                      .get())
                row.read<String>('name'),
            };
            expect(
              tables,
              containsAll([
                'conversation_branches',
                'writing_block_states',
                'queued_chat_messages',
              ]),
            );

            final version =
                (await db.customSelect('PRAGMA user_version').getSingle())
                    .read<int>('user_version');
            expect(version, db.schemaVersion);
            expect(db.schemaVersion, greaterThanOrEqualTo(25));
            expect(
              await db.customSelect('PRAGMA foreign_key_check').get(),
              isEmpty,
            );
            expect(
              (await db.customSelect('PRAGMA quick_check').getSingle())
                  .data
                  .values
                  .single,
              'ok',
            );
          } finally {
            await db.close();
          }
        }
      },
    );
  }
}
