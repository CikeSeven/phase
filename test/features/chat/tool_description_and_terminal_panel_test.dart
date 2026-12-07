import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/features/chat/tool_confirmation_sheet.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_executor.dart';

void main() {
  ToolCallRecord makeRecord({
    String id = 'tool-1',
    String toolName = 'shell',
    ToolCallStatus status = ToolCallStatus.succeeded,
    Map<String, dynamic> arguments = const {'command': 'echo hello'},
    String? result,
    List<String> artifacts = const [],
    ToolSource? source,
    ExecutionChannel channel = ExecutionChannel.app,
  }) => ToolCallRecord(
    id: id,
    runId: 'run-1',
    assistantMessageId: 'msg-1',
    toolName: toolName,
    arguments: arguments,
    result: result,
    artifacts: artifacts,
    source: source,
    channel: channel,
    defaultPolicy: ToolPolicy.ask,
    status: status,
    createdAt: DateTime(2026, 12, 7, 10),
  );

  Widget wrapCard(
    Widget child, {
    bool dark = false,
    double trailingSpace = 0,
  }) => MaterialApp(
    theme: dark ? AppTheme.dark() : AppTheme.light(),
    builder: (context, inner) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: true),
      child: inner!,
    ),
    home: Scaffold(
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          child,
          if (trailingSpace > 0) SizedBox(height: trailingSpace),
        ],
      ),
    ),
  );

  group('工具卡片 description 收起与展开展示', () {
    testWidgets('shell 传入 description 时收起态仅展示目的，展开后再显示具体命令', (tester) async {
      final record = makeRecord(
        toolName: 'shell',
        arguments: const {
          'command': 'flutter test test/features/tools/',
          'description': '运行工具模块单元测试',
          'cwd': '/workspace/phase',
        },
        result: jsonEncode({
          'stdout': 'All tests passed!\n',
          'stderr': '',
          'exitCode': 0,
        }),
      );

      await tester.pumpWidget(wrapCard(ToolCard(record: record)));
      await tester.pumpAndSettle();

      // 收起状态：展示 description，不重复展示「执行命令」与 $ command。
      expect(
        find.byKey(ValueKey('tool-description-${record.id}')),
        findsOneWidget,
      );
      expect(find.text('运行工具模块单元测试'), findsOneWidget);
      expect(find.text('执行命令'), findsNothing);
      expect(find.byKey(ValueKey('tool-detail-${record.id}')), findsNothing);
      expect(
        find.textContaining('flutter test test/features/tools/'),
        findsNothing,
      );

      // 展开后：头部保持目的，下方终端面板显示完整命令与输出。
      await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
      await tester.pumpAndSettle();

      expect(find.text('运行工具模块单元测试'), findsOneWidget);
      expect(
        find.byKey(ValueKey('tool-arguments-${record.id}')),
        findsOneWidget,
      );
      expect(
        find.textContaining('flutter test test/features/tools/'),
        findsOneWidget,
      );
      expect(find.text('All tests passed!\n'), findsOneWidget);
    });

    testWidgets('未传或空 description 时回退原有「工具名 + 摘要」格式', (tester) async {
      for (final args in const [
        {'command': 'git status'},
        {'command': 'git status', 'description': '   '},
      ]) {
        final record = makeRecord(
          toolName: 'shell',
          arguments: args,
          result: jsonEncode({'stdout': 'clean', 'stderr': '', 'exitCode': 0}),
        );
        await tester.pumpWidget(wrapCard(ToolCard(record: record)));
        await tester.pumpAndSettle();

        expect(find.text('执行命令'), findsOneWidget);
        expect(find.text(r'$ git status'), findsOneWidget);
        expect(
          find.byKey(ValueKey('tool-description-${record.id}')),
          findsNothing,
        );
      }
    });

    testWidgets('web_search 传入 description 时收起展示目的，展开展示原始检索词', (tester) async {
      final record = makeRecord(
        toolName: 'web_search',
        arguments: const {
          'queries': ['Flutter ScrollController jumpTo maxScrollExtent'],
          'description': '检索滚动到底部的官方做法',
        },
        result: jsonEncode({
          'kind': 'web_search',
          'provider': 'tavily',
          'retrievedAt': '2026-12-07T01:00:00.000Z',
          'queries': ['Flutter ScrollController jumpTo maxScrollExtent'],
          'sources': [
            {
              'title': 'ScrollController class',
              'url': 'https://api.flutter.dev/flutter/widgets/ScrollController-class.html',
              'snippet': 'Controls a scrollable widget.',
            },
          ],
          'answers': [],
          'truncated': false,
        }),
      );

      await tester.pumpWidget(wrapCard(ToolCard(record: record)));
      await tester.pumpAndSettle();

      expect(find.text('检索滚动到底部的官方做法'), findsOneWidget);
      expect(find.text('搜索网页'), findsNothing);

      await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
      await tester.pumpAndSettle();

      expect(
        find.text('Flutter ScrollController jumpTo maxScrollExtent'),
        findsOneWidget,
      );
      expect(find.text('ScrollController class'), findsOneWidget);
    });

    testWidgets('MCP 工具自带 description 参数时不被误当成内置调用目的', (tester) async {
      final record = makeRecord(
        toolName: 'mcp_create_issue',
        source: const ToolSource(
          kind: ToolSourceKind.mcp,
          id: 'github',
          originalName: 'create_issue',
          definitionRevision: '1',
        ),
        arguments: const {'title': 'Bug', 'description': 'Issue 正文'},
        result: '{"ok":true}',
      );

      await tester.pumpWidget(wrapCard(ToolCard(record: record)));
      await tester.pumpAndSettle();

      expect(find.text('create_issue'), findsOneWidget);
      expect(
        find.byKey(ValueKey('tool-description-${record.id}')),
        findsNothing,
      );
    });
  });

  group('命令工具展开面板：输入完整展示 + 输出独立滚动且默认滚底', () {
    testWidgets('长命令输入部分完全展示不被截断，输出部分在下半区可滚动并默认滚到最底部', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final longCommand = List.generate(
        18,
        (i) => 'echo "command-step-$i"',
      ).join(' && \\\n  ');
      final longOutput = List.generate(
        80,
        (i) => 'output-line-${i.toString().padLeft(2, '0')}: detailed log text',
      ).join('\n');

      final record = makeRecord(
        toolName: 'shell',
        arguments: {
          'command': longCommand,
          'cwd': '/workspace/phase',
          'description': '执行多步构建并输出详细日志',
        },
        result: jsonEncode({'stdout': longOutput, 'stderr': '', 'exitCode': 0}),
      );

      await tester.pumpWidget(wrapCard(ToolCard(record: record)));
      await tester.pumpAndSettle();

      // 展开命令卡片。
      await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
      await tester.pumpAndSettle();

      // 1. 终端面板不再展示「输入」「输出」分区文案，保留行数统计。
      expect(find.text('输入'), findsNothing);
      expect(find.text('输出'), findsNothing);
      expect(find.text('错误输出'), findsNothing);
      expect(find.text('80 行'), findsOneWidget);

      // 2. 上半部分输入区完整展示，不套独立滚动视口且高度自然撑开超过 240。
      final inputSection = find.byKey(
        ValueKey('tool-terminal-input-${record.id}'),
      );
      final outputSection = find.byKey(
        ValueKey('tool-terminal-output-section-${record.id}'),
      );
      expect(
        find.descendant(
          of: inputSection,
          matching: find.byType(SingleChildScrollView),
        ),
        findsNothing,
      );
      final inputRect = tester.getRect(inputSection);
      final outputRect = tester.getRect(outputSection);
      expect(inputRect.height, greaterThan(260));
      expect(inputRect.bottom, lessThanOrEqualTo(outputRect.top + 2));

      // 3. 下半部分输出区高度受限可滚动，并且展开时默认已滚动到最底部。
      final outputScroll = find.byKey(
        PageStorageKey('tool-output-${record.id}'),
      );
      expect(outputScroll, findsOneWidget);
      expect(tester.getSize(outputScroll).height, lessThanOrEqualTo(240));
      final controller = tester
          .widget<SingleChildScrollView>(outputScroll)
          .controller!;
      expect(controller.position.maxScrollExtent, greaterThan(100));
      expect(
        controller.offset,
        closeTo(controller.position.maxScrollExtent, 1.0),
      );
      expect(controller.position.extentAfter, lessThan(1.0));

      // 4. 手动滚回顶部后，收起再展开仍默认滚动到最底部。
      controller.jumpTo(0);
      await tester.pump();
      expect(controller.offset, closeTo(0, 0.5));

      final toggle = find.byKey(ValueKey('tool-toggle-${record.id}'));
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();

      // 卡片体收起时不保留状态（maintainState: false），重新展开是新挂载的滚动视图，
      // 需重新读取它的控制器。
      final reopened = tester
          .widget<SingleChildScrollView>(outputScroll)
          .controller!;
      expect(reopened.position.maxScrollExtent, greaterThan(100));
      expect(reopened.offset, closeTo(reopened.position.maxScrollExtent, 1.0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('流式输出追加时保持贴底，用户手动上滑后不再强制抢回底部', (tester) async {
      final firstOutput = List.generate(40, (i) => 'line-$i').join('\n');
      final secondOutput = List.generate(60, (i) => 'line-$i').join('\n');
      final thirdOutput = List.generate(80, (i) => 'line-$i').join('\n');

      await tester.pumpWidget(
        wrapCard(
          ToolCard(
            record: makeRecord(
              status: ToolCallStatus.executing,
              arguments: const {'command': 'tail -f app.log'},
              result: jsonEncode({'stdout': firstOutput, 'stderr': ''}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('输入'), findsNothing);
      expect(find.text('输出'), findsNothing);
      expect(find.text('已输出 40 行'), findsOneWidget);
      expect(find.byTooltip('复制输出'), findsOneWidget);

      final outputScroll = find.byKey(
        const PageStorageKey('tool-output-tool-1'),
      );
      final controller = tester
          .widget<SingleChildScrollView>(outputScroll)
          .controller!;
      expect(controller.position.extentAfter, lessThan(1.0));

      // 仍在底部时追加新输出：自动跟随滚动到新的最底部。
      await tester.pumpWidget(
        wrapCard(
          ToolCard(
            record: makeRecord(
              status: ToolCallStatus.executing,
              arguments: const {'command': 'tail -f app.log'},
              result: jsonEncode({'stdout': secondOutput, 'stderr': ''}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.position.extentAfter, lessThan(1.0));

      // 用户手动向上拖动查看较早日志。
      await tester.drag(outputScroll, const Offset(0, 300));
      await tester.pumpAndSettle();
      final userOffset = controller.offset;
      expect(controller.position.extentAfter, greaterThan(50));

      // 继续流式追加输出时，尊重用户当前滚动位置。
      await tester.pumpWidget(
        wrapCard(
          ToolCard(
            record: makeRecord(
              status: ToolCallStatus.executing,
              arguments: const {'command': 'tail -f app.log'},
              result: jsonEncode({'stdout': thirdOutput, 'stderr': ''}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(userOffset, 1.0));
    });

    testWidgets('输出复制、命令复制、非零退出码、附件与浅深主题对比度均正常', (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      Attachment? opened;

      for (final dark in [false, true]) {
        copied.clear();
        opened = null;
        final id = 'tool-mode-$dark';
        final modeArtifact = Attachment(
          id: 'log-$dark',
          conversationId: 'c1',
          kind: AttachmentKind.artifact,
          name: '$id-stdout.txt',
          mimeType: 'text/plain',
          size: 1024,
          localPath: '/tmp/$id-stdout.txt',
          createdAt: DateTime(2026, 12, 7),
        );
        final record = makeRecord(
          id: id,
          toolName: 'shell',
          status: ToolCallStatus.failed,
          arguments: const {
            'command': 'pm list packages | grep missing',
            'cwd': '/workspace/app',
            'description': '查询目标包名是否安装',
          },
          artifacts: [modeArtifact.id],
          result: jsonEncode({
            'stdout': '',
            'stderr': 'exit error detail',
            'exitCode': 127,
            'previewTruncated': true,
          }),
        );

        await tester.pumpWidget(
          wrapCard(
            ToolCard(
              record: record,
              artifacts: [modeArtifact],
              onOpenArtifact: (a) => opened = a,
            ),
            dark: dark,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
        await tester.pumpAndSettle();

        expect(find.text('/workspace/app'), findsOneWidget);
        expect(find.text('退出码 127'), findsOneWidget);
        expect(find.text('输入'), findsNothing);
        expect(find.text('输出'), findsNothing);
        expect(find.text('错误输出'), findsNothing);

        // 深色终端内错误文本在浅色与深色模式下均使用高对比度深色错误令牌。
        final resultText = tester.widget<Text>(
          find.byKey(ValueKey('tool-result-${record.id}')),
        );
        expect(resultText.style?.color, QiaoyueColors.dark.err);

        // 分别验证复制命令与复制输出。
        await tester.tap(find.byTooltip('复制命令'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('复制输出'));
        await tester.pumpAndSettle();
        expect(copied.first, 'pm list packages | grep missing');
        expect(copied.last, contains('exit error detail'));

        // 验证截断完整日志附件芯片可点击打开。
        final artifactButton = find.byKey(
          ValueKey('tool-artifact-${modeArtifact.id}'),
        );
        expect(artifactButton, findsOneWidget);
        expect(find.text('完整命令输出'), findsOneWidget);
        await tester.tap(artifactButton);
        await tester.pumpAndSettle();
        expect(opened?.id, modeArtifact.id);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('待确认状态仅展示输入区不渲染空输出区，确认底板优先展示 description', (tester) async {
      final record = makeRecord(
        toolName: 'shell',
        status: ToolCallStatus.awaitingConfirmation,
        arguments: const {
          'command': 'rm -rf build/cache',
          'description': '清理构建缓存目录',
        },
        result: null,
      );

      await tester.pumpWidget(wrapCard(ToolCard(record: record)));
      await tester.pumpAndSettle();

      expect(find.text('清理构建缓存目录'), findsOneWidget);
      expect(find.text('待确认'), findsOneWidget);
      expect(find.text('输入'), findsNothing);
      expect(find.text('输出'), findsNothing);
      expect(
        find.byKey(ValueKey('tool-terminal-input-${record.id}')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('tool-terminal-output-section-${record.id}')),
        findsNothing,
      );

      // 打开确认底板时，副标题优先展示调用目的。
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ToolConfirmationSheet(
              request: ToolConfirmationRequest(
                record: record,
                summary: 'Ubuntu · 会话工作区\nrm -rf build/cache',
                policy: ToolPolicy.ask,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('执行命令'), findsOneWidget);
      expect(find.text('清理构建缓存目录'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('运行中尚未产生输出时仅展示占位文案，不渲染输入输出标签与空复制底栏', (tester) async {
      final record = makeRecord(
        id: 'tool-pending-out',
        toolName: 'shell',
        status: ToolCallStatus.executing,
        arguments: const {'command': 'sleep 5'},
        result: null,
      );

      await tester.pumpWidget(wrapCard(ToolCard(record: record)));
      await tester.pumpAndSettle();

      expect(find.text('运行中'), findsOneWidget);
      expect(find.text('正在执行'), findsOneWidget);
      expect(find.text('输入'), findsNothing);
      expect(find.text('输出'), findsNothing);
      expect(find.byTooltip('复制命令'), findsOneWidget);
      expect(find.byTooltip('复制输出'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('android_shell 默认展示通道与命令摘要，且输出越界滑动透传给外层列表', (tester) async {
      final longOutput = List.generate(60, (i) => 'android-log-$i').join('\n');
      final record = makeRecord(
        toolName: 'android_shell',
        channel: ExecutionChannel.shizuku,
        arguments: const {'command': 'dumpsys activity top'},
        result: jsonEncode({'stdout': longOutput, 'stderr': '', 'exitCode': 0}),
      );

      await tester.pumpWidget(
        wrapCard(ToolCard(record: record), trailingSpace: 1000),
      );
      await tester.pumpAndSettle();

      // 未传 description 时收起行展示默认工具名与命令行摘要。
      expect(find.text('Android Shell'), findsOneWidget);
      expect(find.text(r'$ dumpsys activity top'), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
      await tester.pumpAndSettle();

      expect(find.text('Android · Shizuku'), findsOneWidget);

      final inner = find.byKey(PageStorageKey('tool-output-${record.id}'));
      final outer = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(ListView),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      expect(outer.pixels, 0);

      // 输出默认已在最底部，继续向上拖动应平滑带动外层列表向下滚动。
      await tester.drag(inner, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(outer.pixels, greaterThan(0));
      expect(tester.takeException(), isNull);
    });
  });
}
