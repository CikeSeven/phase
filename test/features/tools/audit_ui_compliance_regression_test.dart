import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/browser/workbench/workbench_action_line_card.dart';
import 'package:phase/features/browser/workbench/workbench_models.dart';
import 'package:phase/features/browser/workbench/workbench_operation_overlay.dart';
import 'package:phase/features/browser/workbench/workbench_tab_bar.dart';
import 'package:phase/features/chat/tool_confirmation_sheet.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_executor.dart';
import 'package:phase/features/workspace/terminal/interactive_terminal_view.dart';
import 'package:phase/features/workspace/terminal/terminal_backend.dart';
import 'package:phase/features/workspace/terminal/terminal_session.dart';

class _NoopTerminalBackend implements TerminalBackend {
  @override
  TerminalBackendKind get kind => TerminalBackendKind.ubuntu;
  @override
  String get label => 'Ubuntu';
  @override
  String get initialCwd => '/root';

  @override
  Future<void> start({
    required int rows,
    required int cols,
    required void Function(Uint8List bytes) onOutput,
    required void Function(TerminalExitInfo exit) onExit,
  }) async {}

  @override
  Future<void> write(Uint8List bytes) async {}

  @override
  Future<void> resize(int rows, int cols) async {}

  @override
  Future<void> close() async {}
}

String _collectAllRenderedText(WidgetTester tester) {
  final buffer = StringBuffer();
  for (final widget in tester.widgetList<Text>(find.byType(Text))) {
    if (widget.data != null) buffer.writeln(widget.data);
    final span = widget.textSpan;
    if (span != null) buffer.writeln(span.toPlainText());
  }
  for (final widget in tester.widgetList<RichText>(find.byType(RichText))) {
    buffer.writeln(widget.text.toPlainText());
  }
  for (final widget in tester.widgetList<EditableText>(
    find.byType(EditableText),
  )) {
    buffer.writeln(widget.controller.text);
  }
  return buffer.toString();
}

