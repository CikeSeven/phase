import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/command_task.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/features/chat/chat_markdown.dart';
import 'package:phase/features/chat/chat_transcript.dart';
import 'package:phase/features/chat/message_bubble.dart';
import 'package:phase/features/chat/turn_bead_flight.dart';
import 'package:phase/features/chat/turn_choreography.dart';
import 'package:phase/features/chat/turn_choreography_providers.dart';
import 'package:phase/features/chat/turn_section_widgets.dart';
import 'package:phase/features/chat/turn_stage_state.dart';
import 'package:phase/features/chat/turn_stitch_row.dart';
import 'package:phase/features/tools/tool_card.dart';

class _MemoryToolCalls implements ToolCallRepository {
  _MemoryToolCalls(this._records);

  final Map<String, ToolCallRecord> _records;

  @override
  Stream<ToolCallRecord> watchById(String id) {
    final record = _records[id];
    if (record == null) return const Stream.empty();
    return Stream.value(record);
  }

  @override
  Stream<Map<String, ToolCallRecord>> watchByIds(List<String> ids) =>
      Stream.value({
        for (final id in ids)
          if (_records[id] != null) id: _records[id]!,
      });

  @override
  Future<ToolCallRecord> getById(String id) async => _records[id]!;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final baseTime = DateTime(2026, 12, 9, 16, 0);
  const workspace = WorkspaceSnapshot(
    id: 'ws-1',
    name: '默认工作区',
    rootPath: '/workspace',
    environmentRoot: '/rootfs',
    environmentRevision: 'rev-1',
  );

  ToolCallRecord makeRecord({
    required String id,
    required String toolName,
    ToolCallStatus status = ToolCallStatus.succeeded,
    Map<String, dynamic> arguments = const {},
    String? result,
    int offsetSec = 0,
  }) {
    final start = baseTime.add(Duration(seconds: offsetSec));
    final end =
        status == ToolCallStatus.succeeded ||
            status == ToolCallStatus.failed ||
            status == ToolCallStatus.rejected ||
            status == ToolCallStatus.cancelled
        ? start.add(const Duration(seconds: 2))
        : null;
    return ToolCallRecord(
      id: id,
      runId: 'run-staged',
      assistantMessageId: 'a-staged',
      toolName: toolName,
      arguments: arguments,
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.allow,
      status: status,
      result: result ?? 'ok',
      createdAt: start,
      startedAt: start,
      finishedAt: end,
    );
  }

  CommandTask makeTask({
    required String id,
    String conversationId = 'c-staged',
    String? toolCallId,
    CommandTaskStatus status = CommandTaskStatus.running,
    bool notifyOnCompletion = true,
    TaskCompletionDelivery completionDelivery = TaskCompletionDelivery.none,
  }) => CommandTask(
    id: id,
    conversationId: conversationId,
    workspace: workspace,
    title: '后台构建 $id',
    command: 'flutter build apk',
    cwd: '/workspace',
    createdAt: baseTime,
    runId: 'run-staged',
    toolCallId: toolCallId,
    status: status,
    notifyOnCompletion: notifyOnCompletion,
    completionDelivery: completionDelivery,
  );

