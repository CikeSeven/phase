import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/writing_block.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/data/repositories/writing_block_repository.dart';
import 'package:phase/features/writing_block/writing_block_card.dart';
import 'package:phase/features/writing_block/writing_block_parser.dart';
import 'package:phase/features/writing_block/writing_block_perception.dart';
import 'package:phase/features/writing_block/writing_block_session.dart';

import '../../support/test_database.dart';

void main() {
  group('WritingBlockParser', () {
    test('解析完整 <phase-draft> 并保留前后正文与纯 Markdown 内容', () {
      const raw = '''
我先帮你起草了一版：

<phase-draft id="release-note" title="v1.2 发布说明" kind="doc" revision="2" base_revision="1">
## 变更概览

- 新增可编辑文案块
- 优化上下文缓存
</phase-draft>

如需调整语气请直接告诉我。''';

      final parts = WritingBlockParser.splitAssistantParts(
        raw,
        basePartId: 'm1',
        generativeUiEnabled: true,
        writingBlockEnabled: true,
      );

      expect(parts, hasLength(3));
      expect(parts[0], isA<TextPart>());
      expect(parts[1], isA<WritingBlockPart>());
      expect(parts[2], isA<TextPart>());
      final draft = parts[1] as WritingBlockPart;
      expect(draft.draftId, 'release-note');
      expect(draft.title, 'v1.2 发布说明');
      expect(draft.kind, 'doc');
      expect(draft.revision, 2);
      expect(draft.baseRevision, 1);
      expect(draft.status, WritingBlockStatus.ready);
      expect(draft.content, contains('## 变更概览'));
      expect(draft.content, isNot(contains('<phase-draft')));
    });

    test('围栏代码块与行内反引号内的协议标签必须 100% 原样保留', () {
      const raw = '''
示例语法如下：

```xml
<phase-draft id="demo" title="示例">
围栏里的内容
</phase-draft>
```

也可以在行内写 `<phase-draft id="inline">示例</phase-draft>` 或 `<phase-ui version="1" id="x"/>`。''';

      final parts = WritingBlockParser.splitAssistantParts(
        raw,
        basePartId: 'm-code',
        generativeUiEnabled: true,
        writingBlockEnabled: true,
      );

      expect(parts.whereType<WritingBlockPart>(), isEmpty);
      expect(parts.whereType<GeneratedUiPart>(), isEmpty);
      final combined = parts.whereType<TextPart>().map((p) => p.text).join();
      expect(combined, raw);
    });

    test('流式末尾半截标签暂缓展示，不闪烁原始协议标记', () {
      const streamingHalfOpen = '好的，草稿如下：\n<phase-dra';
      final p1 = WritingBlockParser.splitAssistantParts(
        streamingHalfOpen,
        basePartId: 'm-s1',
        generativeUiEnabled: true,
        writingBlockEnabled: true,
        isStreaming: true,
      );
      final text1 = p1.whereType<TextPart>().map((p) => p.text).join();
      expect(text1, '好的，草稿如下：\n');
      expect(text1, isNot(contains('<phase-dra')));

      const streamingHalfClose =
          '<phase-draft id="d1" title="邮件">\n你好世界\n</phase-dr';
      final p2 = WritingBlockParser.splitAssistantParts(
        streamingHalfClose,
        basePartId: 'm-s2',
        generativeUiEnabled: true,
        writingBlockEnabled: true,
        isStreaming: true,
      );
      final draft = p2.whereType<WritingBlockPart>().single;
      expect(draft.status, WritingBlockStatus.streaming);
      expect(draft.content, '你好世界\n');
      expect(draft.content, isNot(contains('</phase-dr')));
    });

    test('关闭开关时优雅降级为纯净正文，不向用户暴露原始标签', () {
      const raw = '''
前言
<phase-ui version="1" id="u1" form="card" title="预算">
  <Text value="总计 1200 元"/>
  <fallback>总计 1200 元</fallback>
</phase-ui>
<phase-draft id="d1" title="邮件">
尊敬的客户，您好！
</phase-draft>''';

      final parts = WritingBlockParser.splitAssistantParts(
        raw,
        basePartId: 'm-off',
        generativeUiEnabled: false,
        writingBlockEnabled: false,
      );

      expect(parts.whereType<GeneratedUiPart>(), isEmpty);
      expect(parts.whereType<WritingBlockPart>(), isEmpty);
      final text = parts.whereType<TextPart>().map((p) => p.text).join('\n');
      expect(text, contains('总计 1200 元'));
      expect(text, contains('尊敬的客户，您好！'));
      expect(text, isNot(contains('<phase-ui')));
      expect(text, isNot(contains('<phase-draft')));
    });
  });

  group('WritingBlockRepository 主键隔离、分支 COW 与并发冲突', () {
    late AppDatabase db;
    late ConversationRepository convRepo;
    late WritingBlockRepository wbRepo;
    late String convId;

    setUp(() async {
      final fixture = createTestDatabase(name: 'writing_block_repo');
      db = fixture.database;
      convRepo = ConversationRepository(
        db,
        workspaces: WorkspaceRepository(db, fixture.directory),
      );
      wbRepo = WritingBlockRepository(db);
      final conv = await convRepo.createConversation(title: '写作测试');
      convId = conv.id;
      addTearDown(() async {
        await db.close();
        fixture.directory.deleteSync(recursive: true);
      });
    });

    test('不同消息重复 blockId 严格隔离，互不覆盖', () async {
      final t = DateTime(2026, 5, 1);
      await convRepo.appendMessage(
        ChatMessage(
          id: 'm1',
          conversationId: convId,
          role: ChatRole.assistant,
          parts: const [TextPart(text: 'a')],
          createdAt: t,
        ),
      );
      await convRepo.appendMessage(
        ChatMessage(
          id: 'm2',
          conversationId: convId,
          parentId: 'm1',
          role: ChatRole.assistant,
          parts: const [TextPart(text: 'b')],
          createdAt: t.add(const Duration(seconds: 1)),
        ),
      );

      await wbRepo.saveLocalDraft(
        conversationId: convId,
        branchId: '',
        messageId: 'm1',
        blockId: 'same_block_0',
        draftId: 'draft_a',
        originalContent: '第一条原文',
        localDraftText: '第一条手改',
      );
      await wbRepo.saveLocalDraft(
        conversationId: convId,
        branchId: '',
        messageId: 'm2',
        blockId: 'same_block_0',
        draftId: 'draft_b',
        originalContent: '第二条原文',
        localDraftText: '第二条手改',
      );

      final all = await wbRepo.listByConversation(convId, branchId: '');
      expect(
        all[WritingBlockRepository.stateMapKey(
              messageId: 'm1',
              blockId: 'same_block_0',
            )]
            ?.localDraftText,
        '第一条手改',
      );
      expect(
        all[WritingBlockRepository.stateMapKey(
              messageId: 'm2',
              blockId: 'same_block_0',
            )]
            ?.localDraftText,
        '第二条手改',
      );
    });

    test('分支分叉后 COW 写时复制：新分支修改不影响原分支旧草稿', () async {
      final t = DateTime(2026, 5, 1);
      await convRepo.appendMessage(
        ChatMessage(
          id: 'u1',
          conversationId: convId,
          role: ChatRole.user,
          parts: const [TextPart(text: '写一封邮件')],
          createdAt: t,
        ),
      );
      await convRepo.appendMessage(
        ChatMessage(
          id: 'a1',
          conversationId: convId,
          parentId: 'u1',
          role: ChatRole.assistant,
          parts: const [TextPart(text: '初稿')],
          createdAt: t.add(const Duration(seconds: 1)),
        ),
      );
      await wbRepo.saveLocalDraft(
        conversationId: convId,
        branchId: '',
        messageId: 'a1',
        blockId: 'blk1',
        draftId: 'mail',
        originalContent: 'v1 原文',
        localDraftText: '根分支手改版',
      );

      // 在 a1 之后产生主路径 u2 与分叉兄弟 u2b
      await convRepo.appendMessage(
        ChatMessage(
          id: 'u2',
          conversationId: convId,
          parentId: 'a1',
          role: ChatRole.user,
          parts: const [TextPart(text: '继续')],
          createdAt: t.add(const Duration(seconds: 2)),
        ),
      );
      await convRepo.appendMessage(
        ChatMessage(
          id: 'u2b',
          conversationId: convId,
          parentId: 'a1',
          role: ChatRole.user,
          parts: const [TextPart(text: '换个思路')],
          createdAt: t.add(const Duration(seconds: 3)),
        ),
      );
      final threadOnFork = (await convRepo.getThread(convId))!;
      final forkBranchId = threadOnFork.activeBranchId;
      expect(forkBranchId, isNotEmpty);

      // 分叉分支读祖先继承到「根分支手改版」
      final inherited = await wbRepo.getByBlock(
        conversationId: convId,
        messageId: 'a1',
        blockId: 'blk1',
        branchId: forkBranchId,
      );
      expect(inherited?.localDraftText, '根分支手改版');

      // 在分叉分支上修改触发 COW
      await wbRepo.saveLocalDraft(
        conversationId: convId,
        branchId: forkBranchId,
        messageId: 'a1',
        blockId: 'blk1',
        draftId: 'mail',
        originalContent: 'v1 原文',
        localDraftText: '分叉分支独立改稿',
      );

      // 根分支手改稿纹丝不动
      final rootRecord = await wbRepo.getByBlock(
        conversationId: convId,
        messageId: 'a1',
        blockId: 'blk1',
        branchId: '',
      );
      expect(rootRecord?.localDraftText, '根分支手改版');
    });

    test('润色期间并发编辑不覆盖用户手改稿，挂起冲突版本并支持保留/切换', () async {
      final t = DateTime(2026, 5, 1);
      await convRepo.appendMessage(
        ChatMessage(
          id: 'a1',
          conversationId: convId,
          role: ChatRole.assistant,
          parts: const [TextPart(text: '初稿')],
          createdAt: t,
        ),
      );

      // 用户提交时冻结的内容是「初稿 v1.0」，提交后又并发手改为「用户并发新增第3段」
      await wbRepo.saveLocalDraft(
        conversationId: convId,
        branchId: '',
        messageId: 'a1',
        blockId: 'blk1',
        draftId: 'doc1',
        originalContent: '初稿 v1.0',
        localDraftText: '用户并发新增第3段',
      );

      final afterAi = await wbRepo.recordAssistantRevision(
        conversationId: convId,
        branchId: '',
        messageId: 'a1',
        blockId: 'blk1',
        draftId: 'doc1',
        originalContent: '初稿 v1.0',
        newContent: 'AI 润色 v2.0',
        source: WritingBlockVersionSource.polish,
        frozenBaseContent: '初稿 v1.0',
      );

      // 主体仍停留在用户手改稿，冲突版本挂起等待用户决策
      expect(afterAi.localDraftText, '用户并发新增第3段');
      expect(afterAi.conflictPendingVersionId, 'v2');
      expect(afterAi.conflictPendingVersion?.content, 'AI 润色 v2.0');
      expect(afterAi.effectiveContent('初稿 v1.0'), '用户并发新增第3段');

      // 用户选择「保留手改」清除冲突横幅但保留 v2 在版本记录里
      final kept = (await wbRepo.resolveConflict(
        conversationId: convId,
        branchId: '',
        messageId: 'a1',
        blockId: 'blk1',
        adoptNewVersion: false,
      ))!;
      expect(kept.conflictPendingVersionId, isNull);
      expect(kept.localDraftText, '用户并发新增第3段');
      expect(kept.versions.length, 2);

      // 随时仍可手动切到 v2
      final switched = (await wbRepo.switchActiveVersion(
        conversationId: convId,
        branchId: '',
        messageId: 'a1',
        blockId: 'blk1',
        versionId: 'v2',
      ))!;
      expect(switched.activeVersionId, 'v2');
      expect(switched.effectiveContent('初稿 v1.0'), 'AI 润色 v2.0');
    });
  });

  group('WritingBlockSessionController 冻结时机与防抖刷盘', () {
    late AppDatabase db;
    late ConversationRepository convRepo;
    late ProviderContainer container;
    late String convId;

    setUp(() async {
      final fixture = createTestDatabase(name: 'writing_block_session');
      db = fixture.database;
      convRepo = ConversationRepository(
        db,
        workspaces: WorkspaceRepository(db, fixture.directory),
      );
      final conv = await convRepo.createConversation(title: '冻结测试');
      convId = conv.id;
      final now = DateTime(2026, 5, 1);
      await convRepo.appendMessage(
        ChatMessage(
          id: 'a1',
          conversationId: convId,
          role: ChatRole.assistant,
          parts: const [
            WritingBlockPart(
              draftId: 'issue-1',
              blockId: 'blk1',
              title: 'Bug 反馈',
              kind: 'issue',
              content: '初始版本号 v1.0',
            ),
          ],
          createdAt: now,
        ),
      );
      container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWith((_) async => db)],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
        fixture.directory.deleteSync(recursive: true);
      });
    });

    test('点击继续润色后继续编辑，提交瞬间同步刷 160ms 防抖盘并冻结最新内容', () async {
      final session = container.read(
        writingBlockSessionControllerProvider.notifier,
      );
      // 1. 点击「继续润色」仅绑定目标身份
      session.bindTarget(
        WritingBlockTargetRef(
          conversationId: convId,
          branchId: '',
          messageId: 'a1',
          blockId: 'blk1',
          draftId: 'issue-1',
          title: 'Bug 反馈',
          selectedVersionId: 'v1',
        ),
      );

      // 2. 绑定之后用户仍在 160ms 防抖窗口内继续修改版本号为 v2.4
      session.scheduleLocalDraftSave(
        conversationId: convId,
        branchId: '',
        messageId: 'a1',
        blockId: 'blk1',
        draftId: 'issue-1',
        originalContent: '初始版本号 v1.0',
        localDraftText: '最新手改版本号 v2.4',
      );

      // 3. 立即提交（不等待 160ms 定时器），必须同步刷盘并冻结最新手改文本
      final thread = (await convRepo.getThread(convId))!;
      final result = await session.freezeTargetForSubmission(
        conversationId: convId,
        activeBranchId: thread.activeBranchId,
        branchMessages: thread.branch,
        composerText: '帮我缩短一点',
      );

      expect(result, isA<WritingBlockFreezeSuccess>());
      final snap = (result as WritingBlockFreezeSuccess).snapshot;
      expect(snap.frozenContent, '最新手改版本号 v2.4');
    });

    test('目标消息已被删除或切离分支时阻断误发并返回明确原因', () async {
      final session = container.read(
        writingBlockSessionControllerProvider.notifier,
      );
      session.bindTarget(
        WritingBlockTargetRef(
          conversationId: convId,
          branchId: '',
          messageId: 'deleted_msg',
          blockId: 'blk_missing',
          draftId: 'issue-1',
          title: 'Bug 反馈',
          selectedVersionId: 'v1',
        ),
      );
      final thread = (await convRepo.getThread(convId))!;
      final result = await session.freezeTargetForSubmission(
        conversationId: convId,
        activeBranchId: thread.activeBranchId,
        branchMessages: thread.branch,
        composerText: '润色一下',
      );
      expect(result, isA<WritingBlockFreezeInvalid>());
    });

    test('规则感知引擎：润色口令自动勾选、无关新话题不勾选、多候选不明提示点选', () {
      final c1 = WritingBlockCandidate(
        conversationId: 'c1',
        branchId: '',
        messageId: 'a1',
        part: const WritingBlockPart(
          draftId: 'd1',
          blockId: 'b1',
          title: '客户回复邮件',
          content: '内容 A',
        ),
        record: null,
        effectiveContent: '内容 A',
        hasLocalEdits: false,
        isLatestOnBranch: true,
        updatedAt: DateTime(2026, 5, 1),
      );
      final c2 = WritingBlockCandidate(
        conversationId: 'c1',
        branchId: '',
        messageId: 'a2',
        part: const WritingBlockPart(
          draftId: 'd2',
          blockId: 'b2',
          title: '发布公告',
          content: '内容 B',
        ),
        record: null,
        effectiveContent: '内容 B',
        hasLocalEdits: false,
        isLatestOnBranch: false,
        updatedAt: DateTime(2026, 5, 1),
      );

      // 单候选 + 润色口令 -> autoSelected
      final r1 = WritingBlockPerceptionEngine.evaluate(
        candidates: [c1],
        composerText: '再短点，语气更克制',
      );
      expect(r1.status, WritingBlockPerceptionStatus.autoSelected);
      expect(r1.selected?.blockId, 'b1');

      // 无关新话题 -> none
      final r2 = WritingBlockPerceptionEngine.evaluate(
        candidates: [c1],
        composerText: '顺便问一下 Dart 的 Isolate 怎么用？',
      );
      expect(r2.status, WritingBlockPerceptionStatus.none);

      // 多候选 + 泛指润色口令 -> ambiguous
      final r3 = WritingBlockPerceptionEngine.evaluate(
        candidates: [c1, c2],
        composerText: '帮我改短一点',
      );
      expect(r3.status, WritingBlockPerceptionStatus.ambiguous);
      expect(r3.selected, isNull);

      // 多候选 + 提及标题 -> 精准 autoSelected
      final r4 = WritingBlockPerceptionEngine.evaluate(
        candidates: [c1, c2],
        composerText: '把发布公告改得正式些',
      );
      expect(r4.status, WritingBlockPerceptionStatus.autoSelected);
      expect(r4.selected?.blockId, 'b2');
    });
  });

  group('WritingBlockCard 浅深色与大字号无溢出渲染', () {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      testWidgets('${brightness.name} 主题支持原位编辑、并发冲突横幅与 320dp 2x 无溢出', (
        tester,
      ) async {
        WritingBlockTargetRef? polishRef;
        bool? conflictAdopted;
        var regenerated = false;

        final record = WritingBlockStateRecord(
          id: 'c1::::a1::b1',
          conversationId: 'c1',
          messageId: 'a1',
          branchId: '',
          draftId: 'mail-1',
          blockId: 'b1',
          versions: [
            WritingBlockVersion(
              versionId: 'v1',
              source: WritingBlockVersionSource.assistant,
              content: '初稿正文',
              createdAt: DateTime(2026, 5, 1),
            ),
            WritingBlockVersion(
              versionId: 'v2',
              source: WritingBlockVersionSource.polish,
              content: 'AI 新润色正文',
              createdAt: DateTime(2026, 5, 1, 0, 1),
            ),
          ],
          activeVersionId: 'v1',
          localDraftText: '我的手改正文',
          conflictPendingVersionId: 'v2',
          updatedAt: DateTime(2026, 5, 1, 0, 1),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: brightness == Brightness.light
                ? AppTheme.light()
                : AppTheme.dark(),
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 800),
                textScaler: TextScaler.linear(2.0),
              ),
              child: Scaffold(
                body: SingleChildScrollView(
                  child: WritingBlockCard(
                    part: const WritingBlockPart(
                      draftId: 'mail-1',
                      blockId: 'b1',
                      title: '项目周报邮件',
                      kind: 'email',
                      content: '初稿正文',
                    ),
                    conversationId: 'c1',
                    messageId: 'a1',
                    branchId: '',
                    record: record,
                    onResolveConflict: (adopt) => conflictAdopted = adopt,
                    onPolish: (ref) => polishRef = ref,
                    onRegenerate: () => regenerated = true,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('项目周报邮件'), findsOneWidget);
        expect(find.text('有新的润色版本（v2）'), findsOneWidget);
        expect(find.text('对比差异'), findsOneWidget);
        expect(find.text('切到新版'), findsOneWidget);
        expect(find.text('保留手改'), findsOneWidget);
        expect(find.text('继续润色'), findsOneWidget);
        expect(find.text('重新生成'), findsOneWidget);

        await tester.tap(find.text('继续润色'));
        await tester.pump();
        expect(polishRef?.draftId, 'mail-1');

        await tester.tap(find.text('保留手改'));
        await tester.pump();
        expect(conflictAdopted, isFalse);

        await tester.tap(find.text('重新生成'));
        await tester.pump();
        expect(regenerated, isTrue);

        expect(tester.takeException(), isNull);
      });
    }
  });
}
