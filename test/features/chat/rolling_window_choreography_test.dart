import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_motion.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/features/chat/chat_transcript.dart';
import 'package:phase/features/chat/choreography_primitives.dart';
import 'package:phase/features/chat/message_bubble.dart';
import 'package:phase/features/chat/qiaoyue_thread_rail.dart';
import 'package:phase/features/chat/thinking_panel.dart';
import 'package:phase/features/chat/turn_bead_flight.dart';
import 'package:phase/features/chat/turn_choreography.dart';
import 'package:phase/features/chat/turn_section_widgets.dart';
import 'package:phase/features/chat/turn_stitch_row.dart';
import 'package:phase/features/execution/application_names.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_media_generation_panel.dart';
import 'package:phase/features/tools/tool_screenshot_preview.dart';
import 'package:phase/features/web_search/native_web_search_card.dart';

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
  final baseTime = DateTime(2026, 12, 7, 18, 0);

  ToolCallRecord makeRecord({
    required String id,
    required String toolName,
    ToolCallStatus status = ToolCallStatus.succeeded,
    Map<String, dynamic> arguments = const {},
    String? result,
    DateTime? startedAt,
    DateTime? finishedAt,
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
      runId: 'run-rw',
      assistantMessageId: 'a-rw',
      toolName: toolName,
      arguments: arguments,
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.allow,
      status: status,
      result: result,
      createdAt: start,
      startedAt: start,
      finishedAt: end,
    );
  }

  /// 构造包含 N 条交替思考与 shell 工具的过程消息（每条各占窗口 1 项）。
  ({ChatMessage message, Map<String, ToolCallRecord> records})
  buildStepSequence({
    required int stepCount,
    bool streaming = true,
    bool lastActive = false,
    String? finalAnswer,
    String messageId = 'a-rw',
  }) {
    final parts = <MessagePart>[];
    final records = <String, ToolCallRecord>{};
    for (var i = 0; i < stepCount; i++) {
      final isLast = i == stepCount - 1;
      if (i.isEven) {
        parts.add(
          ReasoningPart(
            publicText: '### 思考小节 $i\n正在分析第 $i 步执行链路与并发锁时序，确认边界条件与状态流转。',
            durationMs: (isLast && lastActive) ? null : 2000,
            startedAt: baseTime.add(Duration(seconds: i * 2)),
          ),
        );
      } else {
        final tcId = 'tc-$i';
        parts.add(ToolCallPart(toolCallId: tcId));
        final outLines = List.generate(
          10,
          (l) => 'step $i output line $l: ok',
        ).join('\n');
        records[tcId] = makeRecord(
          id: tcId,
          toolName: 'shell',
          status: (isLast && lastActive)
              ? ToolCallStatus.executing
              : ToolCallStatus.succeeded,
          arguments: {
            'command': 'flutter test test/step_$i.dart',
            'description': '运行第 $i 步测试',
          },
          result:
              '{"stdout":"${outLines.replaceAll('\n', '\\n')}","stderr":"","exitCode":0}',
        );
      }
    }
    if (finalAnswer != null) {
      parts.add(TextPart(text: finalAnswer));
    }
    return (
      message: ChatMessage(
        id: messageId,
        conversationId: 'c-rw',
        role: ChatRole.assistant,
        status: streaming ? MessageStatus.streaming : MessageStatus.completed,
        modelLabel: '相月',
        parts: parts,
        createdAt: baseTime,
      ),
      records: records,
    );
  }

  group('滚动窗口编排规则（Spec §1-§7）', () {
    test('窗口容量 W = 3..6 精确折叠、终答流出期不提前折叠、完成后全部收起', () {
      for (final w in const [3, 4, 5, 6]) {
        // <= W 条时不折叠、无针脚行。
        final within = buildStepSequence(stepCount: w, streaming: true);
        final rWithin = compileTurnChoreography(
          message: within.message,
          isRunning: true,
          isError: false,
          showEndActions: false,
          windowSize: w,
          records: within.records,
        );
        expect(rWithin.foldCount, 0, reason: 'W=$w 时 $w 条不应折叠');
        expect(rWithin.hasStitchRow, isFalse);

        // W + 2 条时仅折叠最早 2 条。
        final overflow = buildStepSequence(
          stepCount: w + 2,
          streaming: true,
          finalAnswer: '正在流式写出最终结论第一段……',
        );
        final rStreamingAnswer = compileTurnChoreography(
          message: overflow.message,
          isRunning: true,
          isError: false,
          showEndActions: false,
          windowSize: w,
          records: overflow.records,
        );
        expect(rStreamingAnswer.foldCount, 2, reason: '终答流式期间窗口内 W 条应保留在原位');
        expect(rStreamingAnswer.hasFinalAnswer, isTrue);
        expect(rStreamingAnswer.finalAnswerStreaming, isTrue);
        expect(rStreamingAnswer.showLiveCursor, isTrue);

        // 回复完成后全部收进针脚行。
        final done = buildStepSequence(
          stepCount: w + 2,
          streaming: false,
          finalAnswer: '已修复并验证完成。',
        );
        final rDone = compileTurnChoreography(
          message: done.message,
          isRunning: false,
          isError: false,
          showEndActions: true,
          windowSize: w,
          records: done.records,
        );
        expect(rDone.foldCount, w + 2);
        expect(rDone.showLiveCursor, isFalse);
      }
    });

    test('活跃中步骤永远不被挤出窗口，且多钉住取最小序号为屏障', () {
      final seq = buildStepSequence(stepCount: 8, streaming: true);
      // 令 index = 1 的 shell 仍处于运行中（模拟并行工具先发后完）。
      final modifiedRecords = Map<String, ToolCallRecord>.of(seq.records);
      modifiedRecords['tc-1'] = makeRecord(
        id: 'tc-1',
        toolName: 'shell',
        status: ToolCallStatus.executing,
        arguments: const {'command': 'long-task'},
      );
      final res = compileTurnChoreography(
        message: seq.message,
        isRunning: true,
        isError: false,
        showEndActions: false,
        windowSize: 4,
        records: modifiedRecords,
      );
      expect(res.foldCount, 1);
      expect(res.steps[0].folded, isTrue);
      expect(res.steps[1].folded, isFalse);

      // 钉住 index = 2，即使后续到了 8 条也只折到 2。
      final pinnedRes = compileTurnChoreography(
        message: seq.message,
        isRunning: true,
        isError: false,
        showEndActions: false,
        windowSize: 4,
        pinIndex: 2,
        records: seq.records,
      );
      expect(pinnedRes.foldCount, 2);
    });

    test('默认 5 条滚动窗口：最新 4 条展开、最旧第 5 条收起，超出 5 条再收进针脚；活跃或钉住不收起', () {
      expect(kDefaultChoreographyWindowSize, 5);
      expect(kDefaultChoreographyExpandedWindowCount, 4);

      // 4 条以内：全部展开，无针脚行。
      final seq4 = buildStepSequence(stepCount: 4, streaming: true);
      final r4 = compileTurnChoreography(
        message: seq4.message,
        isRunning: true,
        isError: false,
        showEndActions: false,
        records: seq4.records,
      );
      expect(r4.foldCount, 0);
      expect(r4.hasStitchRow, isFalse);
      expect(r4.steps.every((s) => !s.folded && !s.windowCollapsed), isTrue);

      // 恰好 5 条：仍不进针脚，但最旧第 0 条先收起为单行，最新 4 条（1..4）保持展开。
      final seq5 = buildStepSequence(stepCount: 5, streaming: true);
      final r5 = compileTurnChoreography(
        message: seq5.message,
        isRunning: true,
        isError: false,
        showEndActions: false,
        records: seq5.records,
      );
      expect(r5.foldCount, 0);
      expect(r5.hasStitchRow, isFalse);
      expect(r5.steps[0].folded, isFalse);
      expect(r5.steps[0].windowCollapsed, isTrue);
      for (var i = 1; i < 5; i++) {
        expect(r5.steps[i].folded, isFalse);
        expect(r5.steps[i].windowCollapsed, isFalse);
      }

      // 第 6 条进入：第 0 条收进针脚，第 1 条变为窗口最旧单行收起，第 2..5 条保持展开。
      final seq6 = buildStepSequence(stepCount: 6, streaming: true);
      final r6 = compileTurnChoreography(
        message: seq6.message,
        isRunning: true,
        isError: false,
        showEndActions: false,
        records: seq6.records,
      );
      expect(r6.foldCount, 1);
      expect(r6.hasStitchRow, isTrue);
      expect(r6.steps[0].folded, isTrue);
      expect(r6.steps[0].windowCollapsed, isFalse);
      expect(r6.steps[1].folded, isFalse);
      expect(r6.steps[1].windowCollapsed, isTrue);
      for (var i = 2; i < 6; i++) {
        expect(r6.steps[i].folded, isFalse);
        expect(r6.steps[i].windowCollapsed, isFalse);
      }

      // 异常/边界 1：钉住最旧收起位（index = 1）后，该条与后续步骤均取消收起且暂停入针脚。
      final r6Pinned = compileTurnChoreography(
        message: seq6.message,
        isRunning: true,
        isError: false,
        showEndActions: false,
        pinIndex: 1,
        records: seq6.records,
      );
      expect(r6Pinned.foldCount, 1);
      expect(r6Pinned.steps[1].windowCollapsed, isFalse);
      expect(
        r6Pinned.steps.skip(1).every((s) => !s.folded && !s.windowCollapsed),
        isTrue,
      );

      // 异常/边界 2：位于最旧收起位的步骤若仍在执行中（或待确认），绝不收起。
      final seq5ActiveHead = buildStepSequence(stepCount: 6, streaming: true);
      final activeRecords = Map<String, ToolCallRecord>.of(
        seq5ActiveHead.records,
      );
      activeRecords['tc-1'] = makeRecord(
        id: 'tc-1',
        toolName: 'shell',
        status: ToolCallStatus.executing,
        arguments: const {'command': 'long-running'},
      );
      final rActive = compileTurnChoreography(
        message: seq5ActiveHead.message,
        isRunning: true,
        isError: false,
        showEndActions: false,
        records: activeRecords,
      );
      expect(rActive.foldCount, 1);
      expect(rActive.steps[1].folded, isFalse);
      expect(rActive.steps[1].windowCollapsed, isFalse);
    });
  });

  group('状态切换零高度跳动与工具卡片三态', () {
    testWidgets('思考、查阅、Shell 与 Edit 在进行中 → 完成瞬间高度变化严格为 0dp', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      Widget wrap(Widget child) => MaterialApp(
        theme: AppTheme.light(),
        builder: (context, inner) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: inner!,
        ),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 370, child: child),
          ),
        ),
      );

      // 1) 思考行：live -> done 零跳高。
      final longThinking =
          '### 梳理登录态链路\n'
          '用户反馈偶发被踢回登录页，先检查 token 存储与刷新调用点，确认并发 401 时是否互相覆盖，再决定加单飞锁与原子写入。';
      await tester.pumpWidget(
        wrap(
          ProcessThinkingRow(
            row: ThinkingChoreographyRow(
              index: 0,
              sectionIndex: 0,
              stableId: 'think-z-0',
              isActive: true,
              folded: false,
              stitches: const [StitchKind.think],
              reasoning: longThinking,
              heading: '梳理登录态链路',
              body: longThinking.split('\n').last,
              streaming: true,
              startedAt: baseTime,
              topLine: QiaoyueLineTone.accent,
              bottomLine: QiaoyueLineTone.none,
            ),
            inWindow: true,
            pinned: false,
            animateEntrance: false,
          ),
        ),
      );
      final thinkLiveHeight = tester
          .getSize(find.byType(ProcessThinkingRow))
          .height;

      await tester.pumpWidget(
        wrap(
          ProcessThinkingRow(
            row: ThinkingChoreographyRow(
              index: 0,
              sectionIndex: 0,
              stableId: 'think-z-0',
              isActive: false,
              folded: false,
              stitches: const [StitchKind.think],
              reasoning: longThinking,
              heading: '梳理登录态链路',
              body: longThinking.split('\n').last,
              streaming: false,
              duration: const Duration(seconds: 3),
              topLine: QiaoyueLineTone.thread,
              bottomLine: QiaoyueLineTone.thread,
            ),
            inWindow: true,
            pinned: false,
            animateEntrance: false,
          ),
        ),
      );
      final thinkDoneHeight = tester
          .getSize(find.byType(ProcessThinkingRow))
          .height;
      expect(thinkDoneHeight, closeTo(thinkLiveHeight, 0.5));

      // 2) 查阅聚合行：running -> done 零跳高。
      final itemsLive = [
        const InspectClusterItem(
          toolCallId: 'r1',
          toolName: 'read_file',
          kind: InspectKind.read,
          label: '读取 auth_service.dart',
          shortTarget: 'auth_service.dart',
          isRunning: false,
        ),
        const InspectClusterItem(
          toolCallId: 'r2',
          toolName: 'grep',
          kind: InspectKind.grep,
          label: '搜索 refreshToken',
          shortTarget: 'refreshToken',
          isRunning: true,
        ),
      ];
      await tester.pumpWidget(
        wrap(
          InspectClusterRow(
            row: ClusterChoreographyRow(
              index: 1,
              sectionIndex: 0,
              stableId: 'cluster-r1',
              isActive: true,
              folded: false,
              stitches: const [StitchKind.read, StitchKind.read],
              items: itemsLive,
              summary: '读 1 个文件 · 搜索 refreshToken',
              activeCount: 2,
              activeItemLabel: '搜索 refreshToken',
              topLine: QiaoyueLineTone.accent,
              bottomLine: QiaoyueLineTone.none,
            ),
            attachments: const {},
            inWindow: true,
            pinned: false,
            animateEntrance: false,
          ),
        ),
      );
      final clusterLiveHeight = tester
          .getSize(find.byType(InspectClusterRow))
          .height;

      await tester.pumpWidget(
        wrap(
          InspectClusterRow(
            row: ClusterChoreographyRow(
              index: 1,
              sectionIndex: 0,
              stableId: 'cluster-r1',
              isActive: false,
              folded: false,
              stitches: const [StitchKind.read, StitchKind.read],
              items: [
                itemsLive[0],
                const InspectClusterItem(
                  toolCallId: 'r2',
                  toolName: 'grep',
                  kind: InspectKind.grep,
                  label: '搜索 refreshToken',
                  shortTarget: 'refreshToken',
                  isRunning: false,
                ),
              ],
              summary: '读 1 个文件 · 搜索 refreshToken',
              activeCount: 2,
              topLine: QiaoyueLineTone.thread,
              bottomLine: QiaoyueLineTone.thread,
            ),
            attachments: const {},
            inWindow: true,
            pinned: false,
            animateEntrance: false,
          ),
        ),
      );
      final clusterDoneHeight = tester
          .getSize(find.byType(InspectClusterRow))
          .height;
      expect(clusterDoneHeight, closeTo(clusterLiveHeight, 0.5));

      // 3) Shell 工具卡：CARD_ON -> CARD_FLAT 零跳高。
      final shellOut = List.generate(12, (i) => 'line $i output').join('\\n');
      final shellRunning = makeRecord(
        id: 'sh-z',
        toolName: 'shell',
        status: ToolCallStatus.executing,
        arguments: const {
          'command': 'flutter test test/auth',
          'description': '运行认证测试',
        },
        result: '{"stdout":"$shellOut","stderr":"","exitCode":0}',
      );
      final shellDone = makeRecord(
        id: 'sh-z',
        toolName: 'shell',
        status: ToolCallStatus.succeeded,
        arguments: shellRunning.arguments,
        result: shellRunning.result,
      );
      await tester.pumpWidget(
        wrap(
          ToolCard(
            record: shellRunning,
            displayMode: ToolCardDisplayMode.windowPreview,
          ),
        ),
      );
      final shellLiveHeight = tester.getSize(find.byType(ToolCard)).height;

      await tester.pumpWidget(
        wrap(
          ToolCard(
            record: shellDone,
            displayMode: ToolCardDisplayMode.windowPreview,
          ),
        ),
      );
      final shellDoneHeight = tester.getSize(find.byType(ToolCard)).height;
      expect(shellDoneHeight, closeTo(shellLiveHeight, 0.5));

      // 4) Edit 工具卡：CARD_ON -> CARD_FLAT 零跳高。
      final editArgs = {
        'path': 'lib/data/api_client.dart',
        'edits': [
          {
            'oldText': List.generate(8, (i) => 'old line $i').join('\n'),
            'newText': List.generate(8, (i) => 'new line $i').join('\n'),
          },
        ],
      };
      await tester.pumpWidget(
        wrap(
          ToolCard(
            record: makeRecord(
              id: 'ed-z',
              toolName: 'edit_file',
              status: ToolCallStatus.executing,
              arguments: editArgs,
            ),
            displayMode: ToolCardDisplayMode.windowPreview,
          ),
        ),
      );
      final editLiveHeight = tester.getSize(find.byType(ToolCard)).height;

      await tester.pumpWidget(
        wrap(
          ToolCard(
            record: makeRecord(
              id: 'ed-z',
              toolName: 'edit_file',
              status: ToolCallStatus.succeeded,
              arguments: editArgs,
              result: '已替换 1 处文本。',
            ),
            displayMode: ToolCardDisplayMode.windowPreview,
          ),
        ),
      );
      final editDoneHeight = tester.getSize(find.byType(ToolCard)).height;
      expect(editDoneHeight, closeTo(editLiveHeight, 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('工具卡片钉住切换平滑从 108dp 扩至 420dp，失败输出保留可见并带退出码描边胶囊', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final bigOut = List.generate(
        30,
        (i) => '00:0$i test case #$i failed assertion',
      ).join('\\n');
      final failedShell = makeRecord(
        id: 'sh-fail',
        toolName: 'shell',
        status: ToolCallStatus.failed,
        arguments: const {
          'command': 'flutter test test/auth',
          'description': '运行认证相关测试',
        },
        result: '{"stdout":"$bigOut","stderr":"","exitCode":1}',
      );

      var mode = ToolCardDisplayMode.windowPreview;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: StatefulBuilder(
                builder: (context, setState) => ToolCard(
                  record: failedShell,
                  displayMode: mode,
                  onTogglePinned: () => setState(() {
                    mode = mode == ToolCardDisplayMode.windowPinned
                        ? ToolCardDisplayMode.windowPreview
                        : ToolCardDisplayMode.windowPinned;
                  }),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('退出码 1'), findsOneWidget);
      final previewHeight = tester.getSize(find.byType(ToolCard)).height;

      // 点按标题钉住 -> 限高从 108dp 平滑扩至 420dp。
      await tester.tap(find.byKey(const ValueKey('tool-toggle-sh-fail')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      final midHeight = tester.getSize(find.byType(ToolCard)).height;
      await tester.pumpAndSettle();
      final pinnedHeight = tester.getSize(find.byType(ToolCard)).height;

      expect(midHeight, greaterThan(previewHeight));
      expect(pinnedHeight, greaterThan(previewHeight + 180));

      // 再次点按取消钉住 -> 回到 108dp 预览高度。
      await tester.tap(find.byKey(const ValueKey('tool-toggle-sh-fail')));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byType(ToolCard)).height,
        closeTo(previewHeight, 1.0),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('退场动效曲线合规（docs/rules/motion.md）', () {
    test('rollingCurve 与 rollingReverseCurve 均起手即动、末尾缓停，绝不倒放减速曲线', () {
      final forwardAt20 = AppMotion.rollingCurve.transform(0.20);
      final reverseAt20 = AppMotion.rollingReverseCurve.transform(0.20);
      // 正向：20% 时长已完成 > 35% 行程。
      expect(forwardAt20, greaterThan(0.35));
      // Flutter CurvedAnimation 反向评估公式：1 - reverseCurve.transform(1 - t)。
      // 收起开始后经过 20% 时长（t = 0.80），已完成行程 = 1 - (1 - reverseCurve(0.20)) = reverseCurve(0.20)。
      // 等等：CurvedAnimation.reverse 在 value=0.8 时返回 reverseCurve.transform(0.8)，
      // 所以从 1.0 降到 0.0 的已收起比例 = 1 - reverseCurve.transform(0.80)！
      final collapsedFractionAt20 =
          1.0 - AppMotion.rollingReverseCurve.transform(0.80);
      final collapsedFractionAt80 =
          1.0 - AppMotion.rollingReverseCurve.transform(0.20);
      expect(
        collapsedFractionAt20,
        greaterThan(0.35),
        reason: '收起前 20% 时长必须立刻启动并完成 > 35% 行程',
      );
      expect(
        collapsedFractionAt80,
        greaterThan(0.90),
        reason: '收起末尾 20% 时长平缓落停',
      );
      expect(reverseAt20, lessThan(0.15));
    });

    testWidgets(
      'QiaoyueCollapsible.rollingPanel 与 rollingRow 两拍收起、20% 时长超 40% 且中途反向连续',
      (tester) async {
        const panelKey = ValueKey('rolling-panel-motion');
        const rowKey = ValueKey('rolling-row-motion');
        const targetHeight = 200.0;

        Widget wrap(Widget child) => MaterialApp(
          home: Scaffold(
            body: Align(alignment: Alignment.topCenter, child: child),
          ),
        );

        // 1) rollingPanel：440ms，无延迟，20% 时长（88ms）已完成 > 40% 收起，中途反向下一帧连续。
        await tester.pumpWidget(
          wrap(
            QiaoyueCollapsible.rollingPanel(
              key: panelKey,
              expanded: true,
              builder: (_) => const SizedBox(height: targetHeight),
            ),
          ),
        );
        expect(tester.getSize(find.byKey(panelKey)).height, targetHeight);

        await tester.pumpWidget(
          wrap(
            QiaoyueCollapsible.rollingPanel(
              key: panelKey,
              expanded: false,
              builder: (_) => const SizedBox(height: targetHeight),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 88));
        final at20 = tester.getSize(find.byKey(panelKey)).height;
        expect(
          targetHeight - at20,
          greaterThan(targetHeight * 0.40),
          reason: '收起 20% 时长（88ms）高度收缩必须超过 40%',
        );

        // 中途反向展开：首帧连续无跳变，随后递增回满高。
        await tester.pumpWidget(
          wrap(
            QiaoyueCollapsible.rollingPanel(
              key: panelKey,
              expanded: true,
              builder: (_) => const SizedBox(height: targetHeight),
            ),
          ),
        );
        await tester.pump();
        expect(tester.getSize(find.byKey(panelKey)).height, closeTo(at20, 1.5));
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.getSize(find.byKey(panelKey)).height, greaterThan(at20));
        await tester.pumpAndSettle();
        expect(tester.getSize(find.byKey(panelKey)).height, targetHeight);

        // 2) rollingRow：160ms 两拍延迟后再起手即收，结束后触发 onCollapsed。
        var collapsedCalled = false;
        await tester.pumpWidget(
          wrap(
            QiaoyueCollapsible.rollingRow(
              key: rowKey,
              expanded: true,
              onCollapsed: () => collapsedCalled = true,
              builder: (_) => const SizedBox(height: targetHeight),
            ),
          ),
        );
        expect(tester.getSize(find.byKey(rowKey)).height, targetHeight);

        await tester.pumpWidget(
          wrap(
            QiaoyueCollapsible.rollingRow(
              key: rowKey,
              expanded: false,
              onCollapsed: () => collapsedCalled = true,
              builder: (_) => const SizedBox(height: targetHeight),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          tester.getSize(find.byKey(rowKey)).height,
          targetHeight,
          reason: '160ms 延迟内整行保持原高，等待第一拍体部先合上',
        );
        await tester.pump(const Duration(milliseconds: 60));
        await tester.pump(const Duration(milliseconds: 88));
        expect(
          targetHeight - tester.getSize(find.byKey(rowKey)).height,
          greaterThan(targetHeight * 0.40),
        );
        await tester.pumpAndSettle();
        expect(tester.getSize(find.byKey(rowKey)).height, 0);
        expect(collapsedCalled, isTrue);
      },
    );
  });

  group('ChatTranscript 集成：自然滚动针脚、珠子飞行、多钉住、自由上滑与 6dp 归底解钉', () {
    testWidgets('80 步超长单轮持续挤出，活跃组件树严格 O(W) 裁剪，珠子飞行完即停 Ticker', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final userMsg = ChatMessage(
        id: 'u-80',
        conversationId: 'c-rw',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '帮我彻底排查并发刷新并补齐测试')],
        createdAt: baseTime,
      );

      final allRecords = <String, ToolCallRecord>{};
      final messagesNotifier = ValueNotifier<List<ChatMessage>>([userMsg]);
      final generatingNotifier = ValueNotifier<bool>(true);
      addTearDown(messagesNotifier.dispose);
      addTearDown(generatingNotifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith(
              (_) => _MemoryToolCalls(allRecords),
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
                  conversationId: 'c-rw',
                  messages: messagesNotifier.value,
                  isGenerating: generatingNotifier.value,
                  topPadding: 64,
                  bottomPadding: 96,
                  windowSize: 4,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 32));

      // 逐步推送到第 5 步触发首次挤出与珠子起飞。
      for (var step = 1; step <= 6; step++) {
        final seq = buildStepSequence(stepCount: step, streaming: true);
        allRecords.addAll(seq.records);
        messagesNotifier.value = [userMsg, seq.message];
        await tester.pump(const Duration(milliseconds: 50));
      }

      final overlay = tester.widget<TurnBeadFlightOverlay>(
        find.byType(TurnBeadFlightOverlay),
      );
      final beadCtrl = overlay.controller;
      expect(beadCtrl.debugSpawnedCount, greaterThan(0));
      expect(beadCtrl.debugTickerActive, isTrue);

      // 快速推进到 80 步并等待所有收起与 64 颗错峰 70ms 飞行珠子（≈5.4s）全部落定。
      final seq80 = buildStepSequence(stepCount: 80, streaming: true);
      allRecords.addAll(seq80.records);
      messagesNotifier.value = [userMsg, seq80.message];
      for (var i = 0; i < 125; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      // 活跃组件树严格 O(W)：仅保留窗口内 4 条，绝不挂载 80 条。
      final mountedProcessWidgets =
          find.byType(ProcessThinkingRow).evaluate().length +
          find.byType(ToolCard).evaluate().length +
          find.byType(InspectClusterRow).evaluate().length;
      expect(mountedProcessWidgets, lessThanOrEqualTo(5));
      expect(find.text('已收起 76 条'), findsOneWidget);

      // 珠子全部落地后 Ticker 立刻停止。
      expect(beadCtrl.hasActiveBeads, isFalse);
      expect(beadCtrl.debugTickerActive, isFalse);

      // 贴底精确跟随：无下沉回弹。
      final scrollPos = tester
          .widget<CustomScrollView>(
            find.byKey(const ValueKey('transcript-c-rw')),
          )
          .controller!
          .position;
      expect(scrollPos.extentAfter, lessThanOrEqualTo(2.0));

      // 完成回复：剩余 4 条全部收进针脚行，指示针脚淡出后无活跃动画。
      final done80 = buildStepSequence(
        stepCount: 80,
        streaming: false,
        finalAnswer: '已完成全部 80 步检查与修复。',
      );
      messagesNotifier.value = [userMsg, done80.message];
      generatingNotifier.value = false;
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(beadCtrl.debugTickerActive, isFalse);
      expect(find.byType(ToolCard), findsNothing);
      expect(
        find.textContaining('已完成全部 80 步检查与修复。', findRichText: true),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('用户自由上滑不被拉回，多钉住暂停收起，滑回底部 ≤6dp 或点回到底部自动解钉', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final history = List.generate(
        10,
        (i) => ChatMessage(
          id: 'h-$i',
          conversationId: 'c-pin',
          role: i.isEven ? ChatRole.user : ChatRole.assistant,
          status: MessageStatus.completed,
          parts: [TextPart(text: '历史轮次 #$i\n用于填满上方视口以验证自由上滑与钉住锚点。')],
          createdAt: baseTime.subtract(Duration(minutes: 20 - i)),
        ),
      );

      final allRecords = <String, ToolCallRecord>{};
      final seq6 = buildStepSequence(
        stepCount: 6,
        streaming: true,
        messageId: 'a-pin',
      );
      allRecords.addAll(seq6.records);

      final messagesNotifier = ValueNotifier<List<ChatMessage>>([
        ...history,
        seq6.message,
      ]);
      addTearDown(messagesNotifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith(
              (_) => _MemoryToolCalls(allRecords),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: Scaffold(
              body: ValueListenableBuilder<List<ChatMessage>>(
                valueListenable: messagesNotifier,
                builder: (_, msgs, _) => ChatTranscript(
                  conversationId: 'c-pin',
                  messages: msgs,
                  isGenerating: true,
                  topPadding: 56,
                  bottomPadding: 88,
                  windowSize: 4,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scrollFinder = find.byKey(const ValueKey('transcript-c-pin'));
      ScrollPosition pos() =>
          tester.widget<CustomScrollView>(scrollFinder).controller!.position;

      // 初始 6 步 W=4 -> 已收起 2 条（steps[0], steps[1]），steps[2..5] 在窗口内。
      expect(find.text('已收起 2 条'), findsOneWidget);
      expect(pos().extentAfter, lessThan(2.0));

      // 1) 点开窗口内的 tool tc-3（index = 3）将其钉住。
      await tester.tap(find.byKey(const ValueKey('tool-toggle-tc-3')));
      await tester.pumpAndSettle();

      // 追加到 10 步：因为 index=3 被钉住，foldCount 停在 3（steps[3..9] 全部保留不收起）！
      final seq10 = buildStepSequence(
        stepCount: 10,
        streaming: true,
        messageId: 'a-pin',
      );
      allRecords.addAll(seq10.records);
      messagesNotifier.value = [...history, seq10.message];
      await tester.pumpAndSettle();
      expect(find.text('已收起 3 条'), findsOneWidget);
      expect(find.byKey(const ValueKey('tool-card-tc-3')), findsOneWidget);
      await tester.pump(ChatTranscript.returnButtonRevealDelay);
      await tester.pumpAndSettle();
      expect(find.byTooltip('回到底部'), findsOneWidget);

      // 2) 用户自由往上滑看历史：新消息继续涌入时，绝不被往下拉！
      await tester.drag(scrollFinder, const Offset(0, 320));
      await tester.pumpAndSettle();
      final userScrollOffset = pos().pixels;
      expect(pos().extentAfter, greaterThan(100));

      final seq12 = buildStepSequence(
        stepCount: 12,
        streaming: true,
        messageId: 'a-pin',
      );
      allRecords.addAll(seq12.records);
      messagesNotifier.value = [...history, seq12.message];
      await tester.pumpAndSettle();
      expect(pos().pixels, closeTo(userScrollOffset, 1.5));

      // 3) 停稳后点按「回到底部」：自动解除全部钉住，已暂停的消息立刻收进针脚行并贴底！
      await tester.pump(ChatTranscript.returnButtonRevealDelay);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('回到底部'));
      await tester.pumpAndSettle();
      expect(find.text('已收起 8 条'), findsOneWidget);
      expect(pos().extentAfter, lessThan(2.0));
      expect(find.byTooltip('回到底部'), findsNothing);

      // 4) 再次钉住窗口内一条（tc-9，index=9），追加到 14 步，然后用户手动拖到底部 ≤6dp 自动解钉。
      await tester.tap(find.byKey(const ValueKey('tool-toggle-tc-9')));
      await tester.pumpAndSettle();
      final seq14 = buildStepSequence(
        stepCount: 14,
        streaming: true,
        messageId: 'a-pin',
      );
      allRecords.addAll(seq14.records);
      messagesNotifier.value = [...history, seq14.message];
      await tester.pumpAndSettle();
      expect(find.text('已收起 9 条'), findsOneWidget);

      await tester.drag(scrollFinder, const Offset(0, -2400));
      await tester.pumpAndSettle();
      expect(pos().extentAfter, lessThanOrEqualTo(6.0));
      expect(find.text('已收起 10 条'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('针脚汇总行随长轮次消息列表自然滚动不吸顶，滚回顶部可展开与收起历史', (tester) async {
      tester.view.physicalSize = const Size(390, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final seq = buildStepSequence(
        stepCount: 8,
        streaming: false,
        finalAnswer: List.generate(
          40,
          (i) => '最终回答第 $i 行：验证长回答滚动时顶部针脚行随正文自然滚走且不吸顶。',
        ).join('\n\n'),
        messageId: 'a-scroll',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith(
              (_) => _MemoryToolCalls(seq.records),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: Scaffold(
              body: ChatTranscript(
                conversationId: 'c-scroll',
                messages: [seq.message],
                topPadding: 48,
                bottomPadding: 64,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scrollFinder = find.byKey(const ValueKey('transcript-c-scroll'));
      final controller = tester
          .widget<CustomScrollView>(scrollFinder)
          .controller!;
      expect(controller.position.pixels, greaterThan(200.0));

      // 长回答停在底部时，针脚汇总行应随轮次顶部自然滚出视口上方，绝不吸顶停留在 topPadding 附近。
      final stitchFinder = find.byKey(const ValueKey('turn-stitch-toggle'));
      if (stitchFinder.evaluate().isNotEmpty) {
        final bottomStateRect = tester.getRect(stitchFinder);
        expect(bottomStateRect.bottom, lessThanOrEqualTo(0.0));
      }

      // 滚回列表顶部：针脚汇总行自然回到可视区顶部，可点击展开并收起历史过程。
      controller.jumpTo(controller.position.minScrollExtent);
      await tester.pumpAndSettle();

      final topRect = tester.getRect(stitchFinder);
      expect(topRect.top, greaterThanOrEqualTo(48.0));
      expect(topRect.top, lessThan(160.0));

      await tester.tap(stitchFinder);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('turn-collapse-process')),
        findsOneWidget,
      );

      // 向下滚动 160dp：针脚行随内容同步上移，绝不固定在顶部。
      controller.jumpTo(controller.position.minScrollExtent + 160.0);
      await tester.pumpAndSettle();
      final scrolledRect = tester.getRect(stitchFinder);
      expect(scrolledRect.top, closeTo(topRect.top - 160.0, 1.0));

      // 回到顶部并再次点击针脚行收起历史过程。
      controller.jumpTo(controller.position.minScrollExtent);
      await tester.pumpAndSettle();
      await tester.tap(stitchFinder);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('turn-collapse-process')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('运行中「已收起 N 条」在深色主题下随列表上下滚动不固定在顶部', (tester) async {
      tester.view.physicalSize = const Size(390, 560);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final seq = buildStepSequence(
        stepCount: 12,
        streaming: true,
        lastActive: true,
        messageId: 'a-live-scroll',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith(
              (_) => _MemoryToolCalls(seq.records),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.dark(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: Scaffold(
              body: ChatTranscript(
                conversationId: 'c-live-scroll',
                messages: [seq.message],
                isGenerating: true,
                topPadding: 48,
                bottomPadding: 64,
                windowSize: 4,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scrollFinder = find.byKey(
        const ValueKey('transcript-c-live-scroll'),
      );
      final controller = tester
          .widget<CustomScrollView>(scrollFinder)
          .controller!;
      final stitchFinder = find.byKey(const ValueKey('turn-stitch-toggle'));

      // 滚动到顶部让「已收起 8 条」完全可见。
      controller.jumpTo(controller.position.minScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('已收起 8 条'), findsOneWidget);
      final initialTop = tester.getRect(stitchFinder).top;

      // 向下滚动 140dp（内容上移）：「已收起 8 条」随文档流上移而非贴顶吸住。
      final maxDelta =
          (controller.position.maxScrollExtent -
                  controller.position.minScrollExtent)
              .clamp(0.0, 140.0);
      expect(maxDelta, greaterThan(40.0));
      controller.jumpTo(controller.position.minScrollExtent + maxDelta);
      await tester.pumpAndSettle();
      final afterScrollTop = tester.getRect(stitchFinder).top;
      expect(afterScrollTop, closeTo(initialTop - maxDelta, 1.0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('减少动画模式下零珠子生成、零残留 Ticker；浅深双主题与 2.0x 大字窄屏零溢出', (tester) async {
      final seq = buildStepSequence(
        stepCount: 6,
        streaming: true,
        lastActive: true,
        messageId: 'a-a11y',
      );

      for (final dark in const [false, true]) {
        for (final scale in const [1.0, 2.0]) {
          tester.view.physicalSize = const Size(320, 760);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                toolCallRepositoryProvider.overrideWith(
                  (_) => _MemoryToolCalls(seq.records),
                ),
              ],
              child: MaterialApp(
                theme: dark ? AppTheme.dark() : AppTheme.light(),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    disableAnimations: true,
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: child!,
                ),
                home: Scaffold(
                  body: ChatTranscript(
                    conversationId: 'c-a11y-$dark-$scale',
                    messages: [seq.message],
                    isGenerating: true,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final overlay = tester.widget<TurnBeadFlightOverlay>(
            find.byType(TurnBeadFlightOverlay),
          );
          expect(overlay.controller.debugSpawnedCount, 0);
          expect(overlay.controller.debugTickerActive, isFalse);
          expect(tester.hasRunningAnimations, isFalse);
          expect(tester.takeException(), isNull);
        }
      }
    });

    testWidgets('默认 5 条滚动窗口交互：4 条展开 + 顶部第 5 条收起，点按可钉住展开，第 6 条挤入针脚', (
      tester,
    ) async {
      for (final dark in const [false, true]) {
        tester.view.physicalSize = const Size(390, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final allRecords = <String, ToolCallRecord>{};
        final seq4 = buildStepSequence(
          stepCount: 4,
          streaming: true,
          messageId: 'a-w5-$dark',
        );
        allRecords.addAll(seq4.records);
        final messagesNotifier = ValueNotifier<List<ChatMessage>>([
          seq4.message,
        ]);
        addTearDown(messagesNotifier.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              toolCallRepositoryProvider.overrideWith(
                (_) => _MemoryToolCalls(allRecords),
              ),
            ],
            child: MaterialApp(
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
              home: Scaffold(
                body: ValueListenableBuilder<List<ChatMessage>>(
                  valueListenable: messagesNotifier,
                  builder: (_, msgs, _) => ChatTranscript(
                    conversationId: 'c-w5-$dark',
                    messages: msgs,
                    isGenerating: true,
                    topPadding: 16,
                    bottomPadding: 16,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        ToolCard toolCardFor(String id) => tester.widget<ToolCard>(
          find.ancestor(
            of: find.byKey(ValueKey('tool-card-$id')),
            matching: find.byType(ToolCard),
          ),
        );

        // 1) 4 条步骤：全部展开预览，无针脚行。
        expect(find.byKey(const ValueKey('turn-stitch-toggle')), findsNothing);
        expect(
          find.byKey(ValueKey('process-thinking-peek-think-a-w5-$dark-0')),
          findsOneWidget,
        );
        expect(
          toolCardFor('tc-1').displayMode,
          ToolCardDisplayMode.windowPreview,
        );

        // 2) 第 5 条步骤进入：仍不进针脚，但第 0 条（思考）收起为单行，第 1..4 条保持展开。
        final seq5 = buildStepSequence(
          stepCount: 5,
          streaming: true,
          messageId: 'a-w5-$dark',
        );
        allRecords.addAll(seq5.records);
        messagesNotifier.value = [seq5.message];
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('turn-stitch-toggle')), findsNothing);
        expect(
          find.byKey(ValueKey('process-thinking-peek-think-a-w5-$dark-0')),
          findsNothing,
          reason: '第 5 条进入后最旧思考行应收起预览窗，仅留单行标题',
        );
        expect(
          find.byKey(ValueKey('process-thinking-toggle-think-a-w5-$dark-0')),
          findsOneWidget,
        );
        expect(
          toolCardFor('tc-1').displayMode,
          ToolCardDisplayMode.windowPreview,
        );

        // 3) 第 6 条步骤进入：第 0 条收进针脚（「已收起 1 条」），第 1 条（工具 tc-1）收起为单行，第 2..5 条保持展开。
        final seq6 = buildStepSequence(
          stepCount: 6,
          streaming: true,
          messageId: 'a-w5-$dark',
        );
        allRecords.addAll(seq6.records);
        messagesNotifier.value = [seq6.message];
        await tester.pumpAndSettle();

        expect(find.text('已收起 1 条'), findsOneWidget);
        expect(
          toolCardFor('tc-1').displayMode,
          ToolCardDisplayMode.windowCollapsed,
        );
        final tc1CollapsedHeight = tester
            .getSize(find.byKey(const ValueKey('tool-card-tc-1')))
            .height;
        expect(
          tc1CollapsedHeight,
          lessThan(48.0),
          reason: '窗口最旧单行收起态的工具卡应压缩为单行标题（~36dp）',
        );
        expect(
          toolCardFor('tc-3').displayMode,
          ToolCardDisplayMode.windowPreview,
        );
        expect(
          toolCardFor('tc-5').displayMode,
          ToolCardDisplayMode.windowPreview,
        );

        // 4) 点按顶部已收起的 tc-1：钉住并展开详情；再次点按回到单行收起态。
        await tester.tap(find.byKey(const ValueKey('tool-toggle-tc-1')));
        await tester.pumpAndSettle();
        expect(
          toolCardFor('tc-1').displayMode,
          ToolCardDisplayMode.windowPinned,
        );
        expect(
          tester.getSize(find.byKey(const ValueKey('tool-card-tc-1'))).height,
          greaterThan(tc1CollapsedHeight + 120.0),
        );

        await tester.tap(find.byKey(const ValueKey('tool-toggle-tc-1')));
        await tester.pumpAndSettle();
        expect(
          toolCardFor('tc-1').displayMode,
          ToolCardDisplayMode.windowCollapsed,
        );
        expect(
          tester.getSize(find.byKey(const ValueKey('tool-card-tc-1'))).height,
          closeTo(tc1CollapsedHeight, 1.0),
        );
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('滚动窗口内图片工具完整展示不截断', () {
    testWidgets(
      'browser 截图、capture_screen、read_file 图片与 generate_image 在窗口预览中不被 108dp 截断且单行位可正常收起',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('phase_rw_img_');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });
        final pngFile = File('${tempDir.path}/portrait.png');
        pngFile.writeAsBytesSync(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
          ),
        );

        Attachment makeShot(String id, {int width = 412, int height = 820}) =>
            Attachment(
              id: id,
              kind: AttachmentKind.image,
              name: '$id.png',
              mimeType: 'image/png',
              size: pngFile.lengthSync(),
              localPath: pngFile.path,
              sha256: 'sha-$id',
              width: width,
              height: height,
              createdAt: baseTime,
            );

        for (final dark in const [false, true]) {
          tester.view.physicalSize = const Size(390, 960);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          Widget wrap(Widget child) => MaterialApp(
            theme: dark ? AppTheme.dark() : AppTheme.light(),
            builder: (context, inner) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: inner!,
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: child,
              ),
            ),
          );

          // 1) browser screenshot 在 windowPreview 中完整展示 220dp 预览图，不被 108dp 裁切。
          final browserShot = makeShot('shot-browser-$dark');
          final browserRecord = ToolCallRecord(
            id: 'tc-browser-shot-$dark',
            runId: 'run-img',
            assistantMessageId: 'a-img',
            toolName: 'browser',
            arguments: const {'action': 'screenshot'},
            channel: ExecutionChannel.app,
            defaultPolicy: ToolPolicy.allow,
            status: ToolCallStatus.succeeded,
            result: jsonEncode({
              'action': 'screenshot',
              'title': '示例页面',
              'url': 'https://example.com/demo',
              'width': 412,
              'height': 820,
            }),
            artifacts: [browserShot.id],
            createdAt: baseTime,
            startedAt: baseTime,
            finishedAt: baseTime.add(const Duration(seconds: 1)),
          );
          await tester.pumpWidget(
            wrap(
              ToolCard(
                record: browserRecord,
                artifacts: [browserShot],
                displayMode: ToolCardDisplayMode.windowPreview,
              ),
            ),
          );
          await tester.pumpAndSettle();

          final browserCardRect = tester.getRect(find.byType(ToolCard));
          final browserPreviewRect = tester.getRect(
            find.byType(ToolScreenshotPreview),
          );
          expect(
            browserPreviewRect.height,
            greaterThanOrEqualTo(200.0),
            reason: 'dark=$dark browser 截图预览高度不应被截断',
          );
          expect(
            browserPreviewRect.bottom,
            lessThanOrEqualTo(browserCardRect.bottom + 0.5),
            reason: 'dark=$dark browser 截图预览底部必须完整落在卡片内而非被 108dp 裁切',
          );
          expect(
            find.descendant(
              of: find.byType(ToolCard),
              matching: find.byType(AnimatedMaxHeightBox),
            ),
            findsNothing,
          );

          // 切到 windowCollapsed 后平滑收起为单行（不残留图片）。
          await tester.pumpWidget(
            wrap(
              ToolCard(
                record: browserRecord,
                artifacts: [browserShot],
                displayMode: ToolCardDisplayMode.windowCollapsed,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(ToolScreenshotPreview), findsNothing);
          expect(tester.getSize(find.byType(ToolCard)).height, lessThan(48.0));

          // 2) capture_screen 在 windowPreview 中完整展示手机截图，不被 108dp 裁切。
          final deviceShot = makeShot(
            'shot-device-$dark',
            width: 1080,
            height: 2400,
          );
          final captureRecord = ToolCallRecord(
            id: 'tc-capture-$dark',
            runId: 'run-img',
            assistantMessageId: 'a-img',
            toolName: 'capture_screen',
            arguments: const {},
            channel: ExecutionChannel.app,
            defaultPolicy: ToolPolicy.allow,
            status: ToolCallStatus.succeeded,
            result: '{"screenshot":{"packageName":"com.example.demo"}}',
            artifacts: [deviceShot.id],
            createdAt: baseTime,
            startedAt: baseTime,
            finishedAt: baseTime.add(const Duration(seconds: 1)),
          );
          await tester.pumpWidget(
            wrap(
              ToolCard(
                record: captureRecord,
                appName: '示例应用',
                artifacts: [deviceShot],
                displayMode: ToolCardDisplayMode.windowPreview,
              ),
            ),
          );
          await tester.pumpAndSettle();

          final captureCardRect = tester.getRect(find.byType(ToolCard));
          final capturePreviewRect = tester.getRect(
            find.byType(ToolScreenshotPreview),
          );
          expect(capturePreviewRect.height, greaterThanOrEqualTo(200.0));
          expect(
            capturePreviewRect.bottom,
            lessThanOrEqualTo(captureCardRect.bottom + 0.5),
          );
          expect(
            find.descendant(
              of: find.byType(ToolCard),
              matching: find.byType(AnimatedMaxHeightBox),
            ),
            findsNothing,
          );

          // 3) read_file 图片在 windowPreview 中同样完整展示。
          final readShot = makeShot('shot-read-$dark');
          final readImageRecord = ToolCallRecord(
            id: 'tc-read-img-$dark',
            runId: 'run-img',
            assistantMessageId: 'a-img',
            toolName: 'read_file',
            arguments: const {'path': 'assets/portrait.png'},
            channel: ExecutionChannel.app,
            defaultPolicy: ToolPolicy.allow,
            status: ToolCallStatus.succeeded,
            result: '{"type":"image","path":"assets/portrait.png"}',
            artifacts: [readShot.id],
            createdAt: baseTime,
            startedAt: baseTime,
            finishedAt: baseTime.add(const Duration(seconds: 1)),
          );
          await tester.pumpWidget(
            wrap(
              ToolCard(
                record: readImageRecord,
                artifacts: [readShot],
                displayMode: ToolCardDisplayMode.windowPreview,
              ),
            ),
          );
          await tester.pumpAndSettle();
          final readPreviewRect = tester.getRect(
            find.byType(ToolScreenshotPreview),
          );
          expect(readPreviewRect.height, greaterThanOrEqualTo(200.0));

          // 4) generate_image 在 windowPreview 完整展示，在 windowCollapsed 中同步收起为单行。
          final genShot = makeShot('shot-gen-$dark');
          final genImageRecord = ToolCallRecord(
            id: 'tc-gen-img-$dark',
            runId: 'run-img',
            assistantMessageId: 'a-img',
            toolName: 'generate_image',
            arguments: const {'prompt': '水墨素绢风格山月图'},
            channel: ExecutionChannel.app,
            defaultPolicy: ToolPolicy.allow,
            status: ToolCallStatus.succeeded,
            result: '图片已生成',
            artifacts: [genShot.id],
            createdAt: baseTime,
            startedAt: baseTime,
            finishedAt: baseTime.add(const Duration(seconds: 2)),
          );
          await tester.pumpWidget(
            wrap(
              ToolCard(
                record: genImageRecord,
                artifacts: [genShot],
                displayMode: ToolCardDisplayMode.windowPreview,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.getRect(find.byType(GeneratedImageShowcase)).height,
            greaterThanOrEqualTo(200.0),
          );

          await tester.pumpWidget(
            wrap(
              ToolCard(
                record: genImageRecord,
                artifacts: [genShot],
                displayMode: ToolCardDisplayMode.windowCollapsed,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(GeneratedImageShowcase), findsNothing);
          expect(tester.getSize(find.byType(ToolCard)).height, lessThan(48.0));

          // 5) 异常/边界：browser snapshot 在 windowPreview 改由面板内部限高 96dp（不套外层 108dp 裁切，钉住时扩至 220dp），
          // 无截图产物的非浏览器工具同样由各自内层滚动正文区承接 108dp 窗口预览限高而不裁切卡片外框，失败截图正常展示错误横幅。
          final snapshotRecord = ToolCallRecord(
            id: 'tc-browser-snap-$dark',
            runId: 'run-img',
            assistantMessageId: 'a-img',
            toolName: 'browser',
            arguments: const {'action': 'snapshot'},
            channel: ExecutionChannel.app,
            defaultPolicy: ToolPolicy.allow,
            status: ToolCallStatus.succeeded,
            result: jsonEncode({
              'action': 'snapshot',
              'title': '长网页',
              'url': 'https://example.com/long',
              'text': List.generate(30, (i) => '第 $i 行网页正文内容').join('\n'),
              'totalElements': 0,
              'elements': const <Object>[],
            }),
            createdAt: baseTime,
            startedAt: baseTime,
            finishedAt: baseTime.add(const Duration(seconds: 1)),
          );
          await tester.pumpWidget(
            wrap(
              ToolCard(
                record: snapshotRecord,
                displayMode: ToolCardDisplayMode.windowPreview,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.descendant(
              of: find.byType(ToolCard),
              matching: find.byType(AnimatedMaxHeightBox),
            ),
            findsNothing,
          );
          final snapshotScrollFinder = find.byKey(
            ValueKey('tool-result-${snapshotRecord.id}'),
          );
          expect(
            tester.getSize(snapshotScrollFinder).height,
            lessThanOrEqualTo(96.0 + 0.5),
          );
          expect(
            tester.widget<SingleChildScrollView>(snapshotScrollFinder).physics,
            isA<ClampingScrollPhysics>(),
          );
          final previewPos = tester
              .state<ScrollableState>(
                find.descendant(
                  of: snapshotScrollFinder,
                  matching: find.byType(Scrollable),
                ),
              )
              .position;
          expect(previewPos.maxScrollExtent, greaterThan(0));
          await tester.drag(snapshotScrollFinder, const Offset(0, -120));
          await tester.pumpAndSettle();
          expect(previewPos.pixels, greaterThan(0));

          await tester.pumpWidget(
            wrap(
              ToolCard(
                record: snapshotRecord,
                displayMode: ToolCardDisplayMode.windowPinned,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.getSize(snapshotScrollFinder).height,
            greaterThan(96.0),
          );
          expect(
            tester.getSize(snapshotScrollFinder).height,
            lessThanOrEqualTo(220.0 + 0.5),
          );
          expect(
            tester.widget<SingleChildScrollView>(snapshotScrollFinder).physics,
            isA<ClampingScrollPhysics>(),
          );

          final nonImageGestureRecord = ToolCallRecord(
            id: 'tc-gesture-no-shot-$dark',
            runId: 'run-img',
            assistantMessageId: 'a-img',
            toolName: 'perform_gestures',
            arguments: const {'actions': <Object>[]},
            channel: ExecutionChannel.app,
            defaultPolicy: ToolPolicy.allow,
            status: ToolCallStatus.succeeded,
            result: List.generate(20, (i) => '第 $i 步手势执行完成').join('\n'),
            createdAt: baseTime,
            startedAt: baseTime,
            finishedAt: baseTime.add(const Duration(seconds: 1)),
          );
          await tester.pumpWidget(
            wrap(
              ToolCard(
                record: nonImageGestureRecord,
                displayMode: ToolCardDisplayMode.windowPreview,
              ),
            ),
          );
          await tester.pumpAndSettle();
          final gestureMaxBoxes = find.descendant(
            of: find.byType(ToolCard),
            matching: find.byType(AnimatedMaxHeightBox),
          );
          expect(gestureMaxBoxes, findsAtLeastNWidgets(1));
          for (final box in tester.widgetList<AnimatedMaxHeightBox>(
            gestureMaxBoxes,
          )) {
            expect(box.maxHeight, 108.0);
          }

          final failedShotRecord = ToolCallRecord(
            id: 'tc-browser-fail-$dark',
            runId: 'run-img',
            assistantMessageId: 'a-img',
            toolName: 'browser',
            arguments: const {'action': 'screenshot'},
            channel: ExecutionChannel.app,
            defaultPolicy: ToolPolicy.allow,
            status: ToolCallStatus.failed,
            errorCode: 'timeout',
            result: '截图超时',
            createdAt: baseTime,
            startedAt: baseTime,
            finishedAt: baseTime.add(const Duration(seconds: 1)),
          );
          await tester.pumpWidget(
            wrap(
              ToolCard(
                record: failedShotRecord,
                displayMode: ToolCardDisplayMode.windowPreview,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(ToolScreenshotPreview), findsNothing);
          expect(find.textContaining('截图超时'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets('展示队列前5条工具卡片在 windowPreview 下可直接上下滚动且拖动卡片暂停外层自动跟底', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final records = <String, ToolCallRecord>{
        'tc-q-shell': ToolCallRecord(
          id: 'tc-q-shell',
          runId: 'run-q',
          assistantMessageId: 'a-q',
          toolName: 'shell',
          arguments: const {'command': 'seq 1 60'},
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.allow,
          status: ToolCallStatus.succeeded,
          result: List.generate(60, (i) => 'shell-line-$i').join('\n'),
          createdAt: baseTime,
          startedAt: baseTime,
          finishedAt: baseTime.add(const Duration(seconds: 1)),
        ),
        'tc-q-read': ToolCallRecord(
          id: 'tc-q-read',
          runId: 'run-q',
          assistantMessageId: 'a-q',
          toolName: 'read_file',
          arguments: const {'path': 'lib/demo.dart'},
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.allow,
          status: ToolCallStatus.succeeded,
          result: List.generate(40, (i) => 'final v$i = $i;').join('\n'),
          createdAt: baseTime.add(const Duration(seconds: 2)),
          startedAt: baseTime.add(const Duration(seconds: 2)),
          finishedAt: baseTime.add(const Duration(seconds: 3)),
        ),
        'tc-q-edit': ToolCallRecord(
          id: 'tc-q-edit',
          runId: 'run-q',
          assistantMessageId: 'a-q',
          toolName: 'write_file',
          arguments: {
            'path': 'lib/out.dart',
            'content': List.generate(35, (i) => 'final out$i = $i;').join('\n'),
          },
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.allow,
          status: ToolCallStatus.succeeded,
          result: '已写入',
          createdAt: baseTime.add(const Duration(seconds: 4)),
          startedAt: baseTime.add(const Duration(seconds: 4)),
          finishedAt: baseTime.add(const Duration(seconds: 5)),
        ),
        'tc-q-http': ToolCallRecord(
          id: 'tc-q-http',
          runId: 'run-q',
          assistantMessageId: 'a-q',
          toolName: 'http_request',
          arguments: const {'method': 'GET', 'url': 'https://example.com/api'},
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.allow,
          status: ToolCallStatus.succeeded,
          result: List.generate(30, (i) => 'resp-row-$i: ok').join('\n'),
          createdAt: baseTime.add(const Duration(seconds: 6)),
          startedAt: baseTime.add(const Duration(seconds: 6)),
          finishedAt: baseTime.add(const Duration(seconds: 7)),
        ),
        'tc-q-shell-big': ToolCallRecord(
          id: 'tc-q-shell-big',
          runId: 'run-q',
          assistantMessageId: 'a-q',
          toolName: 'shell',
          arguments: const {'command': 'seq 1 160'},
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.allow,
          status: ToolCallStatus.succeeded,
          result: List.generate(160, (i) => 'big-shell-line-$i').join('\n'),
          createdAt: baseTime.add(const Duration(seconds: 8)),
          startedAt: baseTime.add(const Duration(seconds: 8)),
          finishedAt: baseTime.add(const Duration(seconds: 9)),
        ),
      };

      ChatMessage buildMsg(List<String> ids) => ChatMessage(
        id: 'a-q',
        conversationId: 'c-q',
        role: ChatRole.assistant,
        status: MessageStatus.streaming,
        parts: [for (final id in ids) ToolCallPart(toolCallId: id)],
        createdAt: baseTime,
      );

      final messagesNotifier = ValueNotifier<List<ChatMessage>>([
        ChatMessage(
          id: 'u-q',
          conversationId: 'c-q',
          role: ChatRole.user,
          status: MessageStatus.completed,
          parts: const [TextPart(text: '检查并执行命令')],
          createdAt: baseTime.subtract(const Duration(seconds: 10)),
        ),
        buildMsg(const ['tc-q-shell', 'tc-q-read', 'tc-q-edit', 'tc-q-http']),
      ]);
      addTearDown(messagesNotifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith(
              (_) => _MemoryToolCalls(records),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: Scaffold(
              body: ValueListenableBuilder<List<ChatMessage>>(
                valueListenable: messagesNotifier,
                builder: (_, msgs, _) => ChatTranscript(
                  conversationId: 'c-q',
                  messages: msgs,
                  isGenerating: true,
                  topPadding: 56,
                  bottomPadding: 88,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 4 张卡片均处于默认 5 条展示队列的 windowPreview 态，全部可垂直滚动。
      final readScrollFinder = find.descendant(
        of: find.byKey(const ValueKey('tool-card-tc-q-read')),
        matching: find.byType(Scrollable),
      );
      ScrollPosition verticalPos(Finder scrollableFinder) => tester
          .stateList<ScrollableState>(scrollableFinder)
          .firstWhere((s) => s.widget.axis == Axis.vertical)
          .position;

      final readPos = verticalPos(readScrollFinder);
      expect(readPos.maxScrollExtent, greaterThan(0));
      await tester.drag(
        find.byKey(const ValueKey('tool-card-tc-q-read')),
        const Offset(0, -80),
      );
      await tester.pumpAndSettle();
      expect(readPos.pixels, greaterThan(0));

      final editScrollFinder = find.descendant(
        of: find.byKey(const ValueKey('tool-card-tc-q-edit')),
        matching: find.byType(Scrollable),
      );
      final editPos = verticalPos(editScrollFinder);
      expect(editPos.maxScrollExtent, greaterThan(0));
      await tester.drag(
        find.byKey(const ValueKey('tool-card-tc-q-edit')),
        const Offset(0, -80),
      );
      await tester.pumpAndSettle();
      expect(editPos.pixels, greaterThan(0));

      // shell（reverse: true）在 windowPreview 下同样可向下拖动回看更早输出。
      final shellCardFinder = find.byKey(
        const ValueKey('tool-card-tc-q-shell'),
      );
      await tester.ensureVisible(shellCardFinder);
      await tester.pumpAndSettle();
      final shellPos = verticalPos(
        find.descendant(of: shellCardFinder, matching: find.byType(Scrollable)),
      );
      expect(shellPos.maxScrollExtent, greaterThan(0));
      await tester.drag(shellCardFinder, const Offset(0, 80));
      await tester.pumpAndSettle();
      expect(shellPos.pixels, greaterThan(0));

      // 追加第 5 条超长（>120 行虚拟化）shell：验证拖动内层卡片后自动跟底已暂停，
      // 不会自动拉到底部（extentAfter 显著大于 0），且新卡在 windowPreview 下也可直接回看。
      final transcriptPos = tester
          .widget<CustomScrollView>(
            find.byKey(const ValueKey('transcript-c-q')),
          )
          .controller!
          .position;
      messagesNotifier.value = [
        messagesNotifier.value.first,
        buildMsg(const [
          'tc-q-shell',
          'tc-q-read',
          'tc-q-edit',
          'tc-q-http',
          'tc-q-shell-big',
        ]),
      ];
      await tester.pumpAndSettle();
      // 刚在内层工具卡片拖动过，外层自动跟底应保持暂停而不强行跳到底部。
      expect(transcriptPos.extentAfter, greaterThan(40.0));

      // 手动滚到新卡并验证 >120 行虚拟化 shell 在 windowPreview 下也可滚动。
      transcriptPos.jumpTo(transcriptPos.maxScrollExtent);
      await tester.pumpAndSettle();
      final bigShellFinder = find.byKey(
        const ValueKey('tool-card-tc-q-shell-big'),
      );
      final bigShellPos = verticalPos(
        find.descendant(of: bigShellFinder, matching: find.byType(Scrollable)),
      );
      expect(bigShellPos.maxScrollExtent, greaterThan(0));
      await tester.drag(bigShellFinder, const Offset(0, 80));
      await tester.pumpAndSettle();
      expect(bigShellPos.pixels, greaterThan(0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('展开/收起针脚行与手动取消钉住工具卡片时，消息列表停留在当前阅读位置，不会自动滚到底部（含反向 sliver 动画期）', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // 超过 16 条历史以覆盖反向 sliver（_tailAnchored == true）+ 真实展开/收起动画。
      final history = List.generate(
        20,
        (i) => ChatMessage(
          id: 'hist-$i',
          conversationId: 'c-anchor',
          role: i.isEven ? ChatRole.user : ChatRole.assistant,
          status: MessageStatus.completed,
          parts: [TextPart(text: '历史消息 #$i\n${'正文内容 ' * 8}')],
          createdAt: baseTime.subtract(Duration(minutes: 40 - i)),
        ),
      );

      final seq = buildStepSequence(
        stepCount: 6,
        streaming: true,
        messageId: 'a-anchor',
      );
      final allRecords = Map<String, ToolCallRecord>.of(seq.records);
      final messagesNotifier = ValueNotifier<List<ChatMessage>>([
        ...history,
        seq.message,
      ]);
      addTearDown(messagesNotifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith(
              (_) => _MemoryToolCalls(allRecords),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ValueListenableBuilder<List<ChatMessage>>(
                valueListenable: messagesNotifier,
                builder: (_, msgs, _) => ChatTranscript(
                  conversationId: 'c-anchor',
                  messages: msgs,
                  isGenerating: true,
                  topPadding: 56,
                  bottomPadding: 88,
                  windowSize: 4,
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> pumpAnim([int frames = 40]) async {
        for (var i = 0; i < frames; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      }

      await pumpAnim(35);

      final scrollFinder = find.byKey(const ValueKey('transcript-c-anchor'));
      ScrollPosition pos() =>
          tester.widget<CustomScrollView>(scrollFinder).controller!.position;

      // 1) 在反向 sliver + 真实动画下点开 tc-3 钉住，追加步骤产生下方内容后，再点按 tc-3 取消钉住：
      // 即使 tc-3 随之被收进针脚行，消息列表也绝不能自动滚到底部！
      final tc3Toggle = find.byKey(const ValueKey('tool-toggle-tc-3'));
      // 把 tc-3 移到屏幕中部可视区域（y ∈ [120, 560]）再点击，避免落入 cacheExtent 屏外。
      for (var guard = 0; guard < 6; guard++) {
        final dy = tester.getCenter(tc3Toggle).dy;
        if (dy >= 120 && dy <= 560) break;
        await tester.drag(scrollFinder, Offset(0, dy > 560 ? -180 : 180));
        await pumpAnim(12);
      }
      await tester.tap(tc3Toggle);
      await pumpAnim(35);

      final seq10 = buildStepSequence(
        stepCount: 10,
        streaming: true,
        messageId: 'a-anchor',
      );
      allRecords.addAll(seq10.records);
      messagesNotifier.value = [...history, seq10.message];
      await pumpAnim(35);
      expect(find.text('已收起 3 条'), findsOneWidget);
      expect(pos().extentAfter, greaterThan(150));

      // 同样确保 tc-3 在可视区内，然后手动点按取消钉住。
      for (var guard = 0; guard < 6; guard++) {
        final dy = tester.getCenter(tc3Toggle).dy;
        if (dy >= 120 && dy <= 560) break;
        await tester.drag(scrollFinder, Offset(0, dy > 560 ? -180 : 180));
        await pumpAnim(12);
      }
      await tester.tap(tc3Toggle);
      // 逐帧跑完展开/收起动画（>550ms），验证绝不会自动滚到底部！
      await pumpAnim(45);
      expect(pos().extentAfter, greaterThan(80));

      // 2) 点开仍在窗口内的 tc-7（展开钉住）再手动点按收起：tc-7 留在原位且列表不跳底。
      final tc7Toggle = find.byKey(const ValueKey('tool-toggle-tc-7'));
      for (var guard = 0; guard < 8; guard++) {
        if (tc7Toggle.evaluate().isNotEmpty) {
          final dy = tester.getCenter(tc7Toggle).dy;
          if (dy >= 120 && dy <= 560) break;
          await tester.drag(scrollFinder, Offset(0, dy > 560 ? -180 : 180));
        } else {
          await tester.drag(scrollFinder, const Offset(0, -180));
        }
        await pumpAnim(12);
      }
      final tc7TopBeforePin = tester.getTopLeft(tc7Toggle).dy;
      await tester.tap(tc7Toggle);
      await pumpAnim(45);
      expect(
        (tester.getTopLeft(tc7Toggle).dy - tc7TopBeforePin).abs(),
        lessThan(32.0),
      );
      final tc7TopBeforeUnpin = tester.getTopLeft(tc7Toggle).dy;
      await tester.tap(tc7Toggle);
      await pumpAnim(45);
      expect(
        (tester.getTopLeft(tc7Toggle).dy - tc7TopBeforeUnpin).abs(),
        lessThan(32.0),
      );

      // 3) 结束后生成完整正文，展开/收起针脚行不应把列表拉到底部，且针脚行保持在原视口位置。
      final finishedMsg = ChatMessage(
        id: 'a-anchor',
        conversationId: 'c-anchor',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: [
          ...seq10.message.parts,
          TextPart(
            text: List.generate(
              18,
              (i) => '这是最终汇总回答的第 $i 段内容，用来撑开底部高度。',
            ).join('\n\n'),
          ),
        ],
        createdAt: baseTime,
      );
      messagesNotifier.value = [...history, finishedMsg];
      await pumpAnim(25);
      // 回到针脚行可见区域。
      final stitchFinder = find.byKey(const ValueKey('turn-stitch-toggle'));
      for (var guard = 0; guard < 10; guard++) {
        if (stitchFinder.evaluate().isNotEmpty) {
          final dy = tester.getCenter(stitchFinder).dy;
          if (dy >= 100 && dy <= 500) break;
          await tester.drag(scrollFinder, Offset(0, dy > 500 ? -200 : 200));
        } else {
          await tester.drag(scrollFinder, const Offset(0, 220));
        }
        await pumpAnim(12);
      }
      final stitchTopBefore = tester.getTopLeft(stitchFinder).dy;
      final extentAfterBefore = pos().extentAfter;

      await tester.tap(stitchFinder);
      await pumpAnim(45);
      // 展开针脚行后，列表不会滚到底部，且针脚行锚点留在原处附近。
      expect(pos().extentAfter, greaterThan(extentAfterBefore + 50));
      expect(
        (tester.getTopLeft(stitchFinder).dy - stitchTopBefore).abs(),
        lessThan(24.0),
      );

      // 再次点击针脚行收起，同样不自动跳到底部。
      await tester.tap(stitchFinder);
      await pumpAnim(45);
      expect(
        (tester.getTopLeft(stitchFinder).dy - stitchTopBefore).abs(),
        lessThan(24.0),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('前台仅渲染 2 步后后台完成多步工具调用：返回应用展开操作步骤显示全部步骤（含未收完立即点击与浅深主题）', (
      tester,
    ) async {
      ({ChatMessage message, Map<String, ToolCallRecord> records})
      buildMainScreenRun({
        required String messageId,
        required int toolCount,
        required bool streaming,
        String? finalAnswer,
      }) {
        final parts = <MessagePart>[];
        final records = <String, ToolCallRecord>{};
        for (var i = 0; i < toolCount; i++) {
          final id = '$messageId-tc-$i';
          parts.add(ToolCallPart(toolCallId: id));
          final toolName = switch (i) {
            0 => 'list_apps',
            1 => 'open_app',
            2 => 'capture_screen',
            _ => 'perform_gestures',
          };
          final args = switch (toolName) {
            'list_apps' => const <String, dynamic>{'query': '哔哩哔哩'},
            'open_app' => const <String, dynamic>{
              'packageName': 'tv.danmaku.bili',
            },
            'capture_screen' => const <String, dynamic>{},
            _ => <String, dynamic>{
              'packageName': 'tv.danmaku.bili',
              'description': '第 $i 步滑动浏览评论区',
              'actions': const <Object>[],
            },
          };
          records[id] = makeRecord(
            id: id,
            toolName: toolName,
            arguments: args,
            result: '{"step":$i,"ok":true}',
            startedAt: baseTime.add(Duration(seconds: i * 3)),
            finishedAt: baseTime.add(Duration(seconds: i * 3 + 1)),
          );
        }
        if (finalAnswer != null) {
          parts.add(TextPart(text: finalAnswer));
        }
        return (
          message: ChatMessage(
            id: messageId,
            conversationId: 'c-bg-resume',
            role: ChatRole.assistant,
            status: streaming
                ? MessageStatus.streaming
                : MessageStatus.completed,
            modelLabel: '相月',
            parts: parts,
            createdAt: baseTime,
          ),
          records: records,
        );
      }

      for (final dark in const [false, true]) {
        for (final expandImmediately in const [false, true]) {
          tester.view.physicalSize = const Size(390, 960);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final msgId = 'a-bg-$dark-$expandImmediately';
          final userMsg = ChatMessage(
            id: 'u-bg-$dark-$expandImmediately',
            conversationId: 'c-bg-resume-$dark-$expandImmediately',
            role: ChatRole.user,
            status: MessageStatus.completed,
            parts: const [TextPart(text: '主屏操控打开B站看看评论区')],
            createdAt: baseTime,
          );

          // 1) 前台仅执行 2 步（list_apps + open_app），随后切往外部应用不再刷帧。
          final fg2 = buildMainScreenRun(
            messageId: msgId,
            toolCount: 2,
            streaming: true,
          );
          final allRecords = Map<String, ToolCallRecord>.of(fg2.records);
          final messagesNotifier = ValueNotifier<List<ChatMessage>>([
            userMsg,
            fg2.message,
          ]);
          final generatingNotifier = ValueNotifier<bool>(true);
          addTearDown(messagesNotifier.dispose);
          addTearDown(generatingNotifier.dispose);

          await tester.pumpWidget(
            ProviderScope(
              key: ValueKey('bg-scope-$dark-$expandImmediately'),
              overrides: [
                toolCallRepositoryProvider.overrideWith(
                  (_) => _MemoryToolCalls(allRecords),
                ),
                applicationNamesProvider.overrideWith(
                  (_) async => const {'tv.danmaku.bili': '哔哩哔哩'},
                ),
              ],
              child: MaterialApp(
                theme: dark ? AppTheme.dark() : AppTheme.light(),
                home: Scaffold(
                  body: ListenableBuilder(
                    listenable: Listenable.merge([
                      messagesNotifier,
                      generatingNotifier,
                    ]),
                    builder: (_, _) => ChatTranscript(
                      key: ValueKey('bg-transcript-$dark-$expandImmediately'),
                      conversationId: 'c-bg-resume-$dark-$expandImmediately',
                      messages: messagesNotifier.value,
                      isGenerating: generatingNotifier.value,
                      topPadding: 16,
                      bottomPadding: 16,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 80));
          expect(find.byKey(ValueKey('tool-card-$msgId-tc-0')), findsOneWidget);
          expect(find.byKey(ValueKey('tool-card-$msgId-tc-1')), findsOneWidget);

          // 2) 后台连续完成剩余 12 步（共 14 步）并结束回复，用户切回应用后首帧直接收到终态消息。
          final bgDone14 = buildMainScreenRun(
            messageId: msgId,
            toolCount: 14,
            streaming: false,
            finalAnswer: '已浏览完评论区，大家主要在讨论 AI 工具趋势。',
          );
          allRecords.addAll(bgDone14.records);
          messagesNotifier.value = [userMsg, bgDone14.message];
          generatingNotifier.value = false;

          if (expandImmediately) {
            // 返回应用后 80ms（前 2 步退场动画尚未结束）立刻点开针脚行。
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 80));
          } else {
            // 等待前 2 步退场收起与珠子落地后点开针脚行。
            await tester.pumpAndSettle();
          }

          final overlay = tester.widget<TurnBeadFlightOverlay>(
            find.byType(TurnBeadFlightOverlay),
          );
          // 仅上一帧真实挂载在窗口内的 2 步应触发珠子飞行，后台新增的 12 步不凭空起飞。
          expect(overlay.controller.debugSpawnedCount, 2);

          final stitchToggle = find.byKey(const ValueKey('turn-stitch-toggle'));
          expect(stitchToggle, findsOneWidget);
          await tester.tap(stitchToggle);
          await tester.pumpAndSettle();

          // 展开历史面板内必须完整包含全部 14 步工具卡，而不是只剩前 2 步。
          final historyPanel = find.byKey(const ValueKey('turn-history-panel'));
          expect(historyPanel, findsOneWidget);
          final cardsInHistory = find.descendant(
            of: historyPanel,
            matching: find.byType(ToolCard),
          );
          expect(
            cardsInHistory,
            findsNWidgets(14),
            reason: 'dark=$dark immediate=$expandImmediately 展开后应显示全部 14 步',
          );
          for (var i = 0; i < 14; i++) {
            expect(
              find.descendant(
                of: historyPanel,
                matching: find.byKey(ValueKey('tool-card-$msgId-tc-$i')),
              ),
              findsOneWidget,
              reason: '步骤 $i 不应滞留在 _animatingFoldIds 导致缺失',
            );
          }
          expect(overlay.controller.hasActiveBeads, isFalse);
          expect(overlay.controller.debugTickerActive, isFalse);
          expect(tester.takeException(), isNull);
        }
      }
    });

    testWidgets('边界：运行中单帧从 2 步批量跳至 12 步时，展开已收起针脚行显示全部已折叠步骤且窗口仅保留 W 条', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final userMsg = ChatMessage(
        id: 'u-jump',
        conversationId: 'c-jump',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '批量执行检查')],
        createdAt: baseTime,
      );
      final seq2 = buildStepSequence(
        stepCount: 2,
        streaming: true,
        messageId: 'a-jump',
      );
      final allRecords = Map<String, ToolCallRecord>.of(seq2.records);
      final messagesNotifier = ValueNotifier<List<ChatMessage>>([
        userMsg,
        seq2.message,
      ]);
      addTearDown(messagesNotifier.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            toolCallRepositoryProvider.overrideWith(
              (_) => _MemoryToolCalls(allRecords),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: ValueListenableBuilder<List<ChatMessage>>(
                valueListenable: messagesNotifier,
                builder: (_, msgs, _) => ChatTranscript(
                  conversationId: 'c-jump',
                  messages: msgs,
                  isGenerating: true,
                  windowSize: 4,
                  topPadding: 16,
                  bottomPadding: 16,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 60));

      // 单帧从 2 步跳至 12 步（W=4 -> 前 8 条进入针脚行，后 4 条留在窗口）。
      final seq12 = buildStepSequence(
        stepCount: 12,
        streaming: true,
        messageId: 'a-jump',
      );
      allRecords.addAll(seq12.records);
      messagesNotifier.value = [userMsg, seq12.message];
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(find.text('已收起 8 条'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('turn-stitch-toggle')));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      final historyPanel = find.byKey(const ValueKey('turn-history-panel'));
      expect(historyPanel, findsOneWidget);
      final historyCount =
          find
              .descendant(
                of: historyPanel,
                matching: find.byType(ProcessThinkingRow),
              )
              .evaluate()
              .length +
          find
              .descendant(of: historyPanel, matching: find.byType(ToolCard))
              .evaluate()
              .length;
      expect(historyCount, 8);
      expect(tester.takeException(), isNull);
    });

    testWidgets('原生搜索与思考混合的长回复重进会话仍走回合编排针脚行，不退化为平铺分片', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final longAnswer = '新模型有三个时间点：\n\n${'这是完整的中文分析结论段落，用于触发长文本阈值。' * 60}';
      final userMsg = ChatMessage(
        id: 'u-ns-long',
        conversationId: 'c-ns-long',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '搜搜最近动态')],
        createdAt: baseTime,
      );
      final assistantMsg = ChatMessage(
        id: 'a-ns-long',
        conversationId: 'c-ns-long',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        modelLabel: 'gpt-6.2-astra',
        thinkingDurationMs: 25000,
        parts: [
          const ReasoningPart(
            publicText: '**梳理检索方向**\n先搜索近期发布记录与官网新闻。',
            durationMs: 1200,
          ),
          const ProviderPart(
            partId: 'provider_0',
            protocol: 'openai_responses',
            modelId: 'gpt-6.2-astra',
            data: {
              'kind': 'native_web_search',
              'status': 'completed',
              'action': 'search',
              'queries': ['latest release news'],
            },
          ),
          const ProviderPart(
            partId: 'provider_1',
            protocol: 'openai_responses',
            modelId: 'gpt-6.2-astra',
            data: {
              'kind': 'native_web_search',
              'status': 'completed',
              'action': 'open_page',
              'url': 'https://example.com/news',
              'sources': [
                {'url': 'https://example.com/news', 'title': 'Release News'},
              ],
            },
          ),
          const ReasoningPart(
            publicText: '**汇总时间线**\n交叉核对三处公告内容后整理回答。',
            durationMs: 22400,
          ),
          TextPart(text: longAnswer),
        ],
        createdAt: baseTime,
      );

      for (final theme in [AppTheme.light(), AppTheme.dark()]) {
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(theme.brightness),
            theme: theme,
            home: Scaffold(
              body: ChatTranscript(
                conversationId: 'c-ns-long-${theme.brightness.name}',
                messages: [userMsg, assistantMsg],
                isGenerating: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 必须走 MessageBubble + TurnStitchRow，绝不落入纯思考平铺分片。
        expect(find.byType(MessageActivitySlice), findsNothing);
        expect(find.byType(ThinkingPanel), findsNothing);
        expect(find.byType(TurnStitchRow), findsOneWidget);
        expect(find.text('搜索 1 次 · 抓取 1 个网页'), findsOneWidget);
        expect(find.textContaining('新模型有三个时间点'), findsOneWidget);

        // 展开顶部针脚行可看到全部思考行与原生搜索卡片，并可再次收起。
        await tester.drag(find.byType(CustomScrollView), const Offset(0, 1500));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('turn-stitch-toggle')));
        await tester.pumpAndSettle();
        expect(find.byType(ProcessThinkingRow), findsNWidgets(2));
        expect(find.byType(NativeWebSearchCard), findsNWidgets(2));
        expect(find.text('收起过程'), findsOneWidget);

        await tester.ensureVisible(find.text('收起过程'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('收起过程'));
        await tester.pumpAndSettle();
        expect(find.byType(NativeWebSearchCard), findsNothing);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('无思考的原生搜索流式全过程保持巧月三态动效、钉住交互与正文不丢卡', (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      ProviderPart makeSearch(
        int idx, {
        String status = 'completed',
        String action = 'search',
      }) => ProviderPart(
        partId: 'provider_$idx',
        protocol: 'openai_responses',
        modelId: 'gpt-6.2-astra',
        data: {
          'kind': 'native_web_search',
          'status': status,
          'action': action,
          if (action == 'search') 'queries': ['query $idx'],
          if (action == 'open_page') 'url': 'https://example.com/p$idx',
          if (status == 'completed')
            'sources': [
              {'url': 'https://example.com/s$idx', 'title': 'Source $idx'},
            ],
        },
      );

      final userMsg = ChatMessage(
        id: 'u-ns-live',
        conversationId: 'c-ns-live',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '查一下资料')],
        createdAt: baseTime,
      );
      final messagesNotifier = ValueNotifier<List<ChatMessage>>([
        userMsg,
        ChatMessage(
          id: 'a-ns-live',
          conversationId: 'c-ns-live',
          role: ChatRole.assistant,
          status: MessageStatus.streaming,
          modelLabel: 'gpt-6.2-astra',
          parts: [makeSearch(0, status: 'searching')],
          createdAt: baseTime,
        ),
      ]);
      final generatingNotifier = ValueNotifier<bool>(true);
      addTearDown(messagesNotifier.dispose);
      addTearDown(generatingNotifier.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ValueListenableBuilder<List<ChatMessage>>(
              valueListenable: messagesNotifier,
              builder: (_, msgs, _) => ValueListenableBuilder<bool>(
                valueListenable: generatingNotifier,
                builder: (_, generating, _) => ChatTranscript(
                  conversationId: 'c-ns-live',
                  messages: msgs,
                  isGenerating: generating,
                  windowSize: 3,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 60));

      // 1) 运行中抬升为 CARD_ON 卡片并展示微光状态。
      final liveCard = tester.widget<NativeWebSearchCard>(
        find.byType(NativeWebSearchCard),
      );
      expect(liveCard.isActive, isTrue);
      expect(liveCard.displayMode, ToolCardDisplayMode.windowPreview);
      expect(find.text('搜索中…'), findsOneWidget);

      // 2) 搜索完成转入窗口平铺预览（CARD_FLAT），点按标题可钉住展开（windowPinned）。
      messagesNotifier.value = [
        userMsg,
        ChatMessage(
          id: 'a-ns-live',
          conversationId: 'c-ns-live',
          role: ChatRole.assistant,
          status: MessageStatus.streaming,
          modelLabel: 'gpt-6.2-astra',
          parts: [makeSearch(0), makeSearch(1)],
          createdAt: baseTime,
        ),
      ];
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Source 0'), findsOneWidget);

      await tester.tap(find.text('query 0').first);
      await tester.pump(const Duration(milliseconds: 200));
      final pinnedCard = tester
          .widgetList<NativeWebSearchCard>(find.byType(NativeWebSearchCard))
          .first;
      expect(pinnedCard.displayMode, ToolCardDisplayMode.windowPinned);

      // 再次点按取消钉住。
      await tester.tap(find.text('query 0').first);
      await tester.pump(const Duration(milliseconds: 200));

      // 3) 超过窗口容量 W=3 并开始流出正文（无思考块）：不得切入纯文本分片吞掉搜索卡。
      messagesNotifier.value = [
        userMsg,
        ChatMessage(
          id: 'a-ns-live',
          conversationId: 'c-ns-live',
          role: ChatRole.assistant,
          status: MessageStatus.streaming,
          modelLabel: 'gpt-6.2-astra',
          parts: [
            makeSearch(0),
            makeSearch(1),
            makeSearch(2),
            makeSearch(3),
            const TextPart(text: '这是流式写出的回答正文。'),
          ],
          createdAt: baseTime,
        ),
      ];
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(find.byType(MessageBubble), findsAtLeastNWidgets(2));
      expect(find.byType(TurnStitchRow), findsOneWidget);
      expect(find.text('已收起 1 条'), findsOneWidget);
      expect(find.textContaining('这是流式写出的回答正文'), findsOneWidget);

      // 4) 回合结束：所有原生搜索步骤收进顶部针脚行，正文清晰保留。
      generatingNotifier.value = false;
      messagesNotifier.value = [
        userMsg,
        ChatMessage(
          id: 'a-ns-live',
          conversationId: 'c-ns-live',
          role: ChatRole.assistant,
          status: MessageStatus.completed,
          modelLabel: 'gpt-6.2-astra',
          parts: [
            makeSearch(0),
            makeSearch(1),
            makeSearch(2),
            makeSearch(3),
            const TextPart(text: '这是最终整理好的回答正文。'),
          ],
          createdAt: baseTime,
        ),
      ];
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(find.byType(TurnStitchRow), findsOneWidget);
      expect(find.text('搜索 4 次'), findsOneWidget);
      expect(find.byType(NativeWebSearchCard), findsNothing);
      expect(find.textContaining('这是最终整理好的回答正文'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('原生搜索编排边界：尾部引用块归位、非流式遗留 searching 收口、重复 partId 去重', () {
      // 1) Gemini / OpenRouter 风格：正文后追加已完成的引用/grounding 块，正文不得被吞进针脚行。
      final trailingCitationsMsg = ChatMessage(
        id: 'm-tail-cite',
        conversationId: 'c-edge',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [
          TextPart(text: '这是基于联网检索整理出的完整回答。'),
          ProviderPart(
            partId: 'provider_0',
            protocol: 'google_generative_ai',
            modelId: 'gemini-2.5-pro',
            data: {
              'kind': 'native_web_search',
              'status': 'completed',
              'action': 'search',
              'queries': ['gemini grounding'],
              'sources': [
                {'url': 'https://ai.google.dev', 'title': 'Google AI'},
              ],
            },
          ),
        ],
        createdAt: baseTime,
      );
      final compiledTail = compileTurnChoreography(
        message: trailingCitationsMsg,
        isRunning: false,
        isError: false,
        showEndActions: true,
      );
      expect(compiledTail.hasProcess, isTrue);
      expect(compiledTail.finalAnswer, '这是基于联网检索整理出的完整回答。');
      expect(compiledTail.steps, hasLength(1));
      expect(compiledTail.steps.single, isA<NativeWebSearchChoreographyRow>());
      expect(compiledTail.isTurnSettled, isTrue);
      expect(compiledTail.foldCount, 1);

      // 2) 非流式终态下若遗留 status=searching 快照，不应卡死 isTurnSettled 导致永不折叠。
      final staleSearchingMsg = ChatMessage(
        id: 'm-stale-ns',
        conversationId: 'c-edge',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [
          ProviderPart(
            partId: 'provider_0',
            protocol: 'openai_responses',
            modelId: 'gpt-6.2-astra',
            data: {
              'kind': 'native_web_search',
              'status': 'searching',
              'action': 'search',
              'queries': ['stale search'],
            },
          ),
          TextPart(text: '回答已落库。'),
        ],
        createdAt: baseTime,
      );
      final compiledStale = compileTurnChoreography(
        message: staleSearchingMsg,
        isRunning: false,
        isError: false,
        showEndActions: true,
      );
      expect(compiledStale.isTurnSettled, isTrue);
      expect(compiledStale.steps.single.isActive, isFalse);
      expect(compiledStale.foldCount, 1);

      // 3) 合并多子轮后出现相同 partId 的原生搜索块，stableId 必须唯一避免重复 Key。
      final duplicatePartIdMsg = ChatMessage(
        id: 'm-dup-ns',
        conversationId: 'c-edge',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [
          ProviderPart(
            partId: 'provider_0',
            protocol: 'openai_responses',
            modelId: 'gpt-6.2-astra',
            data: {
              'kind': 'native_web_search',
              'status': 'completed',
              'action': 'search',
              'queries': ['first'],
            },
          ),
          ProviderPart(
            partId: 'provider_0',
            protocol: 'openai_responses',
            modelId: 'gpt-6.2-astra',
            data: {
              'kind': 'native_web_search',
              'status': 'completed',
              'action': 'open_page',
              'url': 'https://example.com',
            },
          ),
          TextPart(text: '完成。'),
        ],
        createdAt: baseTime,
      );
      final compiledDup = compileTurnChoreography(
        message: duplicatePartIdMsg,
        isRunning: false,
        isError: false,
        showEndActions: true,
      );
      expect(compiledDup.steps, hasLength(2));
      expect(
        compiledDup.steps[0].stableId,
        isNot(compiledDup.steps[1].stableId),
      );
      expect(compiledDup.summaryText, '搜索 1 次 · 抓取 1 个网页');
    });
  });
}
