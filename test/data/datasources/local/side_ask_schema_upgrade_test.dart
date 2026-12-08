import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/database_key.dart';
import 'package:phase/data/models/side_ask.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/side_ask_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:sqlite3/sqlite3.dart' as raw;

const _key = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

void main() {
  for (final background in [true, false]) {
    test(
      'schema 17 to 18 adds side_ask tables, reconciles streaming on reopen, and cascades on conversation delete ($background)',
      () async {
        final directory = Directory.systemTemp.createTempSync(
          'phase_side_ask_upgrade',
        );
        addTearDown(() => directory.deleteSync(recursive: true));
        final path = '${directory.path}/phase.sqlite';

        var db = openAppDatabase(path: path, hexKey: _key, background: false);
        final workspaces = WorkspaceRepository(db, directory);
        final conversations = ConversationRepository(
          db,
          workspaces: workspaces,
        );
        final conversation = await conversations.createConversation(
          title: '主对话保留测试',
        );
        await db.close();

        // 模拟老版本 schema 17（无侧问表）
        final old = raw.sqlite3.open(path)..execute(sqliteKeyPragma(_key));
        old.execute('DROP TABLE side_ask_messages');
        old.execute('DROP TABLE side_ask_threads');
        old.execute('PRAGMA user_version = 17');
        final convBefore = Map<String, Object?>.from(
          old.select('SELECT * FROM conversations').single,
        );
        old.close();

        // 首次升级 17 -> 18，写入侧问并留下一条未完成 streaming 消息以验证重开自愈
        db = openAppDatabase(path: path, hexKey: _key, background: background);
        late String threadId;
        late String streamingMsgId;
        try {
          expect(
            (await db.customSelect('SELECT * FROM conversations').getSingle())
                .data,
            convBefore,
          );
          expect(
            (await db.customSelect('PRAGMA user_version').getSingle())
                .read<int>('user_version'),
            db.schemaVersion,
          );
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

          final sideAsks = SideAskRepository(db);
          final thread = await sideAsks.createThread(
            conversationId: conversation.id,
            title: '词牌格律追问',
          );
          threadId = thread.id;
          await sideAsks.insertMessage(
            threadId: threadId,
            role: SideAskRole.user,
            content: '什么是平仄？',
          );
          final streaming = await sideAsks.insertMessage(
            threadId: threadId,
            role: SideAskRole.assistant,
            content: '平声与仄声…',
            status: SideAskMessageStatus.streaming,
          );
          streamingMsgId = streaming.id;

          // 确认侧问写入完全不污染主对话 messages 表
          expect(await db.select(db.messages).get(), isEmpty);
        } finally {
          await db.close();
        }

        // 重开数据库：streaming 状态应收口为 cancelled，且删除主会话级联清理侧问
        db = openAppDatabase(path: path, hexKey: _key, background: background);
        try {
          final sideAsks = SideAskRepository(db);
          final restoredMessages = await sideAsks.getMessages(threadId);
          expect(restoredMessages, hasLength(2));
          final assistant = restoredMessages.firstWhere(
            (m) => m.id == streamingMsgId,
          );
          expect(assistant.status, SideAskMessageStatus.cancelled);

          final repo = ConversationRepository(
            db,
            workspaces: WorkspaceRepository(db, directory),
          );
          await repo.deleteConversation(conversation.id);

          expect(await db.select(db.sideAskThreads).get(), isEmpty);
          expect(await db.select(db.sideAskMessages).get(), isEmpty);
          expect(
            await db.customSelect('PRAGMA foreign_key_check').get(),
            isEmpty,
          );
        } finally {
          await db.close();
        }
      },
    );
  }
}
