import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/assistant.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/memory_consolidation.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/project.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/memory_consolidation_repository.dart';
import 'package:phase/data/repositories/memory_governance.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/project_repository.dart';
import 'package:phase/features/chat/chat_controller.dart';
import 'package:phase/features/chat/chat_input_bar.dart';
import 'package:phase/features/memory/memories_page.dart';
import 'package:phase/features/memory/memory_ui_helpers.dart';
import 'package:phase/features/tools/tool.dart';

import '../../support/async_test_helpers.dart';
import '../tools/tool_loop_harness.dart';

Future<void> _pumpPage(
  WidgetTester tester,
  ToolLoopHarness h,
  Widget child,
  double scale,
  bool dark,
) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: h.container,
      child: MaterialApp(
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: child,
      ),
    ),
  );
  await _settleDb(tester);
}

Future<void> _settleDb(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump();
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
  }
  await tester.pumpAndSettle();
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    160,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder.hitTestable());
  await tester.pumpAndSettle();
}

Future<void> _selectHubTab(WidgetTester tester, MemoryHubTab tab) async {
  final chip = find.byKey(ValueKey('memories-tab-${tab.name}'));
  final tabStripScrollable = find
      .descendant(
        of: find.byKey(const ValueKey('memories-hub-tab-strip')),
        matching: find.byType(Scrollable),
      )
      .first;
  await tester.scrollUntilVisible(chip, 120, scrollable: tabStripScrollable);
  await tester.pumpAndSettle();
  await tester.tap(chip);
  await _settleDb(tester);
}

Finder _primaryVerticalScrollable() => find
    .byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    )
    .first;

Future<void> _unmountAndFlush(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(Duration.zero);
}

String _messagesVersionHash(List<ChatMessage> batch) => sha256
    .convert(
      utf8.encode([for (final m in batch) '${m.id}:${m.text}'].join('|')),
    )
    .toString()
    .substring(0, 16);

