import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/chat/streaming_tool_argument_scanner.dart';
import 'package:phase/features/chat/tool_confirmation_sheet.dart';
import 'package:phase/features/chat/turn_choreography.dart';
import 'package:phase/features/generative_ui/engine/ui_prompt_spec.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_executor.dart';
import 'package:phase/features/tools/tool_presentation.dart';

void main() {
  ToolCallRecord makeRecord({
    String id = 'spec-1',
    Map<String, dynamic> arguments = const {'topic': 'canvas'},
    ToolCallStatus status = ToolCallStatus.succeeded,
    String? result,
  }) => ToolCallRecord(
    id: id,
    runId: 'run-1',
    assistantMessageId: 'msg-1',
    toolName: ReadUiSpecTool.toolName,
    arguments: arguments,
    channel: ExecutionChannel.app,
    defaultPolicy: ToolPolicy.allow,
    status: status,
    result: result,
    createdAt: DateTime(2026, 12, 17, 12, 0),
  );

  Widget buildHarness({
    required Widget child,
    bool dark = false,
    double width = 390,
  }) => MaterialApp(
    theme: dark ? AppTheme.dark() : AppTheme.light(),
    builder: (context, inner) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(size: Size(width, 844), disableAnimations: true),
      child: inner!,
    ),
    home: Scaffold(
      body: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: width,
          child: ListView(padding: const EdgeInsets.all(12), children: [child]),
        ),
      ),
    ),
  );

  group('read_ui_spec 工具卡片四态与全链路规范（docs/rules/tool_cards.md）', () {
    for (final dark in [false, true]) {
      testWidgets('${dark ? "墨纸深色" : "素绢浅色"}：收起单行 + 展开结构化内容，绝不倾倒原始 JSON', (
        tester,
      ) async {
        final payload = jsonEncode(UiPromptSpec.specPayload('canvas'));
        final record = makeRecord(
          arguments: const {'topic': 'canvas'},
          result: payload,
        );

        await tester.pumpWidget(
          buildHarness(
            dark: dark,
            width: 320,
            child: ToolCard(record: record),
          ),
        );
        await tester.pump();

        // 1. 收起单行：中文标题 + 中文主题副标题 + 右侧图元数量摘要
        expect(find.text('读取界面规范'), findsOneWidget);
        expect(find.text('矢量画布'), findsOneWidget);
        expect(find.textContaining('个图元'), findsOneWidget);

        // 2. 展开结构化面板
        await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
        await tester.pumpAndSettle();

        expect(find.text('Canvas'), findsOneWidget);
        expect(find.text('Path'), findsOneWidget);
        expect(find.text('辅助函数'), findsOneWidget);
        // 严禁出现原始 JSON 包装键名或通用兜底标签
        expect(find.textContaining('canvasPrimitives'), findsNothing);
        expect(find.textContaining('coreComponents'), findsNothing);
        expect(find.text('参数'), findsNothing);
        expect(find.text('结果'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('待确认态在卡片与确认底板中展示结构化主题预览，不落入原始 JSON', (tester) async {
      final awaiting = makeRecord(
        id: 'spec-await',
        status: ToolCallStatus.awaitingConfirmation,
        arguments: const {'topic': 'data', 'description': '查看表格与图表绑定语法'},
      );

      await tester.pumpWidget(
        buildHarness(
          child: ToolConfirmationSheet(
            request: ToolConfirmationRequest(
              record: awaiting,
              summary: '读取数据绑定规范',
              policy: ToolPolicy.ask,
              expiresAt: DateTime.now().add(const Duration(seconds: 45)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('规范主题'), findsOneWidget);
      expect(find.text('数据绑定'), findsOneWidget);
      expect(find.text('查看表格与图表绑定语法'), findsWidgets);
      expect(find.textContaining('"topic"'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('失败态解析结构化诊断错误而非塞入原始 JSON', (tester) async {
      final failed = makeRecord(
        id: 'spec-fail',
        status: ToolCallStatus.failed,
        result: jsonEncode({'error': '规范主题不可用'}),
      );

      await tester.pumpWidget(buildHarness(child: ToolCard(record: failed)));
      await tester.pump();
      await tester.tap(find.byKey(ValueKey('tool-toggle-${failed.id}')));
      await tester.pumpAndSettle();

      expect(find.text('规范主题不可用'), findsOneWidget);
      expect(find.textContaining('"error"'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    test('纯文本回执解包、流式参数扫描与编排查阅归类全部输出中文语义', () {
      final payload = jsonEncode(UiPromptSpec.specPayload('all'));
      final record = makeRecord(
        arguments: const {'topic': 'all'},
        result: payload,
      );
      final record2 = makeRecord(
        id: 'spec-2',
        arguments: const {'topic': 'canvas'},
        result: jsonEncode(UiPromptSpec.specPayload('canvas')),
      );
      final plain = ToolPresentation.outputText(record);
      expect(plain, contains('基础组件'));
      expect(plain, contains('扩展组件'));
      expect(plain, isNot(contains('coreComponents')));

      // 流式参数扫描器增量输出中文主题
      final scanner = StreamingToolArgumentScanner()
        ..addFragment('{"topic":"can')
        ..addFragment('vas"}');
      final preview = scanner.snapshot(
        toolName: ReadUiSpecTool.toolName,
        isMcp: false,
      );
      expect(preview.target, '矢量画布');

      final coreRecord = makeRecord(
        id: 'spec-core',
        arguments: const {'topic': 'core'},
        result: jsonEncode(UiPromptSpec.specPayload('core')),
      );
      expect(ToolPresentation.outputText(coreRecord), contains('主题：基础组件'));
      expect(ToolPresentation.outputText(coreRecord), contains('Slider'));

      // 编排查阅归类与针脚语义
      expect(stitchKindForTool(ReadUiSpecTool.toolName), StitchKind.read);
      final msg = ChatMessage(
        id: 'm1',
        conversationId: 'c1',
        role: ChatRole.assistant,
        parts: const [
          ToolCallPart(toolCallId: 'spec-1'),
          ToolCallPart(toolCallId: 'spec-2'),
          TextPart(partId: 't1', text: '已生成界面'),
        ],
        createdAt: DateTime(2026, 12, 17, 12, 0),
      );
      final choreography = compileTurnChoreography(
        message: msg,
        isRunning: false,
        isError: false,
        showEndActions: false,
        records: {'spec-1': record, 'spec-2': record2},
      );
      final clusters = choreography.steps
          .whereType<ClusterChoreographyRow>()
          .toList();
      expect(clusters, hasLength(1));
      expect(clusters.single.summary, contains('读取界面规范'));
    });
  });
}
