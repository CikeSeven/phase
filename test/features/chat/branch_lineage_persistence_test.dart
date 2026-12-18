import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/conversation_branch.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/generated_ui_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/generative_ui/models/ui_state_record.dart';

import '../../support/test_database.dart';

void main() {
  late AppDatabase db;
  late ConversationRepository conversations;
  late GeneratedUiRepository uiStates;

  setUp(() async {
    final fixture = createTestDatabase(name: 'branch_lineage_persistence');
    db = fixture.database;
    conversations = ConversationRepository(
      db,
      workspaces: WorkspaceRepository(db, fixture.directory),
    );
    uiStates = GeneratedUiRepository(db);
    addTearDown(() async {
      await db.close();
      fixture.directory.deleteSync(recursive: true);
    });
  });

  test('首次分叉、嵌套分叉与新增兄弟分支时既有分支标识零漂移，且血缘链准确', () async {
    final conv = await conversations.createConversation(title: '分支测试');
    final u1 = await conversations.appendMessage(
      ChatMessage(
        id: 'u1',
        conversationId: conv.id,
        role: ChatRole.user,
        parts: const [TextPart(text: '第一问')],
        createdAt: DateTime(2026, 12, 18, 10, 0),
      ),
    );
    final a1 = await conversations.appendMessage(
      ChatMessage(
        id: 'a1',
        conversationId: conv.id,
        parentId: u1.id,
        role: ChatRole.assistant,
        parts: const [TextPart(text: '原回答')],
        createdAt: DateTime(2026, 12, 18, 10, 1),
      ),
    );
    expect(u1.branchId, kRootBranchId);
    expect(a1.branchId, kRootBranchId);
    expect(await conversations.listBranches(conv.id), isEmpty);

    // 首次分叉（在 u1 下新增兄弟回答 a1_b）：旧分支 a1 保持 '' 零漂移，新分支获得持久 UUID
    final a1b = await conversations.appendMessage(
      ChatMessage(
        id: 'a1_b',
        conversationId: conv.id,
        parentId: u1.id,
        role: ChatRole.assistant,
        parts: const [TextPart(text: '分支 B 回答')],
        createdAt: DateTime(2026, 12, 18, 10, 2),
      ),
    );
    expect(a1b.branchId, isNot(kRootBranchId));
    // 分支 B 上的线性后续消息继承 B 的 branchId
    final u2b = await conversations.appendMessage(
      ChatMessage(
        id: 'u2_b',
        conversationId: conv.id,
        parentId: a1b.id,
        role: ChatRole.user,
        parts: const [TextPart(text: '继续分支 B')],
        createdAt: DateTime(2026, 12, 18, 10, 3),
      ),
    );
    expect(u2b.branchId, a1b.branchId);

    // 嵌套分叉（在 a1_b 下新增兄弟 u2_c）：分支 B 保持不变，分支 C 指向父分支 B
    final u2c = await conversations.appendMessage(
      ChatMessage(
        id: 'u2_c',
        conversationId: conv.id,
        parentId: a1b.id,
        role: ChatRole.user,
        parts: const [TextPart(text: '嵌套分支 C')],
        createdAt: DateTime(2026, 12, 18, 10, 4),
      ),
    );
    expect(u2c.branchId, isNot(kRootBranchId));
    expect(u2c.branchId, isNot(a1b.branchId));

    // 在 u1 下再新增第 3 个兄弟分支：旧根分支与分支 B、C 均保持原 ID 零漂移
    final a1d = await conversations.appendMessage(
      ChatMessage(
        id: 'a1_d',
        conversationId: conv.id,
        parentId: u1.id,
        role: ChatRole.assistant,
        parts: const [TextPart(text: '分支 D')],
        createdAt: DateTime(2026, 12, 18, 10, 5),
      ),
    );
    expect(a1d.branchId, isNot(a1b.branchId));

    final lineage = await conversations.getBranchLineage(conv.id);
    expect(lineage.ancestorChain(u2c.branchId), [
      u2c.branchId,
      a1b.branchId,
      kRootBranchId,
    ]);
    final thread = (await conversations.getThread(conv.id))!;
    final a1Row = thread.messages.firstWhere((m) => m.id == 'a1');
    final u2bRow = thread.messages.firstWhere((m) => m.id == 'u2_b');
    expect(a1Row.branchId, kRootBranchId);
    expect(u2bRow.branchId, a1b.branchId);
  });

  test(
    'UI 状态按血缘继承 + Copy-on-Write 隔离，且 Fork / Duplicate 使用确定性主键正确迁移',
    () async {
      final conv = await conversations.createConversation(title: 'COW 测试');
      final u1 = await conversations.appendMessage(
        ChatMessage(
          id: 'u1',
          conversationId: conv.id,
          role: ChatRole.user,
          parts: const [TextPart(text: '生成配置面板')],
          createdAt: DateTime(2026, 12, 18, 11, 0),
        ),
      );
      final a1 = await conversations.appendMessage(
        ChatMessage(
          id: 'a1',
          conversationId: conv.id,
          parentId: u1.id,
          role: ChatRole.assistant,
          parts: const [TextPart(text: '面板')],
          createdAt: DateTime(2026, 12, 18, 11, 1),
        ),
      );

      // 在根分支写入祖先消息 a1 上的 UI 状态与文案块状态
      await uiStates.upsert(
        GeneratedUiStateRecord(
          id: GeneratedUiRepository.recordId(
            conversationId: conv.id,
            branchScopeKey: kRootBranchId,
            blockId: 'blk-1',
          ),
          conversationId: conv.id,
          messageId: a1.id,
          branchScopeKey: kRootBranchId,
          uiId: 'cfg',
          blockId: 'blk-1',
          revision: 1,
          values: const {'theme': 'light'},
          updatedAt: DateTime(2026, 12, 18, 11, 2),
        ),
      );
      await db
          .into(db.writingBlockStates)
          .insert(
            WritingBlockStatesCompanion.insert(
              id: '${conv.id}::$kRootBranchId::${a1.id}::draft-1',
              conversationId: conv.id,
              branchId: const Value(kRootBranchId),
              messageId: a1.id,
              blockId: 'draft-1',
              draftId: 'doc-1',
              activeVersionId: const Value('v1'),
              versionsJson: const Value('[]'),
              localDraftText: const Value('根分支草稿'),
              updatedAt: DateTime(2026, 12, 18, 11, 2),
            ),
          );

      // 在 a1 下先后建两个分支
      await conversations.appendMessage(
        ChatMessage(
          id: 'u2_root',
          conversationId: conv.id,
          parentId: a1.id,
          role: ChatRole.user,
          parts: const [TextPart(text: '继续根分支')],
          createdAt: DateTime(2026, 12, 18, 11, 3),
        ),
      );
      final u2b = await conversations.appendMessage(
        ChatMessage(
          id: 'u2_b',
          conversationId: conv.id,
          parentId: a1.id,
          role: ChatRole.user,
          parts: const [TextPart(text: '切去分支 B')],
          createdAt: DateTime(2026, 12, 18, 11, 4),
        ),
      );
      final a2b = await conversations.appendMessage(
        ChatMessage(
          id: 'a2_b',
          conversationId: conv.id,
          parentId: u2b.id,
          role: ChatRole.assistant,
          parts: const [TextPart(text: '分支 B 回复')],
          createdAt: DateTime(2026, 12, 18, 11, 4, 30),
        ),
      );
      final branchB = u2b.branchId;
      expect(branchB, isNot(kRootBranchId));
      expect(a2b.branchId, branchB);

      // 子分支 B 未编辑前无缝继承根分支 UI 状态
      final inherited = await uiStates.listByConversation(
        conv.id,
        branchScopeKey: branchB,
      );
      expect(inherited['blk-1']?.values['theme'], 'light');

      // 子分支 B 执行 Copy-on-Write 修改 blk-1：根分支原状态保持 'light' 不受影响
      await uiStates.upsert(
        GeneratedUiStateRecord(
          id: GeneratedUiRepository.recordId(
            conversationId: conv.id,
            branchScopeKey: branchB,
            blockId: 'blk-1',
          ),
          conversationId: conv.id,
          messageId: a1.id,
          branchScopeKey: branchB,
          uiId: 'cfg',
          blockId: 'blk-1',
          revision: 2,
          values: const {'theme': 'dark'},
          updatedAt: DateTime(2026, 12, 18, 11, 5),
        ),
      );
      expect(
        (await uiStates.getByBlock(
          conversationId: conv.id,
          blockId: 'blk-1',
          branchScopeKey: branchB,
        ))?.values['theme'],
        'dark',
      );
      expect(
        (await uiStates.getByBlock(
          conversationId: conv.id,
          blockId: 'blk-1',
          branchScopeKey: kRootBranchId,
        ))?.values['theme'],
        'light',
      );

      // Fork 到 a2_b：扁平化写入新会话根分支 ''，使用确定性主键且继承 B 的最新 COW 值 'dark'
      final forked = await conversations.forkConversation(
        conv.id,
        untilMessageId: a2b.id,
      );
      final forkedUi = await uiStates.getByBlock(
        conversationId: forked.id,
        blockId: 'blk-1',
        branchScopeKey: kRootBranchId,
      );
      expect(forkedUi, isNotNull);
      expect(
        forkedUi!.id,
        GeneratedUiRepository.recordId(
          conversationId: forked.id,
          branchScopeKey: kRootBranchId,
          blockId: 'blk-1',
        ),
      );
      expect(forkedUi.values['theme'], 'dark');
      final forkedDrafts = await (db.select(
        db.writingBlockStates,
      )..where((t) => t.conversationId.equals(forked.id))).get();
      expect(forkedDrafts, hasLength(1));
      expect(forkedDrafts.single.branchId, kRootBranchId);
      expect(forkedDrafts.single.localDraftText, '根分支草稿');

      // Duplicate 整树复制：保留多分支血缘隔离与确定性主键
      final duplicated = await conversations.duplicateConversation(conv.id);
      final dupBranches = await conversations.listBranches(duplicated.id);
      expect(dupBranches, hasLength(1));
      final dupBranchB = dupBranches.single.id;
      expect(dupBranchB, isNot(branchB));
      expect(
        (await uiStates.getByBlock(
          conversationId: duplicated.id,
          blockId: 'blk-1',
          branchScopeKey: kRootBranchId,
        ))?.values['theme'],
        'light',
      );
      expect(
        (await uiStates.getByBlock(
          conversationId: duplicated.id,
          blockId: 'blk-1',
          branchScopeKey: dupBranchB,
        ))?.values['theme'],
        'dark',
      );
    },
  );
}