  group('分段编排与后台挂起判定（纯函数）', () {
    test('多段正文交替工具调用：未完全结束时按正文分段各自收束，完全结束后统一合拢且针脚 ID 恒定', () {
      final records = <String, ToolCallRecord>{
        's0-1': makeRecord(
          id: 's0-1',
          toolName: 'read_file',
          arguments: const {'path': 'lib/a.dart'},
          offsetSec: 0,
        ),
        's0-2': makeRecord(
          id: 's0-2',
          toolName: 'shell',
          arguments: const {'command': 'echo stage0'},
          offsetSec: 2,
        ),
        's1-1': makeRecord(
          id: 's1-1',
          toolName: 'shell',
          arguments: const {'command': 'echo stage1-a'},
          offsetSec: 5,
        ),
        's1-2': makeRecord(
          id: 's1-2',
          toolName: 'edit_file',
          arguments: const {'path': 'lib/a.dart'},
          offsetSec: 7,
        ),
        's1-3': makeRecord(
          id: 's1-3',
          toolName: 'shell',
          arguments: const {'command': 'echo stage1-b'},
          offsetSec: 9,
        ),
        's1-4': makeRecord(
          id: 's1-4',
          toolName: 'shell',
          arguments: const {'command': 'echo stage1-c'},
          offsetSec: 11,
        ),
        's1-5': makeRecord(
          id: 's1-5',
          toolName: 'shell',
          status: ToolCallStatus.executing,
          arguments: const {'command': 'flutter test'},
          offsetSec: 13,
        ),
      };

      final runningMsg = ChatMessage(
        id: 'm-multi',
        conversationId: 'c-staged',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        createdAt: baseTime,
        parts: const [
          ReasoningPart(publicText: '先调研阶段。', durationMs: 2000),
          ToolCallPart(toolCallId: 's0-1'),
          ToolCallPart(toolCallId: 's0-2'),
          TextPart(text: '## 阶段一结论\n已完成排查，准备开始修改。'),
          ReasoningPart(publicText: '开始批量修改与验证。', durationMs: 2000),
          ToolCallPart(toolCallId: 's1-1'),
          ToolCallPart(toolCallId: 's1-2'),
          ToolCallPart(toolCallId: 's1-3'),
          ToolCallPart(toolCallId: 's1-4'),
          ToolCallPart(toolCallId: 's1-5'),
        ],
      );

      final running = compileTurnChoreography(
        message: runningMsg,
        isRunning: true,
        isError: false,
        showEndActions: false,
        windowSize: 4,
        records: records,
      );

      expect(running.hasProcess, isTrue);
      expect(running.isStagedMode, isTrue);
      expect(running.isTurnSettled, isFalse);
      expect(running.stages, hasLength(2));

      // 第 0 段已完成并有正文：本段 3 条前置步骤全收进段 0 针脚行，正文外露。
      final stage0 = running.stages[0];
      expect(stage0.isSettledStage, isTrue);
      expect(stage0.steps, hasLength(3));
      expect(stage0.foldCount, 3);
      expect(stage0.hasStitchRow, isTrue);
      expect(stage0.text, '## 阶段一结论\n已完成排查，准备开始修改。');

      // 第 1 段共 6 条步骤、窗口 W=4：前 2 条收进段 1 独立针脚行，后 4 条留在段 1 窗口。
      final stage1 = running.stages[1];
      expect(stage1.isSettledStage, isFalse);
      expect(stage1.steps, hasLength(6));
      expect(stage1.foldCount, 2);
      expect(stage1.hasStitchRow, isTrue);
      expect(stage1.showLiveCursor, isTrue);
      expect(stage1.text, isNull);

      // 整轮完成后合拢为单一顶部总针脚行，且各单针 ID 与分段模式完全一致。
      final settledRecords = {
        ...records,
        's1-5': makeRecord(
          id: 's1-5',
          toolName: 'shell',
          arguments: const {'command': 'flutter test'},
          offsetSec: 13,
        ),
      };
      final doneMsg = runningMsg.copyWith(
        status: MessageStatus.completed,
        parts: [
          ...runningMsg.parts,
          const TextPart(text: '全部修改与测试均已通过。'),
        ],
      );
      final settled = compileTurnChoreography(
        message: doneMsg,
        isRunning: false,
        isError: false,
        showEndActions: true,
        windowSize: 4,
        records: settledRecords,
      );

      expect(settled.isStagedMode, isFalse);
      expect(settled.isTurnSettled, isTrue);
      expect(settled.finalAnswer, '全部修改与测试均已通过。');
      expect(settled.steps.whereType<NarrationChoreographyRow>(), hasLength(1));
      expect(
        settled.steps.whereType<NarrationChoreographyRow>().single.text,
        '## 阶段一结论\n已完成排查，准备开始修改。',
      );
      final settledNonGapIds = {
        for (final s in settled.foldedStitches)
          if (!s.isGap) s.id,
      };
      for (final s in stage0.foldedStitches.where((s) => !s.isGap)) {
        expect(settledNonGapIds, contains(s.id));
      }
      for (final s in stage1.foldedStitches.where((s) => !s.isGap)) {
        expect(settledNonGapIds, contains(s.id));
      }
      expect(
        settled.foldedStitches.any((s) => s.kind == StitchKind.gap),
        isTrue,
      );
    });

    test('后台挂起任务等待完成判定与边界（运行中 / pending 空窗 / 静默任务 / 暂停与失败）', () {
      final msg = ChatMessage(
        id: 'm-bg',
        conversationId: 'c-staged',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        createdAt: baseTime,
        parts: const [
          ToolCallPart(toolCallId: 'bg-tc-1'),
          TextPart(text: '已在后台启动构建，完成后会继续检查。'),
        ],
      );

      // 1. 活跃后台任务且 notifyOnCompletion=true -> 视为尚未完全结束。
      expect(
        hasAwaitingBackgroundTasks(
          message: msg,
          tasks: [
            makeTask(
              id: 't1',
              toolCallId: 'bg-tc-1',
              status: CommandTaskStatus.running,
              notifyOnCompletion: true,
            ),
          ],
        ),
        isTrue,
      );

      // 2. 刚结束处于 pending 排队续答空窗期 -> 仍视为未完全结束，避免提前闪烁合拢。
      expect(
        hasAwaitingBackgroundTasks(
          message: msg,
          tasks: [
            makeTask(
              id: 't1',
              toolCallId: 'bg-tc-1',
              status: CommandTaskStatus.succeeded,
              notifyOnCompletion: true,
              completionDelivery: TaskCompletionDelivery.pending,
            ),
          ],
        ),
        isTrue,
      );

      // 3. 边界：notifyOnCompletion=false 的常驻后台任务（不自动续答）-> 算完全结束。
      expect(
        hasAwaitingBackgroundTasks(
          message: msg,
          tasks: [
            makeTask(
              id: 't1',
              toolCallId: 'bg-tc-1',
              status: CommandTaskStatus.running,
              notifyOnCompletion: false,
            ),
          ],
        ),
        isFalse,
      );

      // 4. 边界：已交付续答 / 用户暂停续答 / 续答错误阻塞 / 非本消息任务 / 已取消消息 -> 均返回 false。
      expect(
        hasAwaitingBackgroundTasks(
          message: msg,
          tasks: [
            makeTask(
              id: 't1',
              toolCallId: 'bg-tc-1',
              status: CommandTaskStatus.succeeded,
              completionDelivery: TaskCompletionDelivery.delivered,
            ),
          ],
        ),
        isFalse,
      );
      expect(
        hasAwaitingBackgroundTasks(
          message: msg,
          tasks: [makeTask(id: 't1', toolCallId: 'bg-tc-1')],
          completionsPaused: true,
        ),
        isFalse,
      );
      expect(
        hasAwaitingBackgroundTasks(
          message: msg,
          tasks: [makeTask(id: 't1', toolCallId: 'bg-tc-1')],
          hasCompletionError: true,
        ),
        isFalse,
      );
      expect(
        hasAwaitingBackgroundTasks(
          message: msg,
          tasks: [makeTask(id: 't-other', toolCallId: 'other-tc')],
        ),
        isFalse,
      );
      expect(
        hasAwaitingBackgroundTasks(
          message: msg.copyWith(status: MessageStatus.cancelled),
          tasks: [makeTask(id: 't1', toolCallId: 'bg-tc-1')],
        ),
        isFalse,
      );

      // 编排层在 awaitingBackgroundTasks=true 时保持分段未结束态。
      final waiting = compileTurnChoreography(
        message: msg,
        isRunning: false,
        awaitingBackgroundTasks: true,
        isError: false,
        showEndActions: false,
        records: {
          'bg-tc-1': makeRecord(
            id: 'bg-tc-1',
            toolName: 'shell',
            arguments: const {'command': 'flutter build', 'background': true},
          ),
        },
      );
      expect(waiting.isStagedMode, isTrue);
      expect(waiting.isTurnSettled, isFalse);
      expect(waiting.awaitingBackgroundTasks, isTrue);
      expect(waiting.stages.single.foldCount, 1);
      expect(waiting.stages.single.isSettledStage, isTrue);
    });

    test('边界：先发正文再调用工具时首段不生成空针脚行；仅思考分段不显示 0 步', () {
      final records = {
        't1': makeRecord(id: 't1', toolName: 'shell'),
        't2': makeRecord(id: 't2', toolName: 'shell'),
      };
      final msg = ChatMessage(
        id: 'm-lead-text',
        conversationId: 'c-staged',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        createdAt: baseTime,
        parts: const [
          TextPart(text: '先说开场计划。'),
          ToolCallPart(toolCallId: 't1'),
          TextPart(text: '第一批执行完成。'),
          ReasoningPart(publicText: '思考下一步。', durationMs: 2000),
          TextPart(text: '仅思考后的说明。'),
          ToolCallPart(toolCallId: 't2'),
        ],
      );

      final staged = compileTurnChoreography(
        message: msg,
        isRunning: true,
        isError: false,
        showEndActions: false,
        records: records,
      );

      expect(staged.isStagedMode, isTrue);
      expect(staged.stages, hasLength(4));
      expect(staged.stages[0].hasStitchRow, isFalse);
      expect(staged.stages[0].text, '先说开场计划。');
      expect(staged.stages[1].hasStitchRow, isTrue);
      expect(staged.stages[1].totalStepCount, 1);
      expect(staged.stages[2].hasStitchRow, isTrue);
      expect(staged.stages[2].totalStepCount, 0);
    });
  });

