import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/app_elastic_switch.dart';
import 'package:phase/data/models/mcp_server_profile.dart';
import 'package:phase/data/repositories/mcp_server_repository.dart';
import 'package:phase/features/assistants/assistant_extension_sheets.dart';
import 'package:phase/features/mcp/mcp_edit_page.dart';
import 'package:phase/features/mcp/mcp_servers_page.dart';

import '../tools/tool_loop_harness.dart';
import 'mcp_memory_transport.dart';

void main() {
  Future<void> scrollFormTo(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      150,
      scrollable: find
          .descendant(
            of: find.byType(ListView).last,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  for (final size in [const Size(320, 640), const Size(640, 360)]) {
    testWidgets('MCP 表单 $size / 2x 字号，取消不保存，提交后可编辑', (tester) async {
      late ToolLoopHarness h;
      await tester.runAsync(() async {
        h = await ToolLoopHarness.create();
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      final router = GoRouter(
        initialLocation: '/mcp',
        routes: [
          GoRoute(
            path: '/mcp',
            pageBuilder: (context, state) =>
                MaterialPage(key: state.pageKey, child: const McpServersPage()),
          ),
          GoRoute(
            path: '/new',
            pageBuilder: (context, state) =>
                MaterialPage(key: state.pageKey, child: const McpEditPage()),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: MaterialApp.router(
            routerConfig: router,
            theme: AppTheme.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      router.push('/new');
      await tester.pumpAndSettle();
      await scrollFormTo(tester, find.byKey(const ValueKey('mcp-name')));
      await tester.enterText(find.byKey(const ValueKey('mcp-name')), '草稿');
      router.pop();
      await tester.pumpAndSettle();
      final repository = await h.container.read(
        mcpServerRepositoryProvider.future,
      );
      expect(await repository.list(), isEmpty);
      router.push('/new');
      await tester.pumpAndSettle();
      await scrollFormTo(tester, find.byKey(const ValueKey('mcp-name')));
      await tester.enterText(find.byKey(const ValueKey('mcp-name')), '样本服务');
      await scrollFormTo(tester, find.byKey(const ValueKey('mcp-endpoint')));
      await tester.enterText(
        find.byKey(const ValueKey('mcp-endpoint')),
        'https://mcp.test/mcp',
      );
      await tester.tap(find.byKey(const ValueKey('mcp-save')));
      await tester.pumpAndSettle();
      expect((await repository.list()).single.profile.name, '样本服务');
      expect(find.text('样本服务'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('第三方工具默认关闭，选择底板取消保留原值，保存后生效且不出现执行策略', (tester) async {
    late ToolLoopHarness h;
    await tester.runAsync(() async {
      h = await ToolLoopHarness.create();
    });
    final repository = await h.container.read(
      mcpServerRepositoryProvider.future,
    );
    final fixture = McpMemoryTransport();
    final profile = await repository.save(fixture.profile());
    final tool = mcpToolSnapshot(profile, fixture.tool());
    await repository.saveCatalog(profile, [tool], '2025-06-18');
    var names = <String>{};
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  final next = await showAssistantMcpSheet(
                    context,
                    initialServerIds: names,
                  );
                  if (next != null) names = next;
                },
                child: const Text('打开 MCP 选择'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 取消关闭不改原值。
    await tester.tap(find.text('打开 MCP 选择'));
    await tester.pumpAndSettle();
    final row = find.byKey(ValueKey('mcp-enable-${profile.id}'));
    expect(
      tester
          .widget<AppElasticSwitch>(
            find.descendant(of: row, matching: find.byType(AppElasticSwitch)),
          )
          .value,
      isFalse,
    );
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(names, isEmpty);

    // 勾选后点保存生效，且不出现执行策略。
    await tester.tap(find.text('打开 MCP 选择'));
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('执行策略'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('assistant-mcp-save')));
    await tester.pumpAndSettle();
    expect(names, {profile.id});
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
