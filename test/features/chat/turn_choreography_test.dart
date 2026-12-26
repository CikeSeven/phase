import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_spacing.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/features/chat/choreography_primitives.dart';
import 'package:phase/features/chat/message_bubble.dart';
import 'package:phase/features/chat/qiaoyue_thread_rail.dart';
import 'package:phase/features/chat/streaming_tool_call.dart';
import 'package:phase/features/chat/turn_choreography.dart';
import 'package:phase/features/chat/turn_choreography_providers.dart';
import 'package:phase/features/chat/turn_section_widgets.dart';
import 'package:phase/features/chat/turn_stitch_row.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_diff_view.dart';

void main() {
  final baseTime = DateTime(2026, 12, 7, 16, 50);

  ToolCallRecord toolRecord({
    required String id,
    required String toolName,
    ToolCallStatus status = ToolCallStatus.succeeded,
    Map<String, dynamic> arguments = const {},
    String? result,
    ToolSource? source,
    DateTime? startedAt,
    DateTime? finishedAt,
    DateTime? confirmationExpiresAt,
    String? resultMessageId,
  }) {
    final start = startedAt ?? baseTime;
    final end =
        finishedAt ??
        (status == ToolCallStatus.succeeded ||
                status == ToolCallStatus.failed ||
                status == ToolCallStatus.rejected ||
                status == ToolCallStatus.cancelled
            ? start.add(const Duration(seconds: 2))
            : null);
    return ToolCallRecord(
      id: id,
      runId: 'run-1',
      assistantMessageId: 'msg-1',
      toolName: toolName,
      arguments: arguments,
      source: source,
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.allow,
      status: status,
      result: result,
      createdAt: start,
      startedAt: start,
      finishedAt: end,
      confirmationExpiresAt: confirmationExpiresAt,
      resultMessageId: resultMessageId,
    );
  }

  group('compileTurnChoreography 纯函数编排', () {
    test('完整多段任务：只读聚类、单次读取、失败后内联思考、去重文件汇总与针脚总结', () {
      final records = <String, ToolCallRecord>{
        // 第 1 段：7 项只读查阅 + 1 条 shell
        'r1': toolRecord(
          id: 'r1',
          toolName: 'list_files',
          arguments: const {'path': 'src/'},
          result: 'a\nb\nc',
        ),
        'r2': toolRecord(
          id: 'r2',
          toolName: 'read_file',
          arguments: const {'path': 'main.py'},
          result: 'line1\nline2',
        ),
        'r3': toolRecord(
          id: 'r3',
          toolName: 'read_file',
          arguments: const {'path': 'src/scheduler.py'},
          result: 'def run(): pass',
        ),
        'r4': toolRecord(
          id: 'r4',
          toolName: 'grep',
          arguments: const {'pattern': 'cron'},
          result: 'match1\nmatch2',
        ),
        's1': toolRecord(
          id: 's1',
          toolName: 'shell',
          arguments: const {'command': 'tail -n 200 logs/bot.log'},
          result: '{"stdout":"ok","stderr":"","exitCode":0}',
        ),
        // 第 2 段：修改文件（同一文件两次编辑累计增删行）+ 失败测试 + 内联复盘思考 + 再次编辑 + 测试通过
        'e1': toolRecord(
          id: 'e1',
          toolName: 'edit_file',
          arguments: const {
            'path': 'src/scheduler.py',
            'edits': [
              {
                'oldText': 'tz = UTC\n',
                'newText': 'tz = ZoneInfo("Asia/Shanghai")\n',
              },
            ],
          },
          result: '已替换 1 处文本。',
        ),
        'e2': toolRecord(
          id: 'e2',
          toolName: 'edit_file',
          arguments: const {
            'path': 'config.yaml',
            'edits': [
              {
                'oldText': 'push_time: "23:00"\n',
                'newText': 'push_time: "23:00"\ntimezone: Asia/Shanghai\n',
              },
            ],
          },
          result: '已替换 1 处文本。',
        ),
        't_fail': toolRecord(
          id: 't_fail',
          toolName: 'shell',
          status: ToolCallStatus.failed,
          arguments: const {'command': 'pytest -q'},
          result: '{"stdout":"1 failed","stderr":"","exitCode":1}',
        ),
        'r_one': toolRecord(
          id: 'r_one',
          toolName: 'read_file',
          arguments: const {'path': 'tests/test_scheduler.py'},
          result: 'def test_tz(): pass',
        ),
        'e3': toolRecord(
          id: 'e3',
          toolName: 'edit_file',
          arguments: const {
            'path': 'src/scheduler.py',
            'edits': [
              {'oldText': 'return tz\n', 'newText': 'return tz\n# verified\n'},
            ],
          },
          result: '已替换 1 处文本。',
        ),
        't_pass': toolRecord(
          id: 't_pass',
          toolName: 'shell',
          arguments: const {'command': 'pytest -q'},
          result: '{"stdout":"18 passed","stderr":"","exitCode":0}',
        ),
      };

      final message = ChatMessage(
        id: 'm-round1',
        conversationId: 'c1',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        createdAt: baseTime,
        parts: const [
          ReasoningPart(publicText: '先定位调度器时区问题。', durationMs: 3000),
          TextPart(text: '先看看调度相关代码和最近的日志。'),
          ToolCallPart(toolCallId: 'r1'),
          ToolCallPart(toolCallId: 'r2'),
          ToolCallPart(toolCallId: 'r3'),
          ToolCallPart(toolCallId: 'r4'),
          ToolCallPart(toolCallId: 's1'),
          ReasoningPart(publicText: '确认是 UTC 引起，改为显式时区。', durationMs: 4000),
          TextPart(text: '日志显示 23:00 任务被跳过，准备修复。'),
          ToolCallPart(toolCallId: 'e1'),
          ToolCallPart(toolCallId: 'e2'),
          ToolCallPart(toolCallId: 't_fail'),
          // 紧跟在失败工具后的思考必须留在同一段作为段内紧凑思考行，不开新段。
          ReasoningPart(publicText: '测试旧断言仍是 UTC，改一下预期。', durationMs: 2000),
          ToolCallPart(toolCallId: 'r_one'),
          ToolCallPart(toolCallId: 'e3'),
          ToolCallPart(toolCallId: 't_pass'),
          TextPart(text: '已修复时区问题并全部通过测试。'),
        ],
      );

      final result = compileTurnChoreography(
        message: message,
        isRunning: false,
        isError: false,
        showEndActions: true,
        records: records,
        runCreatedAt: baseTime,
        runFinishedAt: baseTime.add(const Duration(seconds: 42)),
      );

      expect(result.hasProcess, isTrue);
      expect(result.hasStitchRow, isTrue);
      expect(result.steps, hasLength(13));
      expect(result.foldCount, 13);
      expect(result.steps.every((s) => s.folded), isTrue);

      // 第 1 阶段：思考 + 旁白 + 4 项只读查阅聚类 + 1 条 shell。
      expect(result.steps[0], isA<ThinkingChoreographyRow>());
      expect(result.steps[1], isA<NarrationChoreographyRow>());
      expect(
        (result.steps[1] as NarrationChoreographyRow).text,
        '先看看调度相关代码和最近的日志。',
      );
      expect(result.steps[2], isA<ClusterChoreographyRow>());
      final cluster = result.steps[2] as ClusterChoreographyRow;
      expect(cluster.items, hasLength(4));
      expect(cluster.summary, contains('读 2 个文件'));
      expect(cluster.summary, contains('列出 src/'));
      expect(cluster.summary, contains('搜索 cron'));
      expect(result.steps[3], isA<ToolChoreographyRow>());

      // 失败测试后的思考成为独立思考行，单独读文件保持 compactWhileRunning。
      expect(result.steps.whereType<ThinkingChoreographyRow>(), hasLength(3));
      final singleRead = result.steps
          .whereType<ToolChoreographyRow>()
          .firstWhere((r) => r.toolCallId == 'r_one');
      expect(singleRead.compactWhileRunning, isTrue);

      // 无独立改动产出条时，针脚汇总行与最终回答之间丝线直接贯通。
      expect(result.stitchBottomLine, QiaoyueLineTone.thread);
      expect(result.finalAnswerTopLine, QiaoyueLineTone.thread);

      // 针脚包含段间间隔与失败针脚，且带失败恢复说明；同文件多次编辑仍按去重文件数统计。
      expect(
        result.foldedStitches.any((s) => s.kind == StitchKind.gap),
        isTrue,
      );
      expect(
        result.foldedStitches.any((s) => s.kind == StitchKind.fail),
        isTrue,
      );
      expect(result.failureNote, isNotNull);
      expect(result.summaryText, contains('读 3 个文件'));
      expect(result.summaryText, contains('搜索 1 次'));
      expect(result.summaryText, contains('3 条命令'));
      expect(result.summaryText, contains('改 2 个文件'));
      expect(result.finalAnswer, '已修复时区问题并全部通过测试。');
      expect(result.totalDuration, const Duration(seconds: 42));
    });

    test('运行中滚动窗口超出 W 才收起最早条目，钉住暂停收起，活跃待确认结前茜色后无丝线', () {
      final records = <String, ToolCallRecord>{
        'e1': toolRecord(
          id: 'e1',
          toolName: 'edit_file',
          arguments: const {
            'path': 'jobs/daily_push.py',
            'edits': [
              {'oldText': 'a = 1\n', 'newText': 'a = 2\n'},
            ],
          },
          result: 'ok',
        ),
        's1': toolRecord(
          id: 's1',
          toolName: 'shell',
          arguments: const {'command': 'pytest -q'},
          result: '{"stdout":"ok","stderr":"","exitCode":0}',
        ),
        'c1': toolRecord(
          id: 'c1',
          toolName: 'shell',
          status: ToolCallStatus.awaitingConfirmation,
          arguments: const {'command': 'pkill -f bot.py'},
        ),
      };

      final message = ChatMessage(
        id: 'm-round2',
        conversationId: 'c1',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        createdAt: baseTime,
        parts: const [
          ReasoningPart(publicText: '### 检查配置\n先定位调度器配置。', durationMs: 1000),
          ToolCallPart(toolCallId: 'e1'),
          ReasoningPart(publicText: '### 验证测试\n跑一下单元测试。', durationMs: 1000),
          ToolCallPart(toolCallId: 's1'),
          ReasoningPart(publicText: '### 重启进程\n需要用户确认重启命令。', durationMs: 1000),
          ToolCallPart(toolCallId: 'c1'),
        ],
      );

      final result = compileTurnChoreography(
        message: message,
        isRunning: true,
        isError: false,
        showEndActions: false,
        windowSize: 4,
        records: records,
      );

      // 6 条过程消息、窗口 W=4 -> 前 2 条折叠进针脚行，后 4 条留在窗口内。
      expect(result.steps, hasLength(6));
      expect(result.foldCount, 2);
      expect(result.hasStitchRow, isTrue);
      expect(result.showLiveCursor, isTrue);
      expect(result.foldedItemCount, 2);
      expect(result.foldedStepCount, 1);
      expect(result.steps[0].folded, isTrue);
      expect(result.steps[1].folded, isTrue);
      expect(result.steps[2].folded, isFalse);

      // 确认结上方茜色接入，下方不画丝线。
      final confirmRow = result.steps.last as ToolChoreographyRow;
      expect(confirmRow.isActive, isTrue);
      expect(confirmRow.topLine, QiaoyueLineTone.accent);
      expect(confirmRow.bottomLine, QiaoyueLineTone.none);
      expect(result.steps[4].bottomLine, QiaoyueLineTone.accent);

      // 钉住第 1 条（index = 1）后，foldCount 被限制为 min(2, 1) = 1。
      final pinned = compileTurnChoreography(
        message: message,
        isRunning: true,
        isError: false,
        showEndActions: false,
        windowSize: 4,
        pinIndex: 1,
        records: records,
      );
      expect(pinned.foldCount, 1);
      expect(pinned.steps[0].folded, isTrue);
      expect(pinned.steps[1].folded, isFalse);
    });

    test('无工具纯问答与纯思考轮次不启用针脚行，零「0 步」噪音', () {
      final message = ChatMessage(
        id: 'm-pure',
        conversationId: 'c1',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        createdAt: baseTime,
        parts: const [
          ReasoningPart(publicText: '思考一下回答方式。', durationMs: 2000),
          TextPart(text: '这是直接回答。'),
        ],
      );

      final result = compileTurnChoreography(
        message: message,
        isRunning: false,
        isError: false,
        showEndActions: true,
      );

      expect(result.hasProcess, isFalse);
      expect(result.hasStitchRow, isFalse);
      expect(result.standaloneThinking, hasLength(1));
      expect(result.finalAnswer, '这是直接回答。');
    });

    test('边界：MCP 工具与图片读取不归入只读聚类；无已完成工作的停止轮次保持直展', () {
      final records = <String, ToolCallRecord>{
        'mcp1': toolRecord(
          id: 'mcp1',
          toolName: 'read_file',
          source: const ToolSource(
            kind: ToolSourceKind.mcp,
            id: 'srv',
            originalName: 'read_file',
            definitionRevision: 'v1',
          ),
        ),
        'img1': toolRecord(
          id: 'img1',
          toolName: 'read_file',
          arguments: const {'path': 'screen.png'},
        ),
        'txt1': toolRecord(
          id: 'txt1',
          toolName: 'read_file',
          arguments: const {'path': 'notes.txt'},
        ),
      };
      expect(
        isClusterableInspectTool('read_file', record: records['mcp1']),
        isFalse,
      );
      expect(
        isClusterableInspectTool('read_file', record: records['img1']),
        isFalse,
      );
      expect(
        isClusterableInspectTool('read_file', record: records['txt1']),
        isTrue,
      );

      // 仅含取消确认且无终答的单步保持展开，便于用户直接看到「已取消」。
      final stoppedMsg = ChatMessage(
        id: 'm-stopped',
        conversationId: 'c1',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        createdAt: baseTime,
        parts: const [ToolCallPart(toolCallId: 'c-cancel')],
      );
      final stopped = compileTurnChoreography(
        message: stoppedMsg,
        isRunning: false,
        isError: false,
        isStopped: true,
        showEndActions: true,
        records: {
          'c-cancel': toolRecord(
            id: 'c-cancel',
            toolName: 'shell',
            status: ToolCallStatus.cancelled,
            arguments: const {'command': 'rm -rf tmp'},
          ),
        },
      );
      expect(stopped.steps.single.folded, isFalse);
      expect(stopped.hasStitchRow, isFalse);

      // 时长与时钟格式化边界。
      expect(
        formatChoreographyDuration(const Duration(milliseconds: 200)),
        '1 秒',
      );
      expect(formatChoreographyDuration(const Duration(seconds: 42)), '42 秒');
      expect(formatChoreographyDuration(const Duration(seconds: 60)), '1 分');
      expect(
        formatChoreographyDuration(const Duration(seconds: 72)),
        '1 分 12 秒',
      );
      expect(formatTurnClock(Duration.zero), '0:00');
      expect(formatTurnClock(const Duration(seconds: 18)), '0:18');
      expect(formatTurnClock(const Duration(seconds: 64)), '1:04');
    });
  });

  group('ToolCallRepository.watchByIds 批量订阅与终态缓存', () {
    test('空列表直接返回空映射，批量订阅实时推送更新且终态命中缓存', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = ToolCallRepository(db);

      expect(await repo.watchByIds(const []).first, isEmpty);

      // 建立满足外键约束的最小会话、运行与助手消息记录。
      await db
          .into(db.conversations)
          .insert(
            ConversationsCompanion.insert(
              id: 'c1',
              title: '测试会话',
              createdAt: baseTime,
              updatedAt: baseTime,
            ),
          );
      await db
          .into(db.messages)
          .insert(
            MessagesCompanion.insert(
              id: 'msg-1',
              conversationId: 'c1',
              role: ChatRole.assistant,
              status: MessageStatus.completed,
              partsJson: const Value('[]'),
              createdAt: baseTime,
            ),
          );
      await db
          .into(db.agentRuns)
          .insert(
            AgentRunsCompanion.insert(
              id: 'run-1',
              conversationId: 'c1',
              inputMessageId: 'msg-1',
              configurationJson: '{}',
              status: RunStatus.running,
              maxTurns: 8,
              createdAt: baseTime,
            ),
          );
      for (final resId in const ['res-1', 'res-2']) {
        await db
            .into(db.messages)
            .insert(
              MessagesCompanion.insert(
                id: resId,
                conversationId: 'c1',
                role: ChatRole.tool,
                status: MessageStatus.completed,
                partsJson: const Value('[]'),
                createdAt: baseTime,
              ),
            );
      }

      final first = toolRecord(
        id: 'batch-1',
        toolName: 'read_file',
        status: ToolCallStatus.executing,
        arguments: const {'path': 'a.dart'},
      );
      final second = toolRecord(
        id: 'batch-2',
        toolName: 'read_file',
        status: ToolCallStatus.succeeded,
        arguments: const {'path': 'b.dart'},
        result: 'ok',
        resultMessageId: 'res-2',
      );
      await repo.create(first);
      await repo.create(second);

      final snapshots = <Map<String, ToolCallRecord>>[];
      final sub = repo
          .watchByIds(const ['batch-1', 'batch-2'])
          .listen(snapshots.add);
      addTearDown(sub.cancel);

      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(snapshots, isNotEmpty);
      expect(snapshots.last.keys, containsAll(['batch-1', 'batch-2']));
      expect(snapshots.last['batch-1']!.status, ToolCallStatus.executing);

      await repo.markSucceeded('batch-1', result: 'done');
      await (db.update(db.toolCalls)..where((t) => t.id.equals('batch-1')))
          .write(const ToolCallsCompanion(resultMessageId: Value('res-1')));
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(snapshots.last['batch-1']!.status, ToolCallStatus.succeeded);

      // 终态已写入 LRU 缓存，可同步读取且 watchByIds 立即返回。
      final cached = ToolCallRepository.peekManyCached(repo, const [
        'batch-1',
        'batch-2',
      ]);
      expect(cached.keys, containsAll(['batch-1', 'batch-2']));
      final instant = await repo.watchByIds(const ['batch-1', 'batch-2']).first;
      expect(instant['batch-1']!.status, ToolCallStatus.succeeded);
    });
  });

  group('巧月消息编排 UI、交互与无障碍适配', () {
    Widget wrapApp(
      Widget child, {
      bool dark = false,
      bool reduced = true,
      double scale = 1.0,
    }) {
      return MaterialApp(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        builder: (context, inner) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: reduced,
            textScaler: TextScaler.linear(scale),
          ),
          child: inner!,
        ),
        home: Scaffold(body: ListView(children: [child])),
      );
    }

    testWidgets('针脚行展开/收起过程且不展示独立修改文件列表，展开后可查看工具 Diff', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final records = <String, ToolCallRecord>{
        'r1': toolRecord(
          id: 'r1',
          toolName: 'read_file',
          arguments: const {'path': 'main.py'},
          result: 'print(1)\nprint(2)',
        ),
        'r2': toolRecord(
          id: 'r2',
          toolName: 'list_files',
          arguments: const {'path': 'src/'},
          result: 'a.py\nb.py',
        ),
        'e1': toolRecord(
          id: 'e1',
          toolName: 'edit_file',
          arguments: const {
            'path': 'src/scheduler.py',
            'edits': [
              {'oldText': 'tz = UTC\n', 'newText': 'tz = CST\n'},
            ],
          },
          result: 'ok',
        ),
        'e2': toolRecord(
          id: 'e2',
          toolName: 'write_file',
          arguments: const {
            'path': 'config.yaml',
            'content': 'push_time: "07:30"\ntimezone: Asia/Shanghai\n',
          },
          result: 'ok',
        ),
      };

      final message = ChatMessage(
        id: 'm-ui-1',
        conversationId: 'c1',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        modelLabel: '相月',
        createdAt: baseTime,
        parts: const [
          ReasoningPart(publicText: '先读代码再修改。', durationMs: 2000),
          TextPart(text: '先检查代码目录。'),
          ToolCallPart(toolCallId: 'r1'),
          ToolCallPart(toolCallId: 'r2'),
          ToolCallPart(toolCallId: 'e1'),
          ToolCallPart(toolCallId: 'e2'),
          TextPart(text: '改动已经完成，时区已修正。'),
        ],
      );

      await tester.pumpWidget(
        wrapApp(
          MessageBubble(
            message: message,
            toolRecordsOverride: records,
            runTimingOverride: TurnRunTiming(
              createdAt: baseTime,
              finishedAt: baseTime.add(const Duration(seconds: 26)),
              status: RunStatus.completed,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 终态默认折叠：可见针脚行与最终回答，不展示独立修改文件列表；详细工具行尚未挂载。
      expect(find.byType(TurnStitchRow), findsOneWidget);
      expect(find.text('工作了 26 秒'), findsOneWidget);
      expect(find.textContaining('改 2 个文件'), findsOneWidget);
      expect(find.byKey(const ValueKey('turn-outcome-header')), findsNothing);
      expect(find.text('改动 2 个文件'), findsNothing);
      expect(
        find.byKey(const ValueKey('outcome-chip-src/scheduler.py')),
        findsNothing,
      );
      expect(find.text('scheduler.py'), findsNothing);
      expect(find.text('config.yaml'), findsNothing);
      expect(find.text('改动已经完成，时区已修正。', findRichText: true), findsOneWidget);
      expect(find.byType(InspectClusterRow), findsNothing);
      expect(find.byKey(const ValueKey('turn-collapse-process')), findsNothing);

      // 点击针脚行展开完整过程，显示查阅聚类、工具卡片与底部「收起过程」按钮。
      await tester.tap(find.byKey(const ValueKey('turn-stitch-toggle')));
      await tester.pumpAndSettle();
      expect(find.byType(InspectClusterRow), findsOneWidget);
      expect(find.text('查阅'), findsOneWidget);
      expect(find.text('2 项'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('turn-collapse-process')),
        findsOneWidget,
      );

      // 展开历史编辑工具卡片可查看完整 Diff 明细。
      final editToggle = find.byKey(const ValueKey('tool-toggle-e1'));
      await tester.ensureVisible(editToggle);
      await tester.tap(editToggle);
      await tester.pumpAndSettle();
      expect(find.byType(ToolDiffView), findsOneWidget);
      expect(find.textContaining('tz = CST'), findsOneWidget);

      // 展开查阅聚类明细。
      final clusterToggle = find.byKey(
        const ValueKey('cluster-toggle-cluster-r1'),
      );
      await tester.ensureVisible(clusterToggle);
      await tester.tap(clusterToggle);
      await tester.pumpAndSettle();
      expect(find.text('读取 main.py'), findsOneWidget);
      expect(find.text('列出 src/'), findsOneWidget);

      // 点击底部「收起过程」重新折叠全部段落。
      final collapseBtn = find.byKey(const ValueKey('turn-collapse-process'));
      await tester.ensureVisible(collapseBtn);
      await tester.tap(collapseBtn);
      await tester.pumpAndSettle();
      expect(find.byType(InspectClusterRow), findsNothing);
      expect(find.byKey(const ValueKey('turn-collapse-process')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('边界：运行中编辑步骤已收进针脚且深色主题下同样不渲染修改文件列表', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final records = <String, ToolCallRecord>{
        'e1': toolRecord(
          id: 'e1',
          toolName: 'edit_file',
          arguments: const {
            'path': 'lib/app.dart',
            'edits': [
              {'oldText': 'a = 1\n', 'newText': 'a = 2\n'},
            ],
          },
          result: 'ok',
        ),
        's1': toolRecord(
          id: 's1',
          toolName: 'shell',
          arguments: const {'command': 'flutter test'},
          result: '{"stdout":"ok","stderr":"","exitCode":0}',
        ),
        's2': toolRecord(
          id: 's2',
          toolName: 'shell',
          status: ToolCallStatus.executing,
          arguments: const {'command': 'flutter analyze'},
        ),
      };

      final message = ChatMessage(
        id: 'm-ui-running-edit',
        conversationId: 'c1',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        modelLabel: '相月',
        createdAt: baseTime,
        parts: const [
          ReasoningPart(publicText: '第一步修改文件。', durationMs: 1000),
          ToolCallPart(toolCallId: 'e1'),
          ReasoningPart(publicText: '第二步运行测试。', durationMs: 1000),
          ToolCallPart(toolCallId: 's1'),
          ReasoningPart(publicText: '第三步静态分析。', durationMs: 1000),
          ToolCallPart(toolCallId: 's2'),
        ],
      );

      await tester.pumpWidget(
        wrapApp(
          MessageBubble(
            message: message,
            isRunning: true,
            windowSize: 4,
            toolRecordsOverride: records,
            runTimingOverride: TurnRunTiming(
              createdAt: baseTime,
              status: RunStatus.running,
            ),
          ),
          dark: true,
        ),
      );
      await tester.pump();

      expect(find.byType(TurnStitchRow), findsOneWidget);
      expect(find.byKey(const ValueKey('turn-outcome-header')), findsNothing);
      expect(find.textContaining('已改动 1 个文件'), findsNothing);
      expect(
        find.byKey(const ValueKey('outcome-chip-lib/app.dart')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('命令确认胶囊不限时仅展示「等你确认」，定时工具展示剩余秒数', (tester) async {
      final now = DateTime.now();
      final shellRecord = toolRecord(
        id: 'cmd-1',
        toolName: 'shell',
        status: ToolCallStatus.awaitingConfirmation,
        arguments: const {'command': 'pytest -q'},
      );
      final rootRecord = toolRecord(
        id: 'root-1',
        toolName: 'root_device',
        status: ToolCallStatus.awaitingConfirmation,
        arguments: const {'command': 'id'},
      );
      final timedWrite = toolRecord(
        id: 'write-1',
        toolName: 'write_file',
        status: ToolCallStatus.awaitingConfirmation,
        arguments: const {'path': 'a.txt', 'content': 'hello'},
        confirmationExpiresAt: now.add(const Duration(seconds: 42)),
      );

      await tester.pumpWidget(
        wrapApp(
          Column(
            children: [
              ToolCard(record: shellRecord),
              ToolCard(record: rootRecord),
              ToolCard(record: timedWrite),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('tool-status-cmd-1')))
            .data,
        '等你确认',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('tool-status-root-1')))
            .data,
        '等你确认',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('tool-status-write-1')))
            .data,
        startsWith('等你确认 · '),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('流式三行思考窗与查阅运行态在浅色、深色、2.0x 大字与减少动画下零溢出', (tester) async {
      final streamingMsg = ChatMessage(
        id: 'm-live',
        conversationId: 'c1',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        modelLabel: '相月',
        createdAt: DateTime.now(),
        parts: const [
          ReasoningPart(
            publicText: '第一行推理内容用于检查三行滚动视窗。\n第二行继续排查时区与调度器。\n第三行确认是否需要改配置。\n第四行推演结论准备写入。',
          ),
          ToolCallPart(toolCallId: 'r1'),
          ToolCallPart(toolCallId: 'r2'),
        ],
      );
      final liveRecords = <String, ToolCallRecord>{
        'r1': toolRecord(
          id: 'r1',
          toolName: 'read_file',
          arguments: const {'path': 'src/scheduler.py'},
          result: 'line1',
        ),
        'r2': toolRecord(
          id: 'r2',
          toolName: 'grep',
          status: ToolCallStatus.executing,
          arguments: const {'pattern': 'timezone'},
        ),
      };

      for (final dark in [false, true]) {
        for (final scale in [1.0, 2.0]) {
          tester.view.physicalSize = const Size(320, 760);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(
            wrapApp(
              MessageBubble(
                message: streamingMsg,
                isRunning: true,
                toolRecordsOverride: liveRecords,
                streamingToolsOverride: {
                  'r2': StreamingToolCall(
                    id: 'r2',
                    partId: 'p2',
                    toolName: 'grep',
                    target: 'timezone',
                    startedAt: DateTime.now(),
                  ),
                },
              ),
              dark: dark,
              reduced: true,
              scale: scale,
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byType(TurnHeaderRow), findsOneWidget);
          expect(find.byType(InspectClusterRow), findsOneWidget);
          expect(find.text('查阅中'), findsOneWidget);
          expect(find.text('搜索「timezone」'), findsOneWidget);
          expect(find.text('2 / 2'), findsOneWidget);
          expect(tester.hasRunningAnimations, isFalse);
          expect(tester.takeException(), isNull);
        }
      }
    });

    testWidgets('LiveThinkingWindow 与 StreamingFadeText 响应流式增量且安全释放', (
      tester,
    ) async {
      final text = ValueNotifier('正在分析');
      addTearDown(text.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ValueListenableBuilder<String>(
              valueListenable: text,
              builder: (_, value, _) => Column(
                children: [
                  StreamingFadeText(
                    text: value,
                    style: const TextStyle(fontSize: 14),
                    streaming: true,
                  ),
                  LiveThinkingWindow(
                    text: List.generate(12, (i) => '$value 第 $i 行').join('\n'),
                    streaming: true,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 120));
      text.value = '正在分析调度器日志与时区配置';
      await tester.pump(const Duration(milliseconds: 180));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('正在分析调度器日志与时区配置', findRichText: true), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });

    testWidgets('开启动画下短正文与工具轮生成结束后，所有左侧丝线轨道保持零偏移且不复用光标状态', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      const expectedRowWidth = 390.0 - AppSpacing.page;

      void expectAllThreadRailsAligned(WidgetTester tester) {
        final rows = find.byType(QiaoyueThreadRow);
        expect(rows, findsWidgets);
        for (final row in rows.evaluate()) {
          final paintFinder = find.descendant(
            of: find.byWidget(row.widget),
            matching: find.byType(CustomPaint),
          );
          final paintBox = tester.renderObject<RenderBox>(paintFinder.first);
          final topLeft = paintBox.localToGlobal(Offset.zero);
          expect(topLeft.dx, closeTo(0.0, 0.01));
          expect(paintBox.size.width, closeTo(expectedRowWidth, 0.01));
        }
      }

      // 1. 纯问答短正文（如「收到」）在浅色/深色主题下从流式生成过渡到结束态。
      for (final dark in [false, true]) {
        final streamingMsg = ChatMessage(
          id: 'm-short-${dark ? 'dark' : 'light'}',
          conversationId: 'c1',
          role: ChatRole.assistant,
          status: MessageStatus.streaming,
          modelLabel: 'deepseek-flash',
          createdAt: baseTime,
          parts: const [TextPart(text: '收到')],
        );
        final completedMsg = ChatMessage(
          id: streamingMsg.id,
          conversationId: 'c1',
          role: ChatRole.assistant,
          status: MessageStatus.completed,
          modelLabel: 'deepseek-flash',
          createdAt: baseTime,
          parts: const [TextPart(text: '收到')],
        );

        await tester.pumpWidget(
          wrapApp(
            MessageBubble(
              message: streamingMsg,
              isRunning: true,
              onRegenerate: () async {},
            ),
            dark: dark,
            reduced: false,
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));

        final tailElement = tester.element(
          find.byKey(const ValueKey('pure-streaming-tail-row')),
        );
        expectAllThreadRailsAligned(tester);
        expect(
          tester.getTopLeft(find.text('收到', findRichText: true)).dx,
          closeTo(AppSpacing.turnRail, 0.5),
        );

        await tester.pumpWidget(
          wrapApp(
            MessageBubble(
              message: completedMsg,
              isRunning: false,
              onRegenerate: () async {},
            ),
            dark: dark,
            reduced: false,
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));

        final endActionsFinder = find.byKey(
          const ValueKey('pure-end-actions-row'),
        );
        expect(endActionsFinder, findsOneWidget);
        expect(identical(tester.element(endActionsFinder), tailElement), false);
        expectAllThreadRailsAligned(tester);
        expect(
          tester.getTopLeft(find.text('收到', findRichText: true)).dx,
          closeTo(AppSpacing.turnRail, 0.5),
        );
        expect(
          tester.getTopLeft(find.byKey(const ValueKey('copy-message'))).dx,
          closeTo(AppSpacing.turnEndStart, 0.5),
        );
      }

      // 2. 含工具过程轮次：流式终答与光标同帧切到完成态操作栏，不发生偏移或跨行复用。
      final records = <String, ToolCallRecord>{
        'r1': toolRecord(
          id: 'r1',
          toolName: 'read_file',
          arguments: const {'path': 'main.py'},
          result: 'ok',
        ),
      };
      const toolFinalAnswer = '结论：\n- 已检查完成';
      final toolStreamingMsg = ChatMessage(
        id: 'm-tool-short',
        conversationId: 'c1',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        modelLabel: '相月',
        createdAt: baseTime,
        parts: const [
          ToolCallPart(toolCallId: 'r1'),
          TextPart(text: toolFinalAnswer),
        ],
      );
      final toolCompletedMsg = ChatMessage(
        id: 'm-tool-short',
        conversationId: 'c1',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        modelLabel: '相月',
        createdAt: baseTime,
        parts: const [
          ToolCallPart(toolCallId: 'r1'),
          TextPart(text: toolFinalAnswer),
        ],
      );

      await tester.pumpWidget(
        wrapApp(
          MessageBubble(
            message: toolStreamingMsg,
            isRunning: true,
            toolRecordsOverride: records,
          ),
          reduced: false,
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      final toolTailElement = tester.element(
        find.byKey(const ValueKey('turn-streaming-tail-row')),
      );
      expectAllThreadRailsAligned(tester);

      await tester.pumpWidget(
        wrapApp(
          MessageBubble(
            message: toolCompletedMsg,
            isRunning: false,
            toolRecordsOverride: records,
          ),
          reduced: false,
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      final toolEndElement = tester.element(
        find.byKey(const ValueKey('turn-end-actions-row')),
      );
      expect(identical(toolEndElement, toolTailElement), isFalse);
      expectAllThreadRailsAligned(tester);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('copy-message'))).dx,
        closeTo(AppSpacing.turnEndStart, 0.5),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('边界：流式中断转错误卡与松约束下窄子项入场动画均保持左侧丝线对齐', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      // 1. 流式中断 -> 错误卡 + 结尾操作栏，各自独立 Key 且丝线紧贴左缘。
      final streamingMsg = ChatMessage(
        id: 'm-fail-transition',
        conversationId: 'c1',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        modelLabel: '相月',
        createdAt: baseTime,
        parts: const [TextPart(text: '一半')],
      );
      final failedMsg = ChatMessage(
        id: 'm-fail-transition',
        conversationId: 'c1',
        role: ChatRole.assistant,
        status: MessageStatus.failed,
        modelLabel: '相月',
        createdAt: baseTime,
        parts: const [TextPart(text: '一半')],
      );

      await tester.pumpWidget(
        wrapApp(
          MessageBubble(
            message: streamingMsg,
            isRunning: true,
            onRegenerate: () async {},
          ),
          reduced: false,
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      final tailElement = tester.element(
        find.byKey(const ValueKey('pure-streaming-tail-row')),
      );

      await tester.pumpWidget(
        wrapApp(
          MessageBubble(
            message: failedMsg,
            isRunning: false,
            onRegenerate: () async {},
          ),
          reduced: false,
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));

      final errorElement = tester.element(
        find.byKey(const ValueKey('pure-error-row')),
      );
      final endElement = tester.element(
        find.byKey(const ValueKey('pure-end-actions-row')),
      );
      expect(identical(errorElement, tailElement), isFalse);
      expect(identical(endElement, tailElement), isFalse);
      for (final row in find.byType(QiaoyueThreadRow).evaluate()) {
        final paintFinder = find.descendant(
          of: find.byWidget(row.widget),
          matching: find.byType(CustomPaint),
        );
        final paintBox = tester.renderObject<RenderBox>(paintFinder.first);
        expect(paintBox.localToGlobal(Offset.zero).dx, closeTo(0.0, 0.01));
        expect(paintBox.size.width, closeTo(390.0 - AppSpacing.page, 0.01));
      }

      // 2. 松约束容器（Scaffold.body）中的窄子项在入场中段与结束帧都不发生居中偏移。
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: QiaoyueThreadRow(
              topLine: QiaoyueLineTone.thread,
              bottomLine: QiaoyueLineTone.thread,
              knot: QiaoyueKnotKind.endDone,
              animateEntrance: true,
              child: SizedBox(width: 40, height: 24),
            ),
          ),
        ),
      );

      for (final step in const [
        Duration(milliseconds: 120),
        Duration(milliseconds: 450),
      ]) {
        await tester.pump(step);
        final paintFinder = find.descendant(
          of: find.byType(QiaoyueThreadRow),
          matching: find.byType(CustomPaint),
        );
        final paintBox = tester.renderObject<RenderBox>(paintFinder.first);
        expect(paintBox.localToGlobal(Offset.zero).dx, closeTo(0.0, 0.01));
        expect(paintBox.size.width, closeTo(390.0, 0.01));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('查阅子项点击直出展开详情底板且支持同组横向切换，不再出现二次折叠', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final records = <String, ToolCallRecord>{
        'r1': toolRecord(
          id: 'r1',
          toolName: 'read_file',
          arguments: const {'path': 'lib/main.dart'},
          result: 'void main() {\n  runApp(const PhaseApp());\n}\n',
        ),
        'r2': toolRecord(
          id: 'r2',
          toolName: 'list_files',
          arguments: const {'path': 'lib/features'},
          result: 'chat/\nsettings/\napp.dart\n',
        ),
        'r3': toolRecord(
          id: 'r3',
          toolName: 'grep',
          arguments: const {'pattern': 'PhaseApp', 'path': 'lib'},
          result: 'lib/main.dart:2:  runApp(const PhaseApp());\n',
        ),
      };

      final message = ChatMessage(
        id: 'm-cluster-sheet',
        conversationId: 'c1',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        modelLabel: '相月',
        createdAt: baseTime,
        parts: const [
          ToolCallPart(toolCallId: 'r1'),
          ToolCallPart(toolCallId: 'r2'),
          ToolCallPart(toolCallId: 'r3'),
          TextPart(text: '已查阅完毕。'),
        ],
      );

      await tester.pumpWidget(
        wrapApp(MessageBubble(message: message, toolRecordsOverride: records)),
      );
      await tester.pumpAndSettle();

      // 展开历史过程与查阅明细。
      await tester.tap(find.byKey(const ValueKey('turn-stitch-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('cluster-toggle-cluster-r1')));
      await tester.pumpAndSettle();

      // 子项保持 ≥ 36dp 触控高度。
      final firstItem = find.byKey(const ValueKey('cluster-item-r1'));
      expect(firstItem, findsOneWidget);
      expect(tester.getSize(firstItem).height, greaterThanOrEqualTo(36));

      // 点击第 1 项：直接弹出规范详情底板并呈现展开后的代码内容，不再嵌套可折叠工具头。
      await tester.tap(firstItem);
      await tester.pumpAndSettle();

      final sheet = find.byKey(const ValueKey('inspect-cluster-detail-sheet'));
      expect(sheet, findsOneWidget);
      expect(
        find.descendant(
          of: sheet,
          matching: find.byKey(const ValueKey('tool-toggle-r1')),
        ),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('tool-card-body-r1')), findsOneWidget);
      expect(find.text('读取文件'), findsOneWidget);
      expect(find.text('01 / 03'), findsOneWidget);
      expect(
        find.textContaining('runApp(const PhaseApp());', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('inspect-sheet-switcher')),
        findsOneWidget,
      );

      // 在底板内直接切换到第 2 项（list_files），无需关闭底板。
      await tester.tap(find.byKey(const ValueKey('inspect-sheet-chip-r2')));
      await tester.pumpAndSettle();
      expect(find.text('列出文件'), findsOneWidget);
      expect(find.text('02 / 03'), findsOneWidget);
      expect(find.byKey(const ValueKey('tool-card-body-r2')), findsOneWidget);
      expect(find.text('app.dart'), findsOneWidget);

      // 再切换到第 3 项（grep）：先将横向切换片滚入视野再点击。
      final chipR3 = find.byKey(const ValueKey('inspect-sheet-chip-r3'));
      await tester.ensureVisible(chipR3);
      await tester.pumpAndSettle();
      await tester.tap(chipR3);
      await tester.pumpAndSettle();
      expect(find.text('搜索文件内容'), findsOneWidget);
      expect(find.text('03 / 03'), findsOneWidget);
      expect(find.byKey(const ValueKey('tool-card-body-r3')), findsOneWidget);
      expect(find.text('PhaseApp'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('边界：查阅列表与详情底板在窄屏 2.0x 大字号、浅深主题、缺记录项与脱敏查询下零溢出', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final memoryRecord = toolRecord(
        id: 'm1',
        toolName: 'read_memory',
        arguments: const {
          'query': '检查 https://api.example.com/v1?api_key=secret_xyz_123',
        },
        result: '{"items":[{"scope":"global","content":"保留偏好"}]}',
      );
      final row = ClusterChoreographyRow(
        index: 0,
        sectionIndex: 0,
        stableId: 'cluster-edge',
        isActive: false,
        folded: false,
        stitches: const [StitchKind.read, StitchKind.read],
        items: [
          InspectClusterItem(
            toolCallId: 'pending-only',
            toolName: 'read_file',
            kind: InspectKind.read,
            label:
                '读取 lib/very/deep/nested/directory/super_long_module_name.dart',
            shortTarget: 'super_long_module_name.dart',
            isRunning: false,
            metric: '12,345 行',
          ),
          InspectClusterItem(
            toolCallId: 'm1',
            toolName: 'read_memory',
            kind: InspectKind.memory,
            label: '检索记忆',
            shortTarget: '检查 https://api.example.com/v1?api_key=secret_xyz_123',
            isRunning: false,
            metric: '1,024 条',
            record: memoryRecord,
          ),
        ],
        summary: '读 1 个文件 · 检索记忆',
        activeCount: 2,
      );

      for (final dark in [false, true]) {
        await tester.pumpWidget(
          wrapApp(
            InspectClusterRow(
              key: ValueKey('cluster-edge-$dark'),
              row: row,
              attachments: const {},
              animateEntrance: false,
            ),
            dark: dark,
            scale: 2.0,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('cluster-toggle-cluster-edge')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 无 record 的子项点击不弹底板。
        await tester.tap(
          find.byKey(const ValueKey('cluster-item-pending-only')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('inspect-cluster-detail-sheet')),
          findsNothing,
        );

        // 仅 1 项可查看时弹出底板：不显示多余切换条与计数，且凭据已脱敏。
        await tester.tap(find.byKey(const ValueKey('cluster-item-m1')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('inspect-cluster-detail-sheet')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('inspect-sheet-switcher')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('inspect-sheet-counter')),
          findsNothing,
        );
        expect(find.textContaining('secret_xyz_123'), findsNothing);
        expect(find.textContaining('api_key'), findsNothing);
        expect(tester.takeException(), isNull);

        Navigator.of(
          tester.element(
            find.byKey(const ValueKey('inspect-cluster-detail-sheet')),
          ),
        ).pop();
        await tester.pumpAndSettle();
      }
    });
  });
}