void main() {
  for (final (size, scale, dark) in [
    (const Size(360, 800), 1.0, false),
    (const Size(360, 800), 1.0, true),
    (const Size(320, 700), 2.0, false),
    (const Size(800, 360), 2.0, true),
  ]) {
    testWidgets('记忆表单可滚动取消保存并删除 $size $scale $dark', (tester) async {
      late ToolLoopHarness h;
      await tester.runAsync(() async {
        h = await ToolLoopHarness.create(registry: ToolRegistry([]));
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);

      await _pumpPage(tester, h, const MemoriesPage(), scale, dark);
      final contentField = find.widgetWithText(TextField, '写入长期偏好或项目事实');
      await tester.tap(find.byTooltip('添加记忆'));
      await tester.pumpAndSettle();
      await tester.enterText(contentField, '新记忆');
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        expect(await MemoryRepository(h.database).watch().first, isEmpty);
      });
      await tester.tap(find.byTooltip('添加记忆'));
      await tester.pumpAndSettle();
      await tester.enterText(contentField, '用户选择的长期偏好');
      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pumpAndSettle();
      expect(find.text('用户选择的长期偏好'), findsOneWidget);
      await _tapVisible(tester, find.text('用户选择的长期偏好'));
      await tester.enterText(contentField, '修改后的偏好');
      await tester.ensureVisible(find.text('保存'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pumpAndSettle();
      expect(find.text('修改后的偏好'), findsOneWidget);
      await _tapVisible(tester, find.text('修改后的偏好'));
      await tester.ensureVisible(find.text('删除'));
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(find.text('删除记忆？'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        expect(await MemoryRepository(h.database).watch().first, isEmpty);
      });
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('输入栏审批与放行模式显式切换且触区无溢出 $size $scale $dark', (tester) async {
      late ToolLoopHarness h;
      await tester.runAsync(() async {
        h = await ToolLoopHarness.create(registry: ToolRegistry([]));
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await _pumpPage(
        tester,
        h,
        const Scaffold(
          body: Align(alignment: Alignment.bottomCenter, child: ChatInputBar()),
        ),
        scale,
        dark,
      );
      await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-agent-mode')));
      await tester.pumpAndSettle();
      expect(find.text('审批'), findsWidgets);
      expect(find.text('放行'), findsOneWidget);
      expect(
        h.container.read(conversationPermissionsProvider).value!.mode,
        PermissionMode.basic,
      );
      await tester.tap(
        find.byKey(const ValueKey('permission-mode-fullAccess')),
      );
      await tester.pumpAndSettle();
      expect(
        h.container.read(conversationPermissionsProvider).value!.mode,
        PermissionMode.fullAccess,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final (size, dark) in [
    (const Size(360, 800), false),
    (const Size(320, 740), true),
  ]) {
    testWidgets(
      '记忆条目锁定与启停切换记录准确动作日志，历史页中文动作标签无英文键泄漏 $size ${dark ? '深色' : '浅色'}',
      (tester) async {
        late ToolLoopHarness h;
        late MemoryEntry entry;
        await tester.runAsync(() async {
          h = await ToolLoopHarness.create(registry: ToolRegistry([]));
          entry = await MemoryRepository(h.database).add(
            content: '喜欢用简洁列表汇报进展',
            topic: '汇报风格',
            category: MemoryCategory.preference,
          );
        });
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);

        await _pumpPage(tester, h, const MemoriesPage(), 1.0, dark);

        // 验证 6 视图导航芯片齐全。
        for (final tab in MemoryHubTab.values) {
          expect(
            find.byKey(ValueKey('memories-tab-${tab.name}')),
            findsOneWidget,
          );
        }

        final repo = MemoryRepository(h.database);

        // 1. 锁定切换与「仅已锁定」筛选。
        final lockToggle = find.byKey(
          ValueKey('memory-lock-toggle-${entry.id}'),
        );
        await tester.tap(lockToggle);
        await _settleDb(tester);

        var current = await tester.runAsync(() => repo.getById(entry.id));
        expect(current!.locked, isTrue);

        await tester.tap(find.byKey(const ValueKey('memory-filter-locked')));
        await tester.pumpAndSettle();
        expect(find.text('喜欢用简洁列表汇报进展'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('memory-filter-locked')));
        await tester.pumpAndSettle();

        await tester.tap(lockToggle);
        await _settleDb(tester);
        current = await tester.runAsync(() => repo.getById(entry.id));
        expect(current!.locked, isFalse);

        // 2. enabled 启停切换写入准确的 disable / enable 日志（不再错记为 update）。
        final enableToggle = find.byKey(
          ValueKey('memory-enable-toggle-${entry.id}'),
        );
        await tester.tap(enableToggle);
        await _settleDb(tester);

        final afterDisable = await tester.runAsync(
          () => repo.getById(entry.id),
        );
        final logsAfterDisable = await tester.runAsync(
          () => repo.listChangeLogs(memoryId: entry.id, limit: 10),
        );
        expect(afterDisable!.enabled, isFalse);
        expect(logsAfterDisable!.first.action, 'disable');

        await tester.tap(enableToggle);
        await _settleDb(tester);

        final afterEnable = await tester.runAsync(() => repo.getById(entry.id));
        final logsAfterEnable = await tester.runAsync(
          () => repo.listChangeLogs(memoryId: entry.id, limit: 10),
        );
        expect(afterEnable!.enabled, isTrue);
        expect(logsAfterEnable!.first.action, 'enable');

        // 3. 切换至「历史与撤销」视图，校验全部动作标签均为中文且无原始英文键泄漏。
        await _selectHubTab(tester, MemoryHubTab.history);

        expect(find.text('启用'), findsOneWidget);
        expect(find.text('停用'), findsOneWidget);
        expect(find.text('解除锁定'), findsOneWidget);
        expect(find.text('锁定'), findsOneWidget);
        for (final leakedKey in const [
          'enable',
          'disable',
          'lock',
          'unlock',
          'create',
          'update',
          'delete',
          'purge',
          'suppress',
        ]) {
          expect(find.text(leakedKey), findsNothing);
        }
        // 核对 memoryActionLabel 兜底也不回落原始英文键。
        expect(memoryActionLabel('disable'), '停用');
        expect(memoryActionLabel('enable'), '启用');
        expect(memoryActionLabel('lock'), '锁定');
        expect(memoryActionLabel('unlock'), '解除锁定');
        expect(memoryActionLabel('purge'), '彻底清除');
        expect(memoryActionLabel('unknown_raw_key'), '记忆变更');

        expect(tester.takeException(), isNull);
        await _unmountAndFlush(tester);
      },
    );

    testWidgets('待确认建议视图支持批量批准忽略，并区分展示已过期与已失效状态 $size ${dark ? '深色' : '浅色'}', (
      tester,
    ) async {
      late ToolLoopHarness h;
      await tester.runAsync(() async {
        h = await ToolLoopHarness.create(registry: ToolRegistry([]));
        final convRepo = await h.conversations();
        final conv = await convRepo.createConversation(title: '代码规范沟通');
        final now = DateTime(2026, 12, 18, 10, 0);
        final m1 = await convRepo.appendMessage(
          ChatMessage(
            id: 'msg-p1',
            conversationId: conv.id,
            role: ChatRole.user,
            parts: const [TextPart(text: '平时偏好使用 Dart 3 写法')],
            createdAt: now,
          ),
        );
        final m2 = await convRepo.appendMessage(
          ChatMessage(
            id: 'msg-p2',
            conversationId: conv.id,
            parentId: m1.id,
            role: ChatRole.user,
            parts: const [TextPart(text: '讨论方案时请提前给出风险提示')],
            createdAt: now.add(const Duration(seconds: 10)),
          ),
        );
        final versionHash = _messagesVersionHash([m1, m2]);
        final consRepo = MemoryConsolidationRepository(h.database);

        // 待确认建议任务：3 条待处理候选。
        await consRepo.enqueueIfAbsent(
          MemoryConsolidationJob(
            id: 'job-pending-batch',
            idempotencyKey: 'k-pending-batch',
            conversationId: conv.id,
            sourceVersionHash: versionHash,
            status: ConsolidationJobStatus.awaitingApproval,
            messageIds: [m1.id, m2.id],
            candidateOps: [
              ConsolidationCandidateOp(
                id: 'op-approve-1',
                kind: ConsolidationCandidateOpKind.create,
                scopeType: MemoryScopeType.global,
                content: '平时偏好使用 Dart 3 写法',
                topic: '语言偏好',
                category: MemoryCategory.preference,
                sourceMessageIds: [m1.id],
                reason: '用户明确提出编码偏好',
              ),
              ConsolidationCandidateOp(
                id: 'op-approve-2',
                kind: ConsolidationCandidateOpKind.create,
                scopeType: MemoryScopeType.global,
                content: '讨论方案时提前给出风险提示',
                topic: '沟通习惯',
                category: MemoryCategory.preference,
                sourceMessageIds: [m2.id],
                reason: '用户希望先看到关键风险',
              ),
              ConsolidationCandidateOp(
                id: 'op-reject-1',
                kind: ConsolidationCandidateOpKind.create,
                scopeType: MemoryScopeType.global,
                content: '临时提到的测试数据',
                topic: '临时信息',
                category: MemoryCategory.other,
                sourceMessageIds: [m2.id],
                reason: '可能仅为一次性内容',
              ),
            ],
            createdAt: now,
          ),
        );

        // 近期未生效建议任务：分别含已过期、已失效与写入失败。
        await consRepo.enqueueIfAbsent(
          MemoryConsolidationJob(
            id: 'job-non-applied',
            idempotencyKey: 'k-non-applied',
            conversationId: conv.id,
            sourceVersionHash: 'stale-hash',
            status: ConsolidationJobStatus.completed,
            messageIds: [m1.id],
            candidateOps: const [
              ConsolidationCandidateOp(
                id: 'op-exp',
                kind: ConsolidationCandidateOpKind.update,
                scopeType: MemoryScopeType.global,
                content: '旧分支中过期的建议',
                approved: false,
                resolutionStatus: CandidateOpResolutionStatus.expired,
                resolutionDetail: '来源对话分支或消息内容已变化，该建议已过期',
              ),
              ConsolidationCandidateOp(
                id: 'op-inv',
                kind: ConsolidationCandidateOpKind.create,
                scopeType: MemoryScopeType.global,
                content: '临时消息失效的建议',
                approved: false,
                resolutionStatus: CandidateOpResolutionStatus.invalidated,
                resolutionDetail: '来源消息属于临时会话内容，不可写入长期记忆',
              ),
              ConsolidationCandidateOp(
                id: 'op-fail',
                kind: ConsolidationCandidateOpKind.replace,
                scopeType: MemoryScopeType.global,
                content: '命中锁定失败的建议',
                approved: false,
                resolutionStatus: CandidateOpResolutionStatus.failed,
                resolutionDetail: '目标记忆已锁定，无法自动更新',
              ),
            ],
            createdAt: now.subtract(const Duration(minutes: 5)),
            finishedAt: now.subtract(const Duration(minutes: 4)),
          ),
        );
      });

      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);

      await _pumpPage(
        tester,
        h,
        const MemoriesPage(initialTab: MemoryHubTab.pending),
        1.0,
        dark,
      );

      expect(
        find.byKey(const ValueKey('pending-op-op-approve-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('pending-op-op-approve-2')),
        findsOneWidget,
      );

      // 勾选前两条并执行批量批准。
      final op1Checkbox = find
          .descendant(
            of: find.byKey(const ValueKey('pending-op-op-approve-1')),
            matching: find.byType(InkWell),
          )
          .first;
      await tester.tap(op1Checkbox);
      await tester.pumpAndSettle();

      final pendingScrollable = _primaryVerticalScrollable();
      final op2Card = find.byKey(const ValueKey('pending-op-op-approve-2'));
      await tester.scrollUntilVisible(
        op2Card,
        200,
        scrollable: pendingScrollable,
      );
      await tester.pumpAndSettle();
      final op2Checkbox = find
          .descendant(of: op2Card, matching: find.byType(InkWell))
          .first;
      await tester.tap(op2Checkbox);
      await tester.pumpAndSettle();

      final batchApprove = find.byKey(const ValueKey('pending-batch-approve'));
      await tester.scrollUntilVisible(
        batchApprove,
        -200,
        scrollable: pendingScrollable,
      );
      await tester.pumpAndSettle();
      expect(find.text('批准所选（2）'), findsOneWidget);
      expect(find.text('忽略所选（2）'), findsOneWidget);

      await tester.tap(batchApprove);
      await pumpUntil(
        tester,
        () => find.text('已批准 2 条').evaluate().isNotEmpty,
        reason: '等待批量批准完成',
      );
      await tester.pumpAndSettle();

      expect(find.text('已批准 2 条'), findsWidgets);
      final storedAfterApprove = await tester.runAsync(
        () => MemoryRepository(h.database).listAll(),
      );
      expect(
        storedAfterApprove!.map((e) => e.content),
        containsAll(['平时偏好使用 Dart 3 写法', '讨论方案时提前给出风险提示']),
      );
      expect(storedAfterApprove.every((e) => e.isUserConfirmed), isTrue);

      // 剩余第 3 条使用批量忽略（「全部忽略」）。
      expect(
        find.byKey(const ValueKey('pending-op-op-reject-1')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('pending-batch-reject')));
      await pumpUntil(
        tester,
        () => find.text('当前没有待确认的记忆建议').evaluate().isNotEmpty,
        reason: '等待批量忽略完成',
      );
      await tester.pumpAndSettle();

      expect(find.text('当前没有待确认的记忆建议'), findsOneWidget);
      final storedAfterReject = await tester.runAsync(
        () => MemoryRepository(h.database).listAll(),
      );
      expect(
        storedAfterReject!.map((e) => e.content),
        isNot(contains('临时提到的测试数据')),
      );

      // 校验「近期未生效建议」明确区分展示已过期、已失效与写入失败。
      final nonAppliedHeader = find.text('近期未生效建议（3）');
      await tester.scrollUntilVisible(
        nonAppliedHeader,
        200,
        scrollable: pendingScrollable,
      );
      await tester.pumpAndSettle();
      expect(nonAppliedHeader, findsOneWidget);
      expect(find.text('已过期'), findsOneWidget);
      expect(find.text('旧分支中过期的建议'), findsOneWidget);
      expect(find.text('已失效'), findsOneWidget);
      expect(find.text('临时消息失效的建议'), findsOneWidget);
      expect(find.text('写入失败'), findsOneWidget);
      expect(find.text('命中锁定失败的建议'), findsOneWidget);

      expect(tester.takeException(), isNull);
      await _unmountAndFlush(tester);
    });

    testWidgets(
      '记忆历史展示差异、支持单次与批次撤销、旧无快照记录不显示撤销按钮且可彻底清除副本 $size ${dark ? '深色' : '浅色'}',
      (tester) async {
        late ToolLoopHarness h;
        late MemoryEntry mSingle;
        late MemoryEntry mBatch1;
        late MemoryEntry mBatch2;
        await tester.runAsync(() async {
          h = await ToolLoopHarness.create(registry: ToolRegistry([]));
          final repo = MemoryRepository(h.database);
          mSingle = await repo.add(
            content: '原偏好：早起学习',
            topic: '作息',
            category: MemoryCategory.preference,
          );
          mBatch1 = await repo.add(content: '批量项一原文', topic: '工具');
          mBatch2 = await repo.add(content: '批量项二原文', topic: '工具');

          // 旧版无快照日志（operationId 与快照均为空）：仅供查看，不得显示撤销按钮。
          await h.database
              .into(h.database.memoryChangeLogs)
              .insert(
                MemoryChangeLogsCompanion.insert(
                  id: 'legacy-log-no-snap',
                  memoryId: mSingle.id,
                  action: 'update',
                  actor: 'user',
                  scopeType: 'global',
                  summary: '旧版无快照审计记录',
                  createdAt: DateTime.now().subtract(const Duration(days: 3)),
                ),
              );

          await Future<void>.delayed(const Duration(milliseconds: 15));
          // 单次修改（产生前后差异快照）。
          await repo.update(
            mSingle.id,
            content: '新偏好：晚上专注写代码',
            expectedRevision: mSingle.revision,
            operationId: 'op-single-edit',
          );

          await Future<void>.delayed(const Duration(milliseconds: 15));
          // 同批次两项修改（验证整批撤销）。
          await repo.update(
            mBatch1.id,
            content: '批量项一已改',
            expectedRevision: mBatch1.revision,
            batchId: 'batch-demo',
            operationId: 'op-batch-1',
          );
          await repo.update(
            mBatch2.id,
            content: '批量项二已改',
            expectedRevision: mBatch2.revision,
            batchId: 'batch-demo',
            operationId: 'op-batch-2',
          );
        });

        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);

        await _pumpPage(
          tester,
          h,
          const MemoriesPage(initialTab: MemoryHubTab.history),
          1.0,
          dark,
        );

        final repo = MemoryRepository(h.database);
        final historyScrollable = _primaryVerticalScrollable();

        // 1. 批次撤销横幅与差异展示。
        final batchHeader = find.byKey(
          const ValueKey('history-batch-batch-demo'),
        );
        expect(batchHeader, findsOneWidget);
        expect(find.text('同批次变更 · 2 项可撤销'), findsOneWidget);

        // 单次编辑卡片展示前后差异块。
        final singleCard = find.byKey(
          const ValueKey('history-op-op:op-single-edit'),
        );
        await tester.scrollUntilVisible(
          singleCard,
          240,
          scrollable: historyScrollable,
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: singleCard, matching: find.text('原偏好：早起学习')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: singleCard, matching: find.text('新偏好：晚上专注写代码')),
          findsOneWidget,
        );

        // 2. 无快照旧记录仅显示「仅供查看」，不显示撤销按钮。
        final legacyCard = find.byKey(
          const ValueKey('history-op-log:legacy-log-no-snap'),
        );
        await tester.scrollUntilVisible(
          legacyCard,
          260,
          scrollable: historyScrollable,
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: legacyCard, matching: find.text('旧版无快照审计记录')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: legacyCard, matching: find.text('仅供查看')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: legacyCard, matching: find.text('撤销')),
          findsNothing,
        );

        // 3. 单次撤销恢复 mSingle 原文。
        final singleUndoBtn = find.byKey(
          const ValueKey('history-undo-op-single-edit'),
        );
        await tester.scrollUntilVisible(
          singleUndoBtn,
          -240,
          scrollable: historyScrollable,
        );
        await tester.pumpAndSettle();
        await tester.tap(singleUndoBtn);
        await _settleDb(tester);

        final restoredSingle = await tester.runAsync(
          () => repo.getById(mSingle.id),
        );
        expect(restoredSingle!.content, '原偏好：早起学习');

        // 4. 批次撤销恢复 batch-demo 的全部两项修改。
        final batchUndoBtn = find.byKey(
          const ValueKey('history-undo-batch-batch-demo'),
        );
        await tester.scrollUntilVisible(
          batchUndoBtn,
          -240,
          scrollable: historyScrollable,
        );
        await tester.pumpAndSettle();
        await tester.tap(batchUndoBtn);
        await _settleDb(tester);

        final restoredB1 = await tester.runAsync(
          () => repo.getById(mBatch1.id),
        );
        final restoredB2 = await tester.runAsync(
          () => repo.getById(mBatch2.id),
        );
        expect(restoredB1!.content, '批量项一原文');
        expect(restoredB2!.content, '批量项二原文');

        // 5. 「彻底清除副本」销毁全部可恢复快照并禁用按钮，保留审计元数据。
        final purgeBtn = find.byKey(const ValueKey('memory-purge-snapshots'));
        await tester.scrollUntilVisible(
          purgeBtn,
          -240,
          scrollable: historyScrollable,
        );
        await tester.pumpAndSettle();
        await tester.tap(purgeBtn);
        await tester.pumpAndSettle();
        expect(find.text('彻底清除可恢复副本？'), findsOneWidget);
        await tester.tap(find.widgetWithText(FilledButton, '彻底清除'));
        await _settleDb(tester);

        final logsAfterPurge = await tester.runAsync(
          () => repo.listChangeLogs(limit: 50),
        );
        expect(logsAfterPurge!.any((l) => l.hasSnapshot), isFalse);
        expect(logsAfterPurge.any((l) => l.action == 'purge'), isTrue);
        final disabledPurgeBtn = tester.widget<OutlinedButton>(purgeBtn);
        expect(disabledPurgeBtn.onPressed, isNull);
        expect(find.widgetWithText(OutlinedButton, '撤销'), findsNothing);

        expect(tester.takeException(), isNull);
        await _unmountAndFlush(tester);
      },
    );

    testWidgets('不再记住解除抑制、后台活动视图详情与全作用域摘要查看重建 $size ${dark ? '深色' : '浅色'}', (
      tester,
    ) async {
      late ToolLoopHarness h;
      late MemorySuppression suppression;
      late Assistant assistant;
      late Project project;
      await tester.runAsync(() async {
        h = await ToolLoopHarness.create(registry: ToolRegistry([]));
        final memRepo = MemoryRepository(h.database);
        final convRepo = await h.conversations();
        final projRepo = await h.container.read(
          projectRepositoryProvider.future,
        );
        final asstRepo = AssistantRepository(h.database);
        assistant = await asstRepo.ensureDefault();
        project = await projRepo.create('巧月项目');

        // 1. 遗忘抑制规则。
        suppression = await memRepo.addSuppression(
          scopeType: MemoryScopeType.global,
          content: '用户之前的临时租房地址',
          topicLabel: '旧住址',
        );

        // 2. 后台整理活动记录。
        final conv = await convRepo.createConversation(title: '架构讨论');
        final now = DateTime.now();
        final baseTime = DateTime(now.year, now.month, now.day, 0, 1);
        await MemoryConsolidationRepository(h.database).enqueueIfAbsent(
          MemoryConsolidationJob(
            id: 'job-act-1',
            idempotencyKey: 'k-act-1',
            conversationId: conv.id,
            sourceVersionHash: 'h-act-1',
            status: ConsolidationJobStatus.completed,
            messageIds: const ['m1', 'm2'],
            modelId: 'gpt-4o-mini',
            usage: const TokenUsage(promptTokens: 200, outputTokens: 50),
            latencyMs: 520,
            estimatedCostUsd: 0.0008,
            candidateOps: const [
              ConsolidationCandidateOp(
                id: 'op-act-1',
                kind: ConsolidationCandidateOpKind.create,
                scopeType: MemoryScopeType.global,
                content: '记住用户使用 Linux 工作环境',
                category: MemoryCategory.fact,
                approved: true,
              ),
            ],
            createdAt: baseTime,
            startedAt: baseTime,
            finishedAt: baseTime.add(const Duration(seconds: 1)),
          ),
        );

        // 3. 全局 / 助手 / 项目三作用域有效记忆。
        await memRepo.add(
          content: '全局事实：偏好中文技术文档',
          topic: '文档偏好',
          scopeType: MemoryScopeType.global,
        );
        await memRepo.add(
          content: '助手规则：回答前先列出假设',
          topic: '协作规范',
          scopeType: MemoryScopeType.assistant,
          ownerId: assistant.id,
          assistantId: assistant.id,
        );
        await memRepo.add(
          content: '项目约束：数据库迁移必须幂等',
          topic: '工程规范',
          scopeType: MemoryScopeType.project,
          ownerId: project.id,
        );
      });

      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);

      await _pumpPage(tester, h, const MemoriesPage(), 1.0, dark);
      final memRepo = MemoryRepository(h.database);

      // 视图 4：不再记住（查看并解除抑制）。
      await _selectHubTab(tester, MemoryHubTab.suppressions);
      final suppRow = find.byKey(ValueKey('suppression-${suppression.id}'));
      expect(suppRow, findsOneWidget);
      expect(find.text('旧住址'), findsOneWidget);

      await tester.tap(find.descendant(of: suppRow, matching: find.text('解除')));
      await _settleDb(tester);

      expect(await tester.runAsync(() => memRepo.listSuppressions()), isEmpty);
      expect(find.text('暂无遗忘抑制规则'), findsOneWidget);

      // 视图 5：后台活动（指标、立即整理入口与任务详情）。
      await _selectHubTab(tester, MemoryHubTab.activity);
      expect(
        find.byKey(const ValueKey('memory-activity-run-now')),
        findsOneWidget,
      );
      expect(find.textContaining('完成 1'), findsOneWidget);
      expect(find.textContaining('今日 250 token'), findsOneWidget);

      final jobCard = find.byKey(const ValueKey('consolidation-job-job-act-1'));
      expect(jobCard, findsOneWidget);
      await tester.tap(jobCard);
      await _settleDb(tester);

      expect(find.text('整理记录详情'), findsOneWidget);
      expect(find.text('输入 200 · 输出 50'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('记住用户使用 Linux 工作环境'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('记住用户使用 Linux 工作环境'), findsOneWidget);

      Navigator.of(tester.element(find.text('整理记录详情'))).pop();
      await _settleDb(tester);

      // 视图 6：全作用域（全局 / 助手 / 项目）摘要查看、单域重建与全部重建。
      await _selectHubTab(tester, MemoryHubTab.summariesAndData);

      final globalKey = memorySummaryScopeKey(MemoryScopeType.global, null);
      final assistantKey = memorySummaryScopeKey(
        MemoryScopeType.assistant,
        assistant.id,
      );
      final projectKey = memorySummaryScopeKey(
        MemoryScopeType.project,
        project.id,
      );
      final summariesScrollable = _primaryVerticalScrollable();

      expect(find.text('全作用域摘要（3）'), findsOneWidget);
      expect(find.byKey(ValueKey('scope-summary-$globalKey')), findsOneWidget);

      final projectCard = find.byKey(ValueKey('scope-summary-$projectKey'));
      await tester.scrollUntilVisible(
        projectCard,
        240,
        scrollable: summariesScrollable,
      );
      await tester.pumpAndSettle();
      expect(projectCard, findsOneWidget);
      expect(find.text('项目 · 巧月项目'), findsOneWidget);

      // 单作用域重建项目摘要。
      final rebuildProjectBtn = find.byKey(
        ValueKey('rebuild-summary-$projectKey'),
      );
      await tester.scrollUntilVisible(
        rebuildProjectBtn,
        160,
        scrollable: summariesScrollable,
      );
      await tester.pumpAndSettle();
      await tester.tap(rebuildProjectBtn);
      await _settleDb(tester);

      final projectSummary = await tester.runAsync(
        () => memRepo.getValidSummary(
          scopeType: MemoryScopeType.project,
          ownerId: project.id,
        ),
      );
      expect(projectSummary, isNotNull);
      expect(projectSummary!.content, contains('项目约束：数据库迁移必须幂等'));

      // 点击「全部重建」，验证全局、助手与项目三个作用域摘要全部有效并展示。
      final rebuildAllBtn = find.byKey(const ValueKey('rebuild-all-summaries'));
      await tester.scrollUntilVisible(
        rebuildAllBtn,
        -240,
        scrollable: summariesScrollable,
      );
      await tester.pumpAndSettle();
      await tester.tap(rebuildAllBtn);
      await _settleDb(tester);

      final globalSummary = await tester.runAsync(
        () => memRepo.getValidSummary(scopeType: MemoryScopeType.global),
      );
      final assistantSummary = await tester.runAsync(
        () => memRepo.getValidSummary(
          scopeType: MemoryScopeType.assistant,
          ownerId: assistant.id,
        ),
      );
      expect(globalSummary, isNotNull);
      expect(globalSummary!.content, contains('全局事实：偏好中文技术文档'));
      expect(assistantSummary, isNotNull);
      expect(assistantSummary!.content, contains('助手规则：回答前先列出假设'));
      expect(
        find.byKey(ValueKey('scope-summary-$assistantKey')),
        findsOneWidget,
      );
      expect(find.text('助手 · ${assistant.name}'), findsOneWidget);

      // 确认导入导出区域也在 320dp 窄屏无溢出渲染。
      final exportBtn = find.byKey(const ValueKey('memory-export-json'));
      await tester.scrollUntilVisible(
        exportBtn,
        260,
        scrollable: summariesScrollable,
      );
      await tester.pumpAndSettle();
      expect(exportBtn, findsOneWidget);
      expect(
        find.byKey(const ValueKey('memory-import-json-submit')),
        findsOneWidget,
      );

      expect(tester.takeException(), isNull);
      await _unmountAndFlush(tester);
    });
  }

  testWidgets('全局管理记忆按助手筛选列出全部助手（含单助手与 0 条助手），且新建记忆自动预选当前助手', (tester) async {
    late ToolLoopHarness h;
    late Assistant defaultAssistant;
    late Assistant emptyAssistant;
    await tester.runAsync(() async {
      h = await ToolLoopHarness.create(registry: ToolRegistry([]));
      final asstRepo = AssistantRepository(h.database);
      defaultAssistant = await asstRepo.ensureDefault();
      emptyAssistant = Assistant(
        id: 'a-zero-mem',
        name: '空记忆助手',
        systemPrompt: '',
        createdAt: DateTime(2026, 12, 18),
      );
      await asstRepo.save(emptyAssistant);
      await MemoryRepository(h.database).add(
        content: '默认助手专属：记住测试偏好',
        scopeType: MemoryScopeType.assistant,
        ownerId: defaultAssistant.id,
        assistantId: defaultAssistant.id,
      );
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);

    await _pumpPage(tester, h, const MemoriesPage(), 1.0, false);

    // 切到「助手」作用域：即便只有 1 个助手有记忆，也必须展示全部助手芯片（含 0 条的助手）。
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('memory-scope-segmented')),
        matching: find.text('助手'),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('memory-owner-filter-strip')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('memory-owner-${defaultAssistant.id}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('memory-owner-${emptyAssistant.id}')),
      findsOneWidget,
    );

    // 选中「空记忆助手」后列表显示暂无匹配，再点右上角 + 新增记忆默认预选该助手。
    await tester.tap(find.byKey(ValueKey('memory-owner-${emptyAssistant.id}')));
    await tester.pumpAndSettle();
    expect(find.text('暂无匹配的记忆'), findsOneWidget);

    await tester.tap(find.byTooltip('添加记忆'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, '写入长期偏好或项目事实'),
      '空记忆助手第一条专属记忆',
    );
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await _settleDb(tester);

    final stored = await tester.runAsync(
      () => MemoryRepository(h.database).listAll(),
    );
    final added = stored!.firstWhere((e) => e.content == '空记忆助手第一条专属记忆');
    expect(added.scopeType, MemoryScopeType.assistant);
    expect(added.ownerId, emptyAssistant.id);
    expect(find.text('空记忆助手第一条专属记忆'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmountAndFlush(tester);
  });
}