void main() {
  group('巧月工具卡片、脱敏与 2× 字体适配审计回归', () {
    testWidgets('http_request 工具卡片与确认底板完整脱敏 URL 查询参数、用户信息与敏感请求头', (
      tester,
    ) async {
      final record = ToolCallRecord(
        id: 'tc-http-1',
        runId: 'run-1',
        assistantMessageId: 'msg-1',
        toolName: 'http_request',
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.ask,
        arguments: {
          'method': 'POST',
          'url': 'https://alice:TOPSECRET_PASS@api.example.com/v1/items?token=TOPSECRET_QUERY&page=2',
          'headers': {
            'Authorization': 'Bearer TOPSECRET_BEARER',
            'X-Api-Key': 'TOPSECRET_APIKEY',
            'Cookie': 'session=TOPSECRET_COOKIE',
            'Accept': 'application/json',
          },
          'body': '{"ok":true}',
        },
        status: ToolCallStatus.awaitingConfirmation,
        createdAt: DateTime.utc(2026, 1, 1),
      );

      // 1. 卡片视图（待确认态默认展开）
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(child: ToolCard(record: record)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final cardText = _collectAllRenderedText(tester);
      expect(cardText, contains('https://api.example.com/v1/items'));
      expect(cardText, isNot(contains('TOPSECRET_PASS')));
      expect(cardText, isNot(contains('TOPSECRET_QUERY')));
      expect(cardText, isNot(contains('TOPSECRET_BEARER')));
      expect(cardText, isNot(contains('TOPSECRET_APIKEY')));
      expect(cardText, isNot(contains('TOPSECRET_COOKIE')));

      // 2. 确认底板（暗色主题）
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: ToolConfirmationSheet(
              request: ToolConfirmationRequest(
                record: record,
                summary: '发起 POST 请求',
                policy: ToolPolicy.ask,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final sheetText = _collectAllRenderedText(tester);
      expect(sheetText, contains('https://api.example.com/v1/items'));
      expect(sheetText, contains('application/json'));
      expect(sheetText, isNot(contains('TOPSECRET_PASS')));
      expect(sheetText, isNot(contains('TOPSECRET_QUERY')));
      expect(sheetText, isNot(contains('TOPSECRET_BEARER')));
      expect(sheetText, isNot(contains('TOPSECRET_APIKEY')));
      expect(sheetText, isNot(contains('TOPSECRET_COOKIE')));
    });

    testWidgets('install_packages 浅色与深色主题渲染结构化依赖卡片，绝不倾倒原始 JSON', (
      tester,
    ) async {
      final record = ToolCallRecord(
        id: 'tc-pkg-1',
        runId: 'run-1',
        assistantMessageId: 'msg-1',
        toolName: 'install_packages',
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.ask,
        arguments: const {},
        status: ToolCallStatus.succeeded,
        result: jsonEncode({
          'profiles': [
            {'id': 'python', 'label': 'Python 3', 'version': '3.12.3'},
            {'id': 'node', 'label': 'Node.js', 'version': '22.1.0'},
          ],
          'outputTail': ['Setting up python3...', 'Done.'],
          'knownEffects': 'RAW_INTERNAL_MARKER_MUST_NOT_LEAK',
        }),
        createdAt: DateTime.utc(2026, 1, 1),
      );

      for (final theme in [AppTheme.light(), AppTheme.dark()]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: SingleChildScrollView(
                child: ToolCard(
                  record: record,
                  displayMode: ToolCardDisplayMode.windowPinned,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final text = _collectAllRenderedText(tester);
        expect(text, contains('Python 3'));
        expect(text, contains('3.12.3'));
        expect(text, contains('Node.js'));
        expect(text, contains('Setting up python3...'));
        expect(text, isNot(contains('RAW_INTERNAL_MARKER_MUST_NOT_LEAK')));
        expect(text, isNot(contains('"profiles"')));
      }
    });

    testWidgets('read_history 与 web_search 失败态均走巧月结构化面板', (tester) async {
      final historyRecord = ToolCallRecord(
        id: 'tc-hist-1',
        runId: 'run-1',
        assistantMessageId: 'msg-1',
        toolName: 'read_history',
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        arguments: const {'sourceId': 'msg-42', 'offset': 0},
        status: ToolCallStatus.succeeded,
        result: jsonEncode({
          'sourceId': 'msg-42',
          'historicalData': true,
          'offset': 0,
          'content': '历史归档正文内容',
          'complete': true,
        }),
        createdAt: DateTime.utc(2026, 1, 1),
      );
      final webFailRecord = ToolCallRecord(
        id: 'tc-web-fail',
        runId: 'run-1',
        assistantMessageId: 'msg-1',
        toolName: 'web_search',
        channel: ExecutionChannel.app,
        defaultPolicy: ToolPolicy.allow,
        arguments: const {
          'queries': ['Flutter 3.29'],
        },
        status: ToolCallStatus.failed,
        result: '搜索接口暂时超时',
        createdAt: DateTime.utc(2026, 1, 1),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ListView(
              children: [
                ToolCard(
                  record: historyRecord,
                  displayMode: ToolCardDisplayMode.windowPinned,
                ),
                ToolCard(
                  record: webFailRecord,
                  displayMode: ToolCardDisplayMode.windowPinned,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final text = _collectAllRenderedText(tester);
      expect(text, contains('历史归档正文内容'));
      expect(text, isNot(contains('"historicalData"')));
      expect(text, contains('搜索接口暂时超时'));
    });

    testWidgets('2.0× 系统字号下 WorkbenchTabBar、操作线卡与终端视图零 RenderFlex 溢出', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(340, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final session = TerminalSession(
        id: 'term-scale-1',
        initialKind: TerminalBackendKind.ubuntu,
        initialLabel: 'Ubuntu',
        initialCwd: '/root',
      );
      addTearDown(session.terminateAndDispose);
      await session.attachAndStart(_NoopTerminalBackend());

      const tabState = OwnerWorkbenchState(
        ownerId: 'conv-scale',
        activeTabId: 'tab-1',
        tabs: [
          WorkbenchTab(
            id: 'tab-1',
            kind: WorkbenchTabKind.browser,
            title: '超长网页标题测试溢出边界',
            url: 'https://example.com',
          ),
          WorkbenchTab(
            id: 'tab-2',
            kind: WorkbenchTabKind.terminal,
            title: 'Ubuntu 终端',
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: AppTheme.dark(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2.0)),
              child: child!,
            ),
            home: Scaffold(
              body: Column(
                children: [
                  Expanded(
                    child: InteractiveTerminalView(
                      session: session,
                      onRestart: () {},
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: WorkbenchActionLineCard(
                      isAwaitingUser: false,
                      collapsed: false,
                      stepCount: 3,
                      steps: [
                        WorkbenchActionStep(
                          id: 's1',
                          stepNumber: 2,
                          label: '打开网页',
                          startedAt: DateTime.now(),
                          durationMs: 420,
                        ),
                        WorkbenchActionStep(
                          id: 's2',
                          stepNumber: 3,
                          label: '点击提交按钮',
                          startedAt: DateTime.now(),
                        ),
                      ],
                      onToggleCollapsed: () {},
                      onStop: () {},
                      onTakeOver: () {},
                      onResume: () {},
                    ),
                  ),
                  WorkbenchTabBar(
                    state: tabState,
                    bottomSafePadding: 0,
                    onSelectTab: (_) {},
                    onCloseTab: (_) {},
                    onCloseOtherTabs: (_) {},
                    onAddTab: (_) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(tester.takeException(), isNull);
    });

    testWidgets('WorkbenchOperationOverlay 静止信号 readPage/scroll 正常渲染且不异常', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: const Scaffold(
            body: Stack(
              children: [
                WorkbenchOperationOverlay(
                  cue: WorkbenchOperationCue(
                    kind: WorkbenchCueKind.readPage,
                    tabId: 'tab-1',
                    stepNumber: 1,
                  ),
                ),
                WorkbenchOperationOverlay(
                  cue: WorkbenchOperationCue(
                    kind: WorkbenchCueKind.scroll,
                    tabId: 'tab-1',
                    stepNumber: 2,
                    normalizedPoint: Offset(0.5, 0.7),
                    normalizedEndPoint: Offset(0.5, 0.2),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        find.byKey(const ValueKey('workbench-overlay-readpage')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('workbench-overlay-scroll')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
