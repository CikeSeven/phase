import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/features/browser/workbench/workbench_controller.dart';
import 'package:phase/features/browser/workbench/workbench_models.dart';
import 'package:phase/features/browser/workbench/workbench_operation_overlay.dart';
import 'package:phase/features/browser/workbench/workbench_panel.dart';
import 'package:phase/features/execution/execution_controller.dart';
import 'package:phase/features/execution/task_activity.dart';
import 'package:phase/features/workspace/terminal/terminal_backend.dart';
import 'package:phase/features/workspace/terminal/terminal_session_controller.dart';

class _TrackingTerminalBackend implements TerminalBackend {
  _TrackingTerminalBackend();

  @override
  TerminalBackendKind get kind => TerminalBackendKind.ubuntu;
  @override
  String get label => 'Ubuntu';
  @override
  String get initialCwd => '/root';

  int startCount = 0;
  int closeCount = 0;

  @override
  Future<void> start({
    required int rows,
    required int cols,
    required void Function(Uint8List bytes) onOutput,
    required void Function(TerminalExitInfo exit) onExit,
  }) async {
    startCount++;
  }

  @override
  Future<void> write(Uint8List bytes) async {}

  @override
  Future<void> resize(int rows, int cols) async {}

  @override
  Future<void> close() async {
    closeCount++;
  }
}

void main() {
  testWidgets('工作台四入口打开终端、切标签复用会话、关标签销毁 PTY 并支持底部 + 菜单', (tester) async {
    final backends = <_TrackingTerminalBackend>[];
    final container = ProviderContainer(
      overrides: [
        terminalBackendResolverProvider.overrideWithValue(({
          required String sessionId,
          workspace,
        }) async {
          final b = _TrackingTerminalBackend();
          backends.add(b);
          return b;
        }),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: WorkbenchPanel(
              ownerId: 'conv-1',
              conversationTitle: '工作台测试会话',
              onCollapse: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. 首页展示四个入口（浏览器 / 文件管理 / 终端 / 侧问）
    expect(
      find.byKey(const ValueKey('workbench-launcher-browser')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('workbench-launcher-files')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('workbench-launcher-terminal')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('workbench-launcher-sideask')),
      findsOneWidget,
    );

    // 2. 点击「终端」创建终端标签并启动后端
    await tester.tap(find.byKey(const ValueKey('workbench-launcher-terminal')));
    await tester.pumpAndSettle();

    expect(backends.length, 1);
    expect(backends.first.startCount, 1);
    expect(backends.first.closeCount, 0);
    final termTabId = container
        .read(workbenchControllerProvider)['conv-1']!
        .activeTab!
        .id;

    // 3. 点底部「+」按钮确认四项菜单存在，并新建一个浏览器标签切走
    await tester.tap(find.byKey(const ValueKey('workbench-add-tab-button')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('workbench-new-tab-terminal')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('workbench-new-tab-browser')));
    await tester.pumpAndSettle();

    // 切走标签不应终止 PTY
    expect(backends.first.closeCount, 0);

    // 4. 切回终端标签应复用同一 PTY 会话，不重新创建
    await tester.tap(find.byKey(ValueKey('workbench-tab-$termTabId')));
    await tester.pumpAndSettle();
    expect(backends.length, 1);
    expect(backends.first.closeCount, 0);

    // 5. 关闭终端标签应显式终止 PTY
    await tester.tap(find.byKey(ValueKey('workbench-close-$termTabId')));
    await tester.pumpAndSettle();
    expect(backends.first.closeCount, 1);
  });

  testWidgets('其他会话的 wait_for_user 不会串入当前会话工作台', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    // 模拟另一个会话（conv-other）触发外部 wait_for_user
    final execNotifier = container.read(executionControllerProvider.notifier);
    execNotifier.state = execNotifier.state.copyWith(
      userAction: const UserActionRequest(
        runId: 'run-other',
        toolCallId: 'call-other',
        prompt: '其他会话的验证码提示',
        conversationId: 'conv-other',
      ),
    );
    container
        .read(workbenchControllerProvider.notifier)
        .debugSetOwnerState(
          'conv-current',
          const OwnerWorkbenchState(
            ownerId: 'conv-current',
            activeTabId: 'tab-b1',
            tabs: [
              WorkbenchTab(
                id: 'tab-b1',
                kind: WorkbenchTabKind.browser,
                title: 'Example',
                url: 'https://example.com',
              ),
            ],
          ),
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: WorkbenchPanel(
              ownerId: 'conv-current',
              viewportBuilder: (_, _, _) => const SizedBox.expand(),
              onCollapse: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('其他会话的验证码提示'), findsNothing);

    // 切换为属于当前会话的 wait_for_user 后应立即显示
    execNotifier.state = execNotifier.state.copyWith(
      userAction: const UserActionRequest(
        runId: 'run-current',
        toolCallId: 'call-current',
        prompt: '当前会话的登录验证',
        conversationId: 'conv-current',
      ),
    );
    await tester.pump();
    expect(find.text('当前会话的登录验证'), findsOneWidget);
  });

  testWidgets('WorkbenchOperationOverlay 暗色模式下激活步骤角标使用高对比度 onAccent', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: ThemeMode.dark,
        home: const Scaffold(
          body: SizedBox(
            width: 360,
            height: 600,
            child: WorkbenchOperationOverlay(
              cue: WorkbenchOperationCue(
                kind: WorkbenchCueKind.click,
                tabId: 't1',
                stepNumber: 3,
                normalizedPoint: Offset(0.5, 0.5),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final badgeText = tester.widget<Text>(find.text('3'));
    final darkQy = AppTheme.dark().extension<QiaoyueColors>()!;
    expect(badgeText.style?.color, darkQy.onAccent);
    expect(badgeText.style?.color, isNot(Colors.white));
  });
}
