import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/features/chat/chat_transcript.dart';
import 'package:phase/features/chat/turn_bead_flight.dart';
import 'package:phase/features/chat/turn_choreography.dart';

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

class _BeadOverlayHarness extends StatefulWidget {
  const _BeadOverlayHarness({required this.controller, required this.content});

  final TurnBeadFlightController controller;
  final Widget content;

  @override
  State<_BeadOverlayHarness> createState() => _BeadOverlayHarnessState();
}

class _BeadOverlayHarnessState extends State<_BeadOverlayHarness>
    with SingleTickerProviderStateMixin {
  @override
  void initState() {
    super.initState();
    widget.controller.attachTickerProvider(this);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.content,
        TurnBeadFlightOverlay(controller: widget.controller),
      ],
    );
  }
}

void main() {
  final baseTime = DateTime(2026, 12, 8, 18, 0);

  ({ChatMessage message, Map<String, ToolCallRecord> records}) buildTurn({
    required int stepCount,
    required bool streaming,
    String? finalAnswer,
  }) {
    final parts = <MessagePart>[];
    final records = <String, ToolCallRecord>{};
    for (var i = 0; i < stepCount; i++) {
      if (i.isEven) {
        parts.add(
          ReasoningPart(
            publicText: '### 思考 $i\n分析第 $i 步上下文与边界条件。',
            durationMs: 1200,
            startedAt: baseTime.add(Duration(seconds: i * 2)),
          ),
        );
      } else {
        final id = 'tc-$i';
        parts.add(ToolCallPart(toolCallId: id));
        records[id] = ToolCallRecord(
          id: id,
          runId: 'run-bead',
          assistantMessageId: 'a-bead',
          toolName: i == 1 ? 'read_file' : 'shell',
          arguments: i == 1
              ? const {'path': 'lib/main.dart'}
              : const {'command': 'echo ok', 'description': '运行检查'},
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.allow,
          status: ToolCallStatus.succeeded,
          result: 'ok',
          createdAt: baseTime.add(Duration(seconds: i * 2)),
          startedAt: baseTime.add(Duration(seconds: i * 2)),
          finishedAt: baseTime.add(Duration(seconds: i * 2 + 1)),
        );
      }
    }
    if (finalAnswer != null) {
      parts.add(TextPart(text: finalAnswer));
    }
    return (
      message: ChatMessage(
        id: 'a-bead',
        conversationId: 'c-bead',
        role: ChatRole.assistant,
        status: streaming ? MessageStatus.streaming : MessageStatus.completed,
        parts: parts,
        createdAt: baseTime,
        modelLabel: '相月',
      ),
      records: records,
    );
  }

  group('TurnBeadFlight 左侧针脚锚点定位与轨迹测试', () {
    testWidgets('首次消息收起且针脚锚点在左侧时，珠子全程沿左侧直入锚点，绝不飞向中间靠右或从抬头斜穿', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final userMsg = ChatMessage(
        id: 'u-bead-1',
        conversationId: 'c-bead',
        role: ChatRole.user,
        status: MessageStatus.completed,
        parts: const [TextPart(text: '验证首条收起珠子轨迹')],
        createdAt: baseTime,
      );

      final allRecords = <String, ToolCallRecord>{};
      final step4 = buildTurn(stepCount: 4, streaming: true);
      allRecords.addAll(step4.records);

      final messagesNotifier = ValueNotifier<List<ChatMessage>>([
        userMsg,
        step4.message,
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
                  conversationId: 'c-bead',
                  messages: msgs,
                  isGenerating: true,
                  topPadding: 64,
                  bottomPadding: 96,
                  windowSize: 4,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      // 第 5 步进入触发第 1 条（思考，6×6 空心圆）首次收进针脚行，锚点在最左侧（x ≈ 26~29dp）。
      final step5 = buildTurn(stepCount: 5, streaming: true);
      allRecords.addAll(step5.records);
      messagesNotifier.value = [userMsg, step5.message];
      await tester.pump();

      final overlay = tester.widget<TurnBeadFlightOverlay>(
        find.byType(TurnBeadFlightOverlay),
      );
      final beadCtrl = overlay.controller;
      expect(beadCtrl.debugSpawnedCount, 1);

      double prevX = 0.0;
      var sampledCount = 0;
      var sampledBeforeSlotOpen = 0;
      var sampledDuringPop = 0;
      double? popTargetX;

      // 覆盖 0ms ~ 1100ms（含前 424ms 零宽占位期、424~724ms 撑开期与 594~840ms 弹入交接期）。
      for (var elapsedMs = 0; elapsedMs < 1100; elapsedMs += 20) {
        final snapshots = beadCtrl.debugBeadSnapshots;
        if (snapshots.isNotEmpty) {
          final snap = snapshots.single;
          sampledCount++;
          if (elapsedMs < 400) sampledBeforeSlotOpen++;

          // 1) 首帧起即应命中真实单针锚点，而非回退到整行针脚条中心（x ≈ 198dp）。
          expect(
            snap.resolvedFromStitch,
            isTrue,
            reason: '在 ${elapsedMs}ms 时应直接命中真实单针锚点（允许零宽占位）',
          );
          // 2) 目标与实时位置绝不能漂移到屏幕中间靠右（> 50dp）。
          expect(
            snap.target.dx,
            inInclusiveRange(24.0, 34.0),
            reason: '在 ${elapsedMs}ms 时目标 X=${snap.target.dx} 偏离左侧针脚锚点',
          );
          expect(
            snap.position.dx,
            inInclusiveRange(11.0, snap.target.dx + 0.5),
            reason: '在 ${elapsedMs}ms 时珠子 X=${snap.position.dx} 越过目标或跑向中间靠右',
          );
          // 3) 水平坐标应单调推进，绝不在 424ms 槽位撑开瞬间从右侧折返跳回。
          expect(
            snap.position.dx,
            greaterThanOrEqualTo(prevX - 0.5),
            reason: '在 ${elapsedMs}ms 时珠子水平倒退：$prevX -> ${snap.position.dx}',
          );
          prevX = snap.position.dx;
          // 4) 首次展开针脚行时起飞点必须位于针脚下方，沿丝线上行转弯，不从抬头斜穿向下。
          expect(
            snap.start.dy,
            greaterThan(snap.target.dy + 14.0),
            reason:
                '在 ${elapsedMs}ms 时起飞点 Y=${snap.start.dy} 未低于针脚 Y=${snap.target.dy}',
          );
          // 5) 着陆弹入缩放期间（slot 完成后 740~860ms），锚点中心 X 保持稳定不受 scale 偏移。
          if (elapsedMs >= 740 && elapsedMs <= 860) {
            sampledDuringPop++;
            popTargetX ??= snap.target.dx;
            expect(
              snap.target.dx,
              closeTo(popTargetX, 0.25),
              reason: '在 ${elapsedMs}ms 弹入缩放期间锚点坐标发生偏移',
            );
          }
        }
        await tester.pump(const Duration(milliseconds: 20));
      }

      expect(sampledCount, greaterThan(35));
      expect(sampledBeforeSlotOpen, greaterThan(15));
      expect(sampledDuringPop, greaterThan(3));
      expect(beadCtrl.hasActiveBeads, isFalse);
      expect(beadCtrl.debugTickerActive, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('浅色与深色主题下完工 4 步同时收起，4 颗珠子均落在左侧针脚区域且无中间靠右偏移', (tester) async {
      for (final dark in const [false, true]) {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final userMsg = ChatMessage(
          id: 'u-batch-$dark',
          conversationId: 'c-batch-$dark',
          role: ChatRole.user,
          status: MessageStatus.completed,
          parts: const [TextPart(text: '验证完工四步同时收起')],
          createdAt: baseTime,
        );

        final running4 = buildTurn(stepCount: 4, streaming: true);
        final allRecords = Map<String, ToolCallRecord>.from(running4.records);
        final messagesNotifier = ValueNotifier<List<ChatMessage>>([
          userMsg,
          running4.message,
        ]);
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
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              home: Scaffold(
                body: ListenableBuilder(
                  listenable: Listenable.merge([
                    messagesNotifier,
                    generatingNotifier,
                  ]),
                  builder: (_, _) => ChatTranscript(
                    key: ValueKey('transcript-host-$dark'),
                    conversationId: 'c-batch-$dark',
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
        await tester.pump(const Duration(milliseconds: 50));

        final done4 = buildTurn(
          stepCount: 4,
          streaming: false,
          finalAnswer: '全部完成。',
        );
        messagesNotifier.value = [userMsg, done4.message];
        generatingNotifier.value = false;
        await tester.pump();

        final overlay = tester.widget<TurnBeadFlightOverlay>(
          find.byType(TurnBeadFlightOverlay),
        );
        final beadCtrl = overlay.controller;
        expect(beadCtrl.debugSpawnedCount, 4);

        final maxXByStitch = <String, double>{};
        for (var elapsedMs = 0; elapsedMs < 1500; elapsedMs += 25) {
          for (final snap in beadCtrl.debugBeadSnapshots) {
            expect(snap.resolvedFromStitch, isTrue);
            expect(
              snap.position.dx,
              lessThan(90.0),
              reason:
                  'dark=$dark ${snap.stitchId} 在 ${elapsedMs}ms 飞至 X=${snap.position.dx}',
            );
            expect(snap.target.dx, lessThan(90.0));
            final cur = maxXByStitch[snap.stitchId] ?? 0.0;
            if (snap.position.dx > cur) {
              maxXByStitch[snap.stitchId] = snap.position.dx;
            }
          }
          await tester.pump(const Duration(milliseconds: 25));
        }

        expect(maxXByStitch.length, 4);
        expect(beadCtrl.hasActiveBeads, isFalse);
        expect(beadCtrl.debugTickerActive, isFalse);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('异常/边界：单针未挂载时优先兜底到左侧指示针脚或针脚条左缘，绝不取全宽针脚条水平中心', (tester) async {
      tester.view.physicalSize = const Size(390, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = TurnBeadFlightController();
      addTearDown(controller.dispose);

      final stripKey = GlobalKey();
      final cursorKey = GlobalKey();
      final unmountedStitchKey = GlobalKey();
      final showCursor = ValueNotifier<bool>(true);
      addTearDown(showCursor.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: _BeadOverlayHarness(
              controller: controller,
              content: Padding(
                padding: const EdgeInsets.only(left: 26, right: 20, top: 80),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ConstrainedBox(
                      key: stripKey,
                      constraints: const BoxConstraints(minHeight: 10),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: ValueListenableBuilder<bool>(
                          valueListenable: showCursor,
                          builder: (_, visible, _) => Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const SizedBox(width: 18, height: 6),
                              if (visible)
                                SizedBox(key: cursorKey, width: 10, height: 6),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 1) 单针未挂载但指示针脚存在：应落在指示针脚中心 x = 26 + 18 + 5 = 49dp，而非 strip 中心 198dp。
      controller.spawnBatch([
        BeadSpawnRequest(
          turnId: 't-fallback',
          stitchId: 's-missing-1',
          lead: true,
          order: 0,
          globalStart: const Offset(12, 200),
          startKind: BeadStartKind.diamond,
          targetKind: StitchKind.act,
          targetStitchKey: unmountedStitchKey,
          fallbackStripKey: stripKey,
          fallbackCursorKey: cursorKey,
        ),
      ], reduced: false);
      await tester.pump(const Duration(milliseconds: 200));

      final snapCursor = controller.debugBeadSnapshots.single;
      expect(snapCursor.resolvedFromStitch, isFalse);
      expect(snapCursor.target.dx, closeTo(49.0, 0.5));
      expect(snapCursor.position.dx, lessThan(50.0));

      // 2) 连指示针脚也未挂载：应落在针脚条左缘 x = 26dp，绝非整行水平中心 198dp。
      controller.clearAll();
      showCursor.value = false;
      await tester.pump();

      controller.spawnBatch([
        BeadSpawnRequest(
          turnId: 't-fallback',
          stitchId: 's-missing-2',
          lead: true,
          order: 0,
          globalStart: const Offset(12, 200),
          startKind: BeadStartKind.diamond,
          targetKind: StitchKind.act,
          targetStitchKey: unmountedStitchKey,
          fallbackStripKey: stripKey,
          fallbackCursorKey: cursorKey,
        ),
      ], reduced: false);
      await tester.pump(const Duration(milliseconds: 200));

      final snapStripLeft = controller.debugBeadSnapshots.single;
      expect(snapStripLeft.resolvedFromStitch, isFalse);
      expect(snapStripLeft.target.dx, closeTo(26.0, 0.5));
      expect(snapStripLeft.position.dx, lessThan(27.0));

      controller.clearAll();
    });

    testWidgets('异常/边界：单针命中后提前卸载并伴随列表纵向滚动时，锁定水平落点且纵向同步跟随', (tester) async {
      tester.view.physicalSize = const Size(390, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = TurnBeadFlightController();
      addTearDown(controller.dispose);

      final stripKey = GlobalKey();
      final stitchKey = GlobalKey();
      final showStitch = ValueNotifier<bool>(true);
      final topOffset = ValueNotifier<double>(100.0);
      addTearDown(showStitch.dispose);
      addTearDown(topOffset.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: _BeadOverlayHarness(
              controller: controller,
              content: ListenableBuilder(
                listenable: Listenable.merge([showStitch, topOffset]),
                builder: (_, _) => Padding(
                  padding: EdgeInsets.only(
                    left: 26,
                    right: 20,
                    top: topOffset.value,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ConstrainedBox(
                        key: stripKey,
                        constraints: const BoxConstraints(minHeight: 10),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const SizedBox(width: 12, height: 6),
                              if (showStitch.value)
                                SizedBox(key: stitchKey, width: 0, height: 3),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 零宽单针位于 x = 26 + 12 = 38dp，y = 100 + 5 = 105dp。
      controller.spawnBatch([
        BeadSpawnRequest(
          turnId: 't-unmount',
          stitchId: 's-0-0',
          lead: true,
          order: 0,
          globalStart: const Offset(12, 220),
          startKind: BeadStartKind.diamond,
          targetKind: StitchKind.act,
          targetStitchKey: stitchKey,
          fallbackStripKey: stripKey,
        ),
      ], reduced: false);
      await tester.pump(const Duration(milliseconds: 100));

      final before = controller.debugBeadSnapshots.single;
      expect(before.resolvedFromStitch, isTrue);
      expect(before.target.dx, closeTo(38.0, 0.5));
      expect(before.target.dy, closeTo(105.0, 0.5));

      // 模拟单针提前落定卸载，同时针脚行向上滚动 30dp。
      showStitch.value = false;
      topOffset.value = 70.0;
      await tester.pump(const Duration(milliseconds: 50));

      final after = controller.debugBeadSnapshots.single;
      expect(after.target.dx, closeTo(38.0, 0.5));
      expect(after.target.dy, closeTo(75.0, 0.5));

      controller.clearAll();
    });
  });
}
