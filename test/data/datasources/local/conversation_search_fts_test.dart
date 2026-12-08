import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/attachment_storage.dart';
import 'package:phase/data/datasources/local/conversation_search_fts.dart';
import 'package:phase/data/datasources/local/database_key.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/project_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

void main() {
  const dbKey =
      '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('phase_fts5_search_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  ConversationRepository createRepo(AppDatabase db, String attSubdir) =>
      ConversationRepository(
        db,
        workspaces: WorkspaceRepository(db, tempDir),
        attachments: AttachmentStorage(
          Directory(p.join(tempDir.path, attSubdir)),
        ),
      );

  for (final background in [false, true]) {
    test(
      'Drift v20 升级至 v21 创建 FTS5 索引表并回填既有消息 (background=$background)',
      () async {
        final dbPath = p.join(tempDir.path, 'legacy_v20_$background.sqlite');
        final seedDb = openAppDatabase(
          path: dbPath,
          hexKey: dbKey,
          background: false,
        );
        final seedRepo = createRepo(seedDb, 'att_seed_$background');
        final conv = await seedRepo.createConversation(title: '历史设计评审');
        await seedRepo.appendMessage(
          ChatMessage(
            id: 'm-user',
            conversationId: conv.id,
            role: ChatRole.user,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '梳理 SQLite 全文索引方案')],
            createdAt: DateTime(2026, 12, 8, 10),
          ),
        );
        await seedRepo.appendMessage(
          ChatMessage(
            id: 'm-assistant',
            conversationId: conv.id,
            parentId: 'm-user',
            role: ChatRole.assistant,
            status: MessageStatus.completed,
            parts: const [
              ReasoningPart(publicText: '内部推理不应污染正文搜索'),
              TextPart(text: '推荐使用 FTS5 配合中文单字分词与 BM25 排序。'),
            ],
            createdAt: DateTime(2026, 12, 8, 10, 1),
          ),
        );
        await seedDb.close();

        // 模拟真实 v20 库：移除 v21 新增的 FTS 虚表、映射表与索引并将 user_version 置回 20。
        final raw = sqlite3.sqlite3.open(dbPath)
          ..execute(sqliteKeyPragma(dbKey));
        raw.execute(
          'DROP INDEX IF EXISTS idx_message_search_fts_conversation;',
        );
        raw.execute('DROP TABLE IF EXISTS message_search_fts;');
        raw.execute('DROP TABLE IF EXISTS message_search_fts_index;');
        raw.execute('PRAGMA user_version = 20;');
        raw.close();

        final db = openAppDatabase(
          path: dbPath,
          hexKey: dbKey,
          background: background,
        );
        addTearDown(db.close);
        final repo = createRepo(db, 'att_open_$background');

        expect(
          (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
            'user_version',
          ),
          db.schemaVersion,
        );

        // 升级后无需手工重建，既有消息即可命中单字、双字、英文前缀及中英混排搜索。
        final twoChar = await repo.searchConversations('分词');
        expect(twoChar, hasLength(1));
        expect(twoChar.single.conversation.id, conv.id);
        expect(twoChar.single.matchedMessageId, 'm-assistant');
        expect(twoChar.single.matchedMessageRole, ChatRole.assistant);
        expect(twoChar.single.snippet, contains('分词'));

        final singleChar = await repo.searchConversations('案');
        expect(singleChar, hasLength(1));
        expect(singleChar.single.matchedMessageId, 'm-user');

        final prefixHits = await repo.searchConversations('sql');
        expect(prefixHits, hasLength(1));
        expect(prefixHits.single.matchedMessageId, 'm-user');

        final mixedHits = await repo.searchConversations('FTS5 排序');
        expect(mixedHits, hasLength(1));
        expect(mixedHits.single.matchedMessageId, 'm-assistant');

        // 思考过程 ReasoningPart 不写入正文索引，避免噪声命中。
        final reasoningOnly = await repo.searchConversations('内部推理');
        expect(reasoningOnly, isEmpty);
      },
    );
  }

  test('FTS5 搜索支持同步增删改、过滤流式/系统/工具消息、特殊字符安全及分桶排序', () async {
    final db = openAppDatabase(
      path: p.join(tempDir.path, 'search_full.sqlite'),
      hexKey: dbKey,
    );
    addTearDown(db.close);
    final workspaces = WorkspaceRepository(db, tempDir);
    final repo = ConversationRepository(
      db,
      workspaces: workspaces,
      attachments: AttachmentStorage(
        Directory(p.join(tempDir.path, 'att_full')),
      ),
    );
    final projects = ProjectRepository(db, workspaces);
    final project = await projects.create('路由重构');

    final titleAndBody = await repo.createConversation(title: '巧月分支切换设计');
    final titleOnly = await repo.createConversation(title: '巧月主题规范');
    final bodyOnly = await repo.createProjectConversation(
      project.id,
      title: '普通讨论',
    );

    await repo.appendMessage(
      ChatMessage(
        id: 'm1',
        conversationId: titleAndBody.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '梳理巧月分支切换交互')],
        createdAt: DateTime(2026, 12, 8, 10),
      ),
    );
    await repo.appendMessage(
      ChatMessage(
        id: 'm2',
        conversationId: bodyOnly.id,
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '项目内首次提到巧月配色')],
        createdAt: DateTime(2026, 12, 8, 11),
      ),
    );
    await repo.appendMessage(
      ChatMessage(
        id: 'm3',
        conversationId: bodyOnly.id,
        parentId: 'm2',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '第二次补充巧月丝线动效细节')],
        createdAt: DateTime(2026, 12, 8, 11, 1),
      ),
    );
    // 流式、system、tool 消息均不入索引。
    await repo.appendMessage(
      ChatMessage(
        id: 'm-streaming',
        conversationId: titleOnly.id,
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        parts: const [TextPart(text: '流式草稿独特词条StreamingOnly')],
        createdAt: DateTime(2026, 12, 8, 12),
      ),
    );
    await repo.appendMessage(
      ChatMessage(
        id: 'm-sys',
        conversationId: titleOnly.id,
        role: ChatRole.system,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '系统独有词条SystemOnly')],
        createdAt: DateTime(2026, 12, 8, 12, 1),
      ),
    );
    await repo.appendMessage(
      ChatMessage(
        id: 'm-tool',
        conversationId: titleOnly.id,
        role: ChatRole.tool,
        status: MessageStatus.completed,
        parts: const [
          ToolResultPart(toolCallId: 'tc1'),
          TextPart(text: '工具角色独有词条ToolOnly'),
        ],
        createdAt: DateTime(2026, 12, 8, 12, 2),
      ),
    );

    // 排序分桶：标题+正文 > 仅标题 > 仅正文。
    final ranked = await repo.searchConversations('巧月');
    expect(ranked.map((h) => h.conversation.id), [
      titleAndBody.id,
      titleOnly.id,
      bodyOnly.id,
    ]);
    expect(ranked[0].titleMatched, isTrue);
    expect(ranked[0].matchedMessageId, 'm1');
    expect(ranked[1].titleMatched, isTrue);
    expect(ranked[1].matchedMessageId, isNull);
    expect(ranked[2].titleMatched, isFalse);
    expect(ranked[2].matchCount, 2);
    expect(ranked[2].projectName, '路由重构');

    // 项目范围搜索只返回该项目内会话。
    final scoped = await repo.searchConversations('巧月', projectId: project.id);
    expect(scoped.map((h) => h.conversation.id), [bodyOnly.id]);

    // 流式、系统、工具消息不命中；流式完结后 updateMessage 立即入索引。
    expect(await repo.searchConversations('StreamingOnly'), isEmpty);
    expect(await repo.searchConversations('SystemOnly'), isEmpty);
    expect(await repo.searchConversations('ToolOnly'), isEmpty);

    await repo.updateMessage(
      messageId: 'm-streaming',
      parts: const [TextPart(text: '流式草稿独特词条StreamingOnly')],
      status: MessageStatus.completed,
    );
    final afterFinalize = await repo.searchConversations('StreamingOnly');
    expect(afterFinalize, hasLength(1));
    expect(afterFinalize.single.matchedMessageId, 'm-streaming');

    // FTS5 保留符号/注入式查询不抛异常。
    expect(
      await repo.searchConversations('foo:bar (baz) "qux" * -NOT NEAR/3 ^'),
      isEmpty,
    );
    expect(buildFtsMatchQuery('   "" () : * '), isNull);

    // 删除会话后同步清除 FTS5 索引记录。
    await repo.deleteConversation(titleAndBody.id);
    final afterDelete = await repo.searchConversations('巧月');
    expect(afterDelete.map((h) => h.conversation.id), [
      titleOnly.id,
      bodyOnly.id,
    ]);
  });

  test('摘要截取准确围绕命中词并添加省略号', () {
    final longText = '${'前置说明' * 20}这里记录了核心关键词分叉策略与分支记忆细节${'后续补充' * 20}';
    final snippet = buildSearchSnippet(longText, '分叉策略');
    expect(snippet, contains('分叉策略'));
    expect(snippet.startsWith('…'), isTrue);
    expect(snippet.endsWith('…'), isTrue);
  });
}
