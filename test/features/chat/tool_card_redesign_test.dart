import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_radius.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/core/widgets/highlighted_code_text.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_diff_view.dart';
import 'package:phase/features/tools/tool_presentation.dart';
import 'package:phase/core/widgets/icons/icons.dart';

import '../../support/qiaoyue_icon_finders.dart';

void main() {
  ToolCallRecord createRecord({
    String id = 'tool-test',
    String toolName = 'shell',
    ToolCallStatus status = ToolCallStatus.succeeded,
    Map<String, dynamic> arguments = const {'command': 'echo "Hello Phase"'},
    String? result = 'Hello Phase\n',
    String? errorCode,
    List<String> artifacts = const [],
  }) {
    return ToolCallRecord(
      id: id,
      runId: 'run-1',
      assistantMessageId: 'msg-1',
      toolName: toolName,
      arguments: arguments,
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.ask,
      status: status,
      result: result,
      errorCode: errorCode,
      artifacts: artifacts,
      createdAt: DateTime(2026, 10, 7),
    );
  }

  Widget buildHarness({required Widget child, bool dark = false}) {
    return MaterialApp(
      theme: dark ? AppTheme.dark() : AppTheme.light(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: Scaffold(
        body: ListView(padding: const EdgeInsets.all(16), children: [child]),
      ),
    );
  }

  testWidgets('状态文案在各生命周期状态下的正确呈现', (tester) async {
    for (final (status, expectedMatcher) in [
      (ToolCallStatus.executing, endsWith('秒')),
      (ToolCallStatus.succeeded, equals('已完成')),
      (ToolCallStatus.failed, equals('已失败')),
      (ToolCallStatus.cancelled, equals('已取消')),
      (ToolCallStatus.rejected, equals('已拒绝')),
    ]) {
      final record = createRecord(status: status);
      await tester.pumpWidget(buildHarness(child: ToolCard(record: record)));
      await tester.pump();

      final statusFinder = find.byKey(ValueKey('tool-status-${record.id}'));
      expect(statusFinder, findsOneWidget);
      expect(tester.widget<Text>(statusFinder).data, expectedMatcher);
    }
  });

  testWidgets('收起单行透明直落画布，运行中呈巧月圆角 14 抬升卡片', (tester) async {
    final completed = createRecord(status: ToolCallStatus.succeeded);
    await tester.pumpWidget(buildHarness(child: ToolCard(record: completed)));
    await tester.pump();
    final collapsed = tester.widget<AnimatedContainer>(
      find.byKey(ValueKey('tool-card-${completed.id}')),
    );
    expect((collapsed.decoration! as BoxDecoration).color, Colors.transparent);

    final running = createRecord(status: ToolCallStatus.executing);
    await tester.pumpWidget(buildHarness(child: ToolCard(record: running)));
    await tester.pump();
    final elevated = tester.widget<AnimatedContainer>(
      find.byKey(ValueKey('tool-card-${running.id}')),
    );
    final decoration = elevated.decoration! as BoxDecoration;
    expect(decoration.color, QiaoyueColors.light.surface);
    expect(decoration.borderRadius, AppRadius.cardAll);
  });

  testWidgets('shell 命令在深色终端面板中展示工作目录、命令与输出并支持复制', (tester) async {
    final record = createRecord(
      toolName: 'shell',
      arguments: {'command': 'cat /etc/os-release', 'cwd': '/workspace'},
      result: 'NAME="Ubuntu"\nVERSION="24.04 LTS"\n',
    );

    await tester.pumpWidget(buildHarness(child: ToolCard(record: record)));
    await tester.pump();

    final toggle = find.byKey(ValueKey('tool-toggle-${record.id}'));
    expect(tester.getSize(toggle).height, greaterThanOrEqualTo(36));

    // 默认折叠：不显示输入与输出滚动区域
    expect(find.byKey(ValueKey('tool-arguments-${record.id}')), findsNothing);
    expect(find.byKey(ValueKey('tool-result-${record.id}')), findsNothing);

    // 点击展开
    await tester.tap(toggle);
    await tester.pumpAndSettle();

    // 终端顶栏：工作目录、退出码、复制命令与复制输出按钮
    expect(find.text('/workspace'), findsOneWidget);
    expect(find.text('退出码 0'), findsOneWidget);
    expect(find.byTooltip('复制命令'), findsOneWidget);
    expect(find.textContaining('cat /etc/os-release'), findsWidgets);

    final copyOutput = find.byTooltip('复制输出');
    expect(copyOutput, findsOneWidget);
    expect(tester.getSize(copyOutput).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(copyOutput).height, greaterThanOrEqualTo(44));

    final outputWidget = find.byKey(PageStorageKey('tool-output-${record.id}'));
    expect(outputWidget, findsOneWidget);
    expect(tester.getSize(outputWidget).height, lessThanOrEqualTo(240));
    expect(find.textContaining('NAME="Ubuntu"'), findsOneWidget);

    // 测试复制输出交互反馈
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

    await tester.tap(copyOutput);
    await tester.pumpAndSettle();
    expect(copied, ['NAME="Ubuntu"\nVERSION="24.04 LTS"\n']);
    expect(find.text('已复制输出'), findsOneWidget);
  });

  testWidgets('执行失败时终端面板明确标记为「执行失败」并采用错误色彩', (tester) async {
    final record = createRecord(
      toolName: 'shell',
      status: ToolCallStatus.failed,
      arguments: {'command': 'exit 1'},
      result: 'Process exited with code 1\n',
    );

    await tester.pumpWidget(
      buildHarness(child: ToolCard(record: record), dark: true),
    );
    await tester.pump();

    await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
    await tester.pumpAndSettle();

    expect(find.text('执行失败'), findsOneWidget);
    final resultText = tester.widget<Text>(
      find.byKey(ValueKey('tool-result-${record.id}')),
    );
    expect(resultText.style?.color, QiaoyueColors.dark.err);
  });

  testWidgets('文件 Diff 视窗与统计徽标正确呈现', (tester) async {
    final record = createRecord(
      toolName: 'edit_file',
      arguments: {
        'path': 'lib/main.dart',
        'edits': [
          {'oldText': 'int a = 1;\n', 'newText': 'int a = 2;\n'},
        ],
      },
      result: '已替换 1 处文本。',
    );

    await tester.pumpWidget(buildHarness(child: ToolCard(record: record)));
    await tester.pump();

    await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
    await tester.pumpAndSettle();

    expect(find.byType(ToolDiffView), findsOneWidget);
    // 验证头部右侧具有增删行数统计
    expect(find.text('+1'), findsOneWidget);
    expect(find.text('−1'), findsOneWidget);
    expect(find.byTooltip('复制差异'), findsOneWidget);
  });

  testWidgets('存储错误告警横幅（storageError）结构化展示', (tester) async {
    final record = createRecord(
      status: ToolCallStatus.failed,
      errorCode: 'storageError',
      result: '{"ok": false}',
    );

    await tester.pumpWidget(buildHarness(child: ToolCard(record: record)));
    await tester.pump();

    await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
    await tester.pumpAndSettle();

    expect(find.byQiaoyueIcon(QiaoyueIcons.error), findsWidgets);
    expect(find.text(ToolPresentation.storageFailureMessage), findsOneWidget);
  });

  testWidgets('附件按钮点击能正确触发 onOpenArtifact 回调', (tester) async {
    final artifact = Attachment(
      id: 'doc-1',
      conversationId: 'conv-1',
      kind: AttachmentKind.artifact,
      name: 'report.txt',
      mimeType: 'text/plain',
      size: 1024,
      localPath: '/tmp/report.txt',
      createdAt: DateTime(2026),
    );

    final record = createRecord(artifacts: [artifact.id]);

    Attachment? opened;
    await tester.pumpWidget(
      buildHarness(
        child: ToolCard(
          record: record,
          artifacts: [artifact],
          onOpenArtifact: (a) => opened = a,
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
    await tester.pumpAndSettle();

    final artifactButton = find.byKey(ValueKey('tool-artifact-${artifact.id}'));
    expect(artifactButton, findsOneWidget);
    expect(find.text('report.txt'), findsOneWidget);

    await tester.tap(artifactButton);
    await tester.pumpAndSettle();
    expect(opened?.id, 'doc-1');
  });

  testWidgets('深色模式与浅色模式无异常且触区符合规范', (tester) async {
    for (final dark in [false, true]) {
      final record = createRecord(id: 'tool-mode-$dark');
      await tester.pumpWidget(
        buildHarness(
          child: ToolCard(record: record),
          dark: dark,
        ),
      );
      await tester.pump();

      final toggle = find.byKey(ValueKey('tool-toggle-${record.id}'));
      expect(tester.getSize(toggle).height, greaterThanOrEqualTo(36));

      await tester.tap(toggle);
      await tester.pumpAndSettle();

      final copyButton = find.byTooltip('复制命令');
      expect(tester.getSize(copyButton).width, greaterThanOrEqualTo(44));
      expect(tester.getSize(copyButton).height, greaterThanOrEqualTo(44));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('文件预览展示文件名与目录，并具有代码语法高亮', (tester) async {
    const fileCode =
        'import "dart:async";\n\nvoid main() {\n  final x = 42;\n}\n';
    final record = createRecord(
      id: 'tool-read-1',
      toolName: 'read_file',
      arguments: {'path': 'lib/main.dart'},
      result: fileCode,
    );
    await tester.pumpWidget(buildHarness(child: ToolCard(record: record)));
    await tester.pump();

    // 展开卡片
    await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
    await tester.pumpAndSettle();

    // 验证顶部展示文件名与路径
    expect(find.textContaining('main.dart', findRichText: true), findsWidgets);

    // 验证代码高亮组件存在
    final codeFinder = find.byKey(ValueKey('tool-result-${record.id}'));
    expect(codeFinder, findsOneWidget);

    final codeWidget = tester.widget<HighlightedCodeText>(codeFinder);
    expect(codeWidget.highlightSpan, isA<TextSpan>());
    final span = codeWidget.highlightSpan as TextSpan;
    // 关键字 import, void, final 等应着色
    final hasSyntaxColor =
        span.children?.any((c) => c.style?.color != null) ?? false;
    expect(hasSyntaxColor, isTrue);

    final outputScrollFinder = find.byKey(
      PageStorageKey('tool-output-${record.id}'),
    );
    expect(outputScrollFinder, findsOneWidget);
  });
}