  group('分段渲染、Markdown 展示与后台任务挂起交互（浅色 / 深色）', () {
    Widget wrapApp(Widget child, {required bool dark, bool reduced = true}) =>
        MaterialApp(
          theme: dark ? AppTheme.dark() : AppTheme.light(),
          builder: (context, inner) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
            child: inner!,
          ),
          home: Scaffold(body: ListView(children: [child])),
        );

    testWidgets('挂起后台任务期间历史正文外露并按 Markdown 渲染，完全结束后收起且展开仍走 Markdown', (
      tester,
    ) async {
      for (final dark in const [false, true]) {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final records = {
          't1': makeRecord(
            id: 't1',
            toolName: 'shell',
            arguments: const {
              'command': 'flutter build apk',
              'background': true,
              'description': '后台构建安装包',
            },
            offsetSec: 0,
          ),
          't2': makeRecord(
            id: 't2',
            toolName: 'read_file',
            arguments: const {'path': 'build/log.txt'},
            offsetSec: 12,
          ),
        };

        final stage1Msg = ChatMessage(
          id: 'm-bg-ui-$dark',
          conversationId: 'c-staged',
          role: ChatRole.assistant,
          status: MessageStatus.completed,
          modelLabel: '相月',
          createdAt: baseTime,
          parts: const [
            ReasoningPart(publicText: '先启动后台构建任务。', durationMs: 2000),
            ToolCallPart(toolCallId: 't1'),
            TextPart(text: '### 构建已挂起\n已在后台运行 `flutter build apk`，完成后继续检查。'),
          ],
        );

        // 阶段 1：Run 1 暂时结束但仍在等待后台任务 -> 不算完全结束。
        await tester.pumpWidget(
          wrapApp(
            MessageBubble(
              message: stage1Msg,
              isRunning: false,
              awaitingBackgroundTasks: true,
              toolRecordsOverride: records,
              runTimingOverride: TurnRunTiming(
                createdAt: baseTime,
                status: RunStatus.completed,
              ),
            ),
            dark: dark,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(TurnStitchRow), findsOneWidget);
        expect(find.byType(AwaitingBackgroundTasksRow), findsOneWidget);
        expect(find.textContaining('等待后台任务'), findsWidgets);
        expect(
          find.byKey(const ValueKey('turn-end-actions-row')),
          findsNothing,
        );
        expect(find.byType(ChatMarkdown), findsOneWidget);

        // 阶段 2：后台任务完成触发续答，新阶段启动 -> 段 0 正文继续外露不收起。
        final stage2RunningMsg = stage1Msg.copyWith(
          status: MessageStatus.streaming,
          parts: [
            ...stage1Msg.parts,
            const ReasoningPart(publicText: '后台任务已完成，读取日志。', durationMs: 1500),
            const ToolCallPart(toolCallId: 't2'),
          ],
        );
        await tester.pumpWidget(
          wrapApp(
            MessageBubble(
              message: stage2RunningMsg,
              isRunning: true,
              awaitingBackgroundTasks: false,
              toolRecordsOverride: records,
              runTimingOverride: TurnRunTiming(
                createdAt: baseTime,
                status: RunStatus.running,
              ),
            ),
            dark: dark,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(TurnStageTextRow), findsOneWidget);
        expect(find.byType(ChatMarkdown), findsOneWidget);
        expect(find.byType(AwaitingBackgroundTasksRow), findsNothing);
        // 段 0 的针脚行仍可点开独立查看段 0 过程。
        await tester.tap(find.byKey(const ValueKey('turn-stitch-toggle')));
        await tester.pumpAndSettle();
        expect(find.byType(ToolCard), findsNWidgets(2));
        await tester.tap(find.byKey(const ValueKey('turn-stitch-toggle')));
        await tester.pumpAndSettle();

        // 阶段 3：续答输出最终正文且大轮完全结束 -> 历史正文收起，底部出现操作栏。
        final finalDoneMsg = stage2RunningMsg.copyWith(
          status: MessageStatus.completed,
          parts: [
            ...stage2RunningMsg.parts,
            const TextPart(text: '构建与校验全部完成。'),
          ],
        );
        await tester.pumpWidget(
          wrapApp(
            MessageBubble(
              message: finalDoneMsg,
              isRunning: false,
              awaitingBackgroundTasks: false,
              toolRecordsOverride: records,
              runTimingOverride: TurnRunTiming(
                createdAt: baseTime,
                finishedAt: baseTime.add(const Duration(seconds: 20)),
                status: RunStatus.completed,
              ),
            ),
            dark: dark,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(TurnStageTextRow), findsNothing);
        expect(
          find.byKey(const ValueKey('turn-end-actions-row')),
          findsOneWidget,
        );
        expect(find.byType(ChatMarkdown), findsOneWidget);
        expect(find.text('构建与校验全部完成。', findRichText: true), findsOneWidget);

        // 点击顶部总针脚行展开历史过程：历史正文通过 ProcessNarrationRow -> ChatMarkdown 完整渲染！
        await tester.tap(find.byKey(const ValueKey('turn-stitch-toggle')));
        await tester.pumpAndSettle();

        expect(find.byType(ProcessNarrationRow), findsOneWidget);
        expect(find.byType(ChatMarkdown), findsNWidgets(2));
        expect(
          find.byKey(
            ValueKey('process-narration-markdown-narr-m-bg-ui-$dark-0'),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('大轮完全结束：跨段针脚移动动画与起手即动收起验证', () {
    testWidgets('多段完全结束时，下方分段针脚经左侧丝线飞入顶部总针脚行，首段针脚不重播，历史正文起手即动平滑收起', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final userMsg = ChatMessage(
        id: 'u-mig-1',
        conversationId: 'c-mig',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '多段任务请分段汇报并执行')],
        createdAt: baseTime,
      );

      final records = <String, ToolCallRecord>{
        's0-t1': makeRecord(
          id: 's0-t1',
          toolName: 'read_file',
          arguments: const {'path': 'lib/main.dart'},
          offsetSec: 0,
        ),
        's0-t2': makeRecord(
          id: 's0-t2',
          toolName: 'shell',
          arguments: const {'command': 'echo stage0'},
          offsetSec: 2,
        ),
        's1-t1': makeRecord(
          id: 's1-t1',
          toolName: 'edit_file',
          arguments: const {'path': 'lib/a.dart'},
          offsetSec: 5,
        ),
        's1-t2': makeRecord(
          id: 's1-t2',
          toolName: 'shell',
          arguments: const {'command': 'echo step1'},
          offsetSec: 7,
        ),
        's1-t3': makeRecord(
          id: 's1-t3',
          toolName: 'shell',
          arguments: const {'command': 'echo step2'},
          offsetSec: 9,
        ),
        's1-t4': makeRecord(
          id: 's1-t4',
          toolName: 'shell',
          arguments: const {'command': 'echo step3'},
          offsetSec: 11,
        ),
      };

      // 活跃多段状态（W=3）：
      // Stage 0: 3 步全收进顶部针脚行（3 颗针脚） + Stage 0 历史正文（3 行足够测量高度收缩）
      // Stage 1: 5 步，前 2 步收进 Stage 1 独立针脚行（2 颗针脚），后 3 步在 Stage 1 窗口内 + Stage 1 最终正文
      final stagedRunningMsg = ChatMessage(
        id: 'a-mig-1',
        conversationId: 'c-mig',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        modelLabel: '相月',
        createdAt: baseTime,
        parts: const [
          ReasoningPart(publicText: '第一段思考。', durationMs: 1200),
          ToolCallPart(toolCallId: 's0-t1'),
          ToolCallPart(toolCallId: 's0-t2'),
          TextPart(
            text: '这是第一段较长的阶段性汇报正文，用于验证大轮完全结束时它会起手即动地平滑收起。\n\n第二段补充细节说明，确保高度大于 80dp。',
          ),
          ReasoningPart(publicText: '第二段思考。', durationMs: 1200),
          ToolCallPart(toolCallId: 's1-t1'),
          ToolCallPart(toolCallId: 's1-t2'),
          ToolCallPart(toolCallId: 's1-t3'),
          ToolCallPart(toolCallId: 's1-t4'),
          TextPart(text: '全部修改与校验已完成，这是最终回答。'),
        ],
      );

      final messagesNotifier = ValueNotifier<List<ChatMessage>>([
        userMsg,
        stagedRunningMsg,
      ]);
      final generatingNotifier = ValueNotifier<bool>(true);
      addTearDown(messagesNotifier.dispose);
      addTearDown(generatingNotifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith(
              (_) => _MemoryToolCalls(records),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ListenableBuilder(
                listenable: Listenable.merge([
                  messagesNotifier,
                  generatingNotifier,
                ]),
                builder: (_, _) => ChatTranscript(
                  conversationId: 'c-mig',
                  messages: messagesNotifier.value,
                  isGenerating: generatingNotifier.value,
                  topPadding: 64,
                  bottomPadding: 96,
                  windowSize: 3,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 120));

      // 确认活跃多段态下同时存在顶部段 0 针脚行、段 0 历史正文与段 1 独立针脚行。
      final stage0TextWrapKey = const ValueKey(
        'stage-text-wrap-stage-a-mig-1-0',
      );
      final stage1StitchWrapKey = const ValueKey(
        'stage-stitch-wrap-stage-a-mig-1-1',
      );
      expect(find.byKey(const ValueKey('turn-stitch-toggle')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('turn-stitch-toggle-stage-1')),
        findsOneWidget,
      );
      expect(find.byKey(stage0TextWrapKey), findsOneWidget);
      expect(find.byKey(stage1StitchWrapKey), findsOneWidget);

      final initialStage0TextHeight = tester
          .getSize(find.byKey(stage0TextWrapKey))
          .height;
      final initialStage1StitchHeight = tester
          .getSize(find.byKey(stage1StitchWrapKey))
          .height;
      expect(initialStage0TextHeight, greaterThan(40));
      expect(initialStage1StitchHeight, greaterThan(30));

      final overlay = tester.widget<TurnBeadFlightOverlay>(
        find.byType(TurnBeadFlightOverlay),
      );
      final beadCtrl = overlay.controller;
      final spawnedBeforeSettle = beadCtrl.debugSpawnedCount;

      // 触发大轮完全结束！
      generatingNotifier.value = false;
      messagesNotifier.value = [
        userMsg,
        stagedRunningMsg.copyWith(status: MessageStatus.completed),
      ];
      await tester.pump();

      // Stage 0 原有 3 针不动，仅 Stage 1 的 2 颗已收束针脚 + 3 颗窗口步骤 = 5 颗新针脚起飞！
      expect(beadCtrl.debugSpawnedCount - spawnedBeforeSettle, 5);

      // 验证来自 Stage 1 针脚条的迁移针脚先向左归入丝线，随后抵达顶部总针脚行真实单针锚点。
      var sawMigratedBeadNearRail = false;
      var sawMigratedResolved = false;
      double? heightAt90msText;
      double? heightAt90msStitch;

      for (var elapsed = 0; elapsed < 1600; elapsed += 30) {
        if (elapsed == 90) {
          if (find.byKey(stage0TextWrapKey).evaluate().isNotEmpty) {
            heightAt90msText = tester
                .getSize(find.byKey(stage0TextWrapKey))
                .height;
          }
          if (find.byKey(stage1StitchWrapKey).evaluate().isNotEmpty) {
            heightAt90msStitch = tester
                .getSize(find.byKey(stage1StitchWrapKey))
                .height;
          }
        }
        for (final snap in beadCtrl.debugBeadSnapshots) {
          if (snap.stitchId == 'tool-s1-t1#0') {
            if (snap.resolvedFromStitch) sawMigratedResolved = true;
            // 在沿丝线上行阶段（progress 约 0.25~0.55），珠子应紧贴左侧丝线（x <= 26dp）。
            if (snap.progress >= 0.20 &&
                snap.progress <= 0.50 &&
                snap.position.dx <= 28.0) {
              sawMigratedBeadNearRail = true;
            }
          }
        }
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pumpAndSettle();

      // 符合 docs/rules/motion.md §2：反向收起约 20% 时长（90ms / 440ms）高度已收缩超过 40%！
      expect(heightAt90msText, isNotNull, reason: '90ms 时历史正文应处于起手即动平滑收起中');
      expect(
        heightAt90msText!,
        lessThan(initialStage0TextHeight * 0.60),
        reason: '历史正文收起在 20% 时长内须完成 40% 以上收缩',
      );
      expect(
        heightAt90msStitch,
        isNotNull,
        reason: '90ms 时下方分段针脚行应处于起手即动平滑收起中',
      );
      expect(
        heightAt90msStitch!,
        lessThan(initialStage1StitchHeight * 0.60),
        reason: '下方分段针脚行收起在 20% 时长内须完成 40% 以上收缩',
      );

      expect(sawMigratedResolved, isTrue, reason: '迁移针脚应精准命中顶部总针脚行真实单针锚点');
      expect(
        sawMigratedBeadNearRail,
        isTrue,
        reason: '下方分段迁移针脚应先左滑归入左侧丝线再上行，不斜穿正文',
      );

      // 动画完全落地后：仅留唯一顶部总针脚行 + 最终正文，无残留退场项与 Ticker。
      expect(find.byKey(stage0TextWrapKey), findsNothing);
      expect(find.byKey(stage1StitchWrapKey), findsNothing);
      expect(find.byType(TurnStitchRow), findsOneWidget);
      expect(
        find.text('全部修改与校验已完成，这是最终回答。', findRichText: true),
        findsOneWidget,
      );
      expect(beadCtrl.hasActiveBeads, isFalse);
      expect(beadCtrl.debugTickerActive, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('减少动画模式下大轮合拢零珠子生成、零残留 Ticker 且直接到位', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final userMsg = ChatMessage(
        id: 'u-red-1',
        conversationId: 'c-red',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '减少动画合拢检查')],
        createdAt: baseTime,
      );
      final records = {
        'r1': makeRecord(id: 'r1', toolName: 'shell'),
        'r2': makeRecord(id: 'r2', toolName: 'shell'),
      };
      final stagedMsg = ChatMessage(
        id: 'a-red-1',
        conversationId: 'c-red',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        modelLabel: '相月',
        createdAt: baseTime,
        parts: const [
          ToolCallPart(toolCallId: 'r1'),
          TextPart(text: '阶段一正文'),
          ToolCallPart(toolCallId: 'r2'),
          TextPart(text: '最终正文'),
        ],
      );

      final messagesNotifier = ValueNotifier<List<ChatMessage>>([
        userMsg,
        stagedMsg,
      ]);
      final generatingNotifier = ValueNotifier<bool>(true);
      addTearDown(messagesNotifier.dispose);
      addTearDown(generatingNotifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith(
              (_) => _MemoryToolCalls(records),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: Scaffold(
              body: ListenableBuilder(
                listenable: Listenable.merge([
                  messagesNotifier,
                  generatingNotifier,
                ]),
                builder: (_, _) => ChatTranscript(
                  conversationId: 'c-red',
                  messages: messagesNotifier.value,
                  isGenerating: generatingNotifier.value,
                  topPadding: 64,
                  bottomPadding: 96,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(TurnStageTextRow), findsOneWidget);

      generatingNotifier.value = false;
      messagesNotifier.value = [
        userMsg,
        stagedMsg.copyWith(status: MessageStatus.completed),
      ];
      await tester.pumpAndSettle();

      final overlay = tester.widget<TurnBeadFlightOverlay>(
        find.byType(TurnBeadFlightOverlay),
      );
      expect(overlay.controller.debugSpawnedCount, 0);
      expect(overlay.controller.debugTickerActive, isFalse);
      expect(find.byType(TurnStageTextRow), findsNothing);
      expect(find.byType(TurnStitchRow), findsOneWidget);
      expect(find.text('最终正文', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('三段含后台任务挂起续答全周期：等待后台任务期间不触发合拢，续答彻底结束后两段下方针脚与历史正文一并归槽', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final userMsg = ChatMessage(
        id: 'u-bg-3',
        conversationId: 'c-bg-3',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '分三段并挂起后台任务')],
        createdAt: baseTime,
      );

      final records = {
        't0': makeRecord(
          id: 't0',
          toolName: 'read_file',
          arguments: const {'path': 'lib/a.dart'},
          offsetSec: 0,
        ),
        't1': makeRecord(
          id: 't1',
          toolName: 'shell',
          arguments: const {'command': 'sleep 5', 'background': true},
          offsetSec: 2,
        ),
        't2': makeRecord(
          id: 't2',
          toolName: 'edit_file',
          arguments: const {'path': 'lib/b.dart'},
          offsetSec: 8,
        ),
      };

      // 1) 前两段完成后挂起后台任务 t1：isGenerating=false, awaitingBackgroundTasks=true
      final awaitingMsg = ChatMessage(
        id: 'a-bg-3',
        conversationId: 'c-bg-3',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        modelLabel: '相月',
        createdAt: baseTime,
        parts: const [
          ToolCallPart(toolCallId: 't0'),
          TextPart(text: '### 第一段排查\n已阅读基础代码。'),
          ToolCallPart(toolCallId: 't1'),
          TextPart(text: '### 第二段后台执行\n已挂起后台编译，等待完成后继续。'),
        ],
      );

      final messagesNotifier = ValueNotifier<List<ChatMessage>>([
        userMsg,
        awaitingMsg,
      ]);
      final generatingNotifier = ValueNotifier<bool>(false);
      final awaitingNotifier = ValueNotifier<bool>(true);
      addTearDown(messagesNotifier.dispose);
      addTearDown(generatingNotifier.dispose);
      addTearDown(awaitingNotifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith(
              (_) => _MemoryToolCalls(records),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: ListenableBuilder(
                listenable: Listenable.merge([
                  messagesNotifier,
                  generatingNotifier,
                  awaitingNotifier,
                ]),
                builder: (_, _) => ChatTranscript(
                  conversationId: 'c-bg-3',
                  messages: messagesNotifier.value,
                  isGenerating: generatingNotifier.value,
                  awaitingBackgroundTasks: awaitingNotifier.value,
                  topPadding: 64,
                  bottomPadding: 96,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 120));

      // 等待后台任务期间：保持分段态，两段针脚行、两段 Markdown 正文与等待提示并存，不出现结束操作栏。
      expect(find.byType(TurnStitchRow), findsNWidgets(2));
      expect(find.byType(TurnStageTextRow), findsOneWidget);
      expect(find.byType(ChatMarkdown), findsNWidgets(2));
      expect(find.byType(AwaitingBackgroundTasksRow), findsOneWidget);
      expect(find.byKey(const ValueKey('turn-end-actions-row')), findsNothing);

      final overlay = tester.widget<TurnBeadFlightOverlay>(
        find.byType(TurnBeadFlightOverlay),
      );
      final beadCtrl = overlay.controller;
      final spawnedBeforeResume = beadCtrl.debugSpawnedCount;

      // 2) 后台任务结束触发第三段续答（isGenerating=true, awaiting=false）
      awaitingNotifier.value = false;
      generatingNotifier.value = true;
      final stage3Running = awaitingMsg.copyWith(
        status: MessageStatus.streaming,
        parts: [
          ...awaitingMsg.parts,
          const ToolCallPart(toolCallId: 't2'),
        ],
      );
      messagesNotifier.value = [userMsg, stage3Running];
      await tester.pump(const Duration(milliseconds: 120));

      // 仍处于分段态：第一、第二段正文全部保持外露，第三段工具在窗口中运行。
      expect(find.byType(TurnStageTextRow), findsNWidgets(2));
      expect(find.byType(AwaitingBackgroundTasksRow), findsNothing);

      // 3) 第三段输出最终正文并彻底结束：Stage 1 的 t1（从针脚条迁移）与 Stage 2 的 t2（从窗口迁移）共同飞入顶部。
      generatingNotifier.value = false;
      messagesNotifier.value = [
        userMsg,
        stage3Running.copyWith(
          status: MessageStatus.completed,
          parts: [
            ...stage3Running.parts,
            const TextPart(text: '全部三段任务执行完毕，这是最终结论。'),
          ],
        ),
      ];
      await tester.pump();

      expect(beadCtrl.debugSpawnedCount - spawnedBeforeResume, 2);

      await tester.pumpAndSettle();

      expect(find.byType(TurnStageTextRow), findsNothing);
      expect(find.byType(TurnStitchRow), findsOneWidget);
      expect(
        find.byKey(const ValueKey('turn-end-actions-row')),
        findsOneWidget,
      );
      expect(beadCtrl.hasActiveBeads, isFalse);
      expect(beadCtrl.debugTickerActive, isFalse);

      // 展开总针脚行后，两段历史正文均以完整 ChatMarkdown 渲染。
      await tester.tap(find.byKey(const ValueKey('turn-stitch-toggle')));
      await tester.pumpAndSettle();
      expect(find.byType(ProcessNarrationRow), findsNWidgets(2));
      expect(find.byType(ChatMarkdown), findsNWidgets(3));
      expect(find.text('第一段排查', findRichText: true), findsOneWidget);
      expect(find.text('第二段后台执行', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('后台批量跳段与无尾答终局合拢：历史各段步骤全部可见且不滞留未挂载退场项', (tester) async {
      tester.view.physicalSize = const Size(390, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final userMsg = ChatMessage(
        id: 'u-bg-staged',
        conversationId: 'c-bg-staged',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '分段在后台继续运行并中断')],
        createdAt: baseTime,
      );

      final records = <String, ToolCallRecord>{
        for (var i = 0; i < 8; i++)
          'st-$i': makeRecord(
            id: 'st-$i',
            toolName: 'shell',
            arguments: {'command': 'echo step-$i'},
            offsetSec: i * 2,
          ),
      };

      // 1) 前台仅渲染 Stage 0 的前 2 步。
      final initialMsg = ChatMessage(
        id: 'a-bg-staged',
        conversationId: 'c-bg-staged',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        modelLabel: '相月',
        createdAt: baseTime,
        parts: const [
          ToolCallPart(toolCallId: 'st-0'),
          ToolCallPart(toolCallId: 'st-1'),
        ],
      );

      final messagesNotifier = ValueNotifier<List<ChatMessage>>([
        userMsg,
        initialMsg,
      ]);
      final generatingNotifier = ValueNotifier<bool>(true);
      addTearDown(messagesNotifier.dispose);
      addTearDown(generatingNotifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith(
              (_) => _MemoryToolCalls(records),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ListenableBuilder(
                listenable: Listenable.merge([
                  messagesNotifier,
                  generatingNotifier,
                ]),
                builder: (_, _) => ChatTranscript(
                  conversationId: 'c-bg-staged',
                  messages: messagesNotifier.value,
                  isGenerating: generatingNotifier.value,
                  topPadding: 16,
                  bottomPadding: 16,
                  windowSize: 3,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 80));

      // 2) 单帧跳至两段活跃态（Stage 0 共 4 步已收束 + 正文；Stage 1 共 3 步 + 末段正文，且 Stage 1 从未挂载过）。
      final stagedJumpMsg = initialMsg.copyWith(
        parts: const [
          ToolCallPart(toolCallId: 'st-0'),
          ToolCallPart(toolCallId: 'st-1'),
          ToolCallPart(toolCallId: 'st-2'),
          ToolCallPart(toolCallId: 'st-3'),
          TextPart(text: '阶段一中间总结。'),
          ToolCallPart(toolCallId: 'st-4'),
          ToolCallPart(toolCallId: 'st-5'),
          ToolCallPart(toolCallId: 'st-6'),
          TextPart(text: '阶段二暂态正文。'),
        ],
      );
      messagesNotifier.value = [userMsg, stagedJumpMsg];
      for (var i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }

      // 展开 Stage 0 针脚行：必须包含全部 4 步（含后台新增的 st-2、st-3），不止前 2 步。
      await tester.tap(find.byKey(const ValueKey('turn-stitch-toggle')));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      final stage0History = find.byKey(
        const ValueKey('stage-history-stage-a-bg-staged-0'),
      );
      expect(
        find.descendant(of: stage0History, matching: find.byType(ToolCard)),
        findsNWidgets(4),
      );

      // 3) 随后后台又追加工具 st-7 并在无最终正文时结束（原末段正文从未以 stage-text-wrap 挂载过）。
      final finishedNoTailText = stagedJumpMsg.copyWith(
        status: MessageStatus.cancelled,
        parts: [
          ...stagedJumpMsg.parts,
          const ToolCallPart(toolCallId: 'st-7'),
        ],
      );
      generatingNotifier.value = false;
      messagesNotifier.value = [userMsg, finishedNoTailText];
      await tester.pumpAndSettle();

      // 展开顶部总针脚行：全部 8 步工具卡与两段历史正文均完整可见，无滞留退场项。
      await tester.tap(find.byKey(const ValueKey('turn-stitch-toggle')));
      await tester.pumpAndSettle();
      final totalHistory = find.byKey(const ValueKey('turn-history-panel'));
      expect(totalHistory, findsOneWidget);
      expect(
        find.descendant(of: totalHistory, matching: find.byType(ToolCard)),
        findsNWidgets(8),
      );
      expect(
        find.descendant(
          of: totalHistory,
          matching: find.byType(ProcessNarrationRow),
        ),
        findsNWidgets(2),
      );
      expect(tester.takeException(), isNull);
    });
  });
}
