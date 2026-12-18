import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/context_summary.dart';
import 'package:phase/data/repositories/agent_context_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/context/compaction_coordinator.dart';
import 'package:phase/features/chat/context/context_builder.dart';

import '../../../support/test_database.dart';

void main() {
  group('Phase 4.2 轻量分支内任务状态摘要恢复', () {
    test('CompactionCoordinator.summarySystem 覆盖目标替换、对象版本、已取消项与不明外部操作', () {
      const prompt = CompactionCoordinator.summarySystem;
      expect(prompt, contains('当前目标'));
      expect(prompt, contains('当前对象与版本'));
      expect(prompt, contains('已确认约束与最近修正'));
      expect(prompt, contains('已完成与待办'));
      expect(prompt, contains('已取消事项'));
      expect(prompt, contains('状态不明的外部操作'));
      expect(prompt, contains('防重复提交'));
    });

    test('toolResultTerminalCategory 明确区分 completed / cancelled / failed / unknownOutcome', () {
      expect(
        toolResultTerminalCategory(
          const ResolvedToolResult(
            callId: 'c1',
            content: 'ok',
            status: 'succeeded',
            closed: true,
          ),
        ),
        'completed',
      );
      expect(
        toolResultTerminalCategory(
          const ResolvedToolResult(
            callId: 'c2',
            content: '已取消',
            status: 'cancelled',
            isError: true,
            closed: true,
          ),
        ),
        'cancelled',
      );
      expect(
        toolResultTerminalCategory(
          const ResolvedToolResult(
            callId: 'c3',
            content: '权限拒绝',
            status: 'rejected',
            isError: true,
            closed: true,
          ),
        ),
        'failed',
      );
      expect(
        toolResultTerminalCategory(
          const ResolvedToolResult(
            callId: 'c4',
            content: '已中断，结果未确认',
            status: 'executing',
            closed: false,
          ),
        ),
        'unknownOutcome',
      );
      expect(
        toolResultTerminalCategory(
          const ResolvedToolResult(
            callId: 'c5',
            content: '外部写入超时',
            status: 'uncertain',
            closed: true,
          ),
        ),
        'unknownOutcome',
      );
    });

    test('ContextBuilder.select facts 投影携带 terminalCategory，且 taskStateCheckpoint 可落库回读', () async {
      final fixture = createTestDatabase(name: 'task_recovery_compaction');
      final db = fixture.database;
      addTearDown(() async {
        await db.close();
        fixture.directory.deleteSync(recursive: true);
      });

      final convRepo = ConversationRepository(
        db,
        workspaces: WorkspaceRepository(db, fixture.directory),
      );
      final conv = await convRepo.createConversation(title: '摘要恢复');
      final summaryRepo = AgentContextRepository(db);

      final messages = const [
        ResolvedMessage(
          sourceMessageId: 'u1',
          role: ChatRole.user,
          parts: [ResolvedText('读取配置')],
        ),
        ResolvedMessage(
          sourceMessageId: 'a1',
          role: ChatRole.assistant,
          parts: [
            ResolvedToolCall(
              callId: 'call_1',
              recordId: 'rec_1',
              toolName: 'read_file',
              arguments: {'path': 'pubspec.yaml'},
              historyReadOnly: true,
            ),
          ],
        ),
        ResolvedMessage(
          sourceMessageId: 't1',
          role: ChatRole.tool,
          parts: [
            ResolvedToolResult(
              callId: 'call_1',
              recordId: 'rec_1',
              content: 'name: phase',
              status: 'succeeded',
              closed: true,
            ),
          ],
        ),
        ResolvedMessage(
          sourceMessageId: 'u2',
          role: ChatRole.user,
          parts: [ResolvedText('继续')],
        ),
      ];

      const builder = ContextBuilder();
      final summary = ContextSummary(
        id: 'sum-1',
        conversationId: conv.id,
        runId: null,
        branchEndId: 't1',
        coveredMessageIds: const ['u1', 'a1', 't1'],
        fingerprint: builder.fingerprint(messages.sublist(0, 3)),
        sourceModel: 'test-model',
        status: SummaryStatus.completed,
        adoption: SummaryAdoption.applied,
        text: '当前目标：完成 B\n已取消事项：目标 A',
        createdAt: DateTime(2026, 12, 18),
        taskStateCheckpoint: const {
          'activeGoal': '完成 B',
          'cancelledGoals': ['目标 A'],
          'unknownExternalActions': ['http_request POST /orders'],
        },
      );
      await summaryRepo.save(summary);
      final loaded = (await summaryRepo.list(conv.id)).single;
      expect(loaded.taskStateCheckpoint?['activeGoal'], '完成 B');
      expect(loaded.taskStateCheckpoint?['unknownExternalActions'], [
        'http_request POST /orders',
      ]);

      final selected = builder.select(
        messages: messages,
        summary: loaded,
        summaries: [loaded],
        protectedIds: const {'u2'},
        canReadHistory: true,
      );
      final summaryText = (selected.first.parts.single as ResolvedText).text;
      expect(summaryText, contains('[调用状态与附件引用]'));
      final factsJson = summaryText.split('[调用状态与附件引用]\n').last;
      final facts = jsonDecode(factsJson) as List;
      expect(facts, hasLength(1));
      expect((facts.single as Map)['terminalCategory'], 'completed');
    });
  });
}
