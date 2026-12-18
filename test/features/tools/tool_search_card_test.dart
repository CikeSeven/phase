import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/icons/icons.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/chat/streaming_tool_argument_scanner.dart';
import 'package:phase/features/chat/turn_choreography.dart';
import 'package:phase/features/tools/tool_call_display.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_output_presentation.dart';
import 'package:phase/features/tools/tool_presentation.dart';

void main() {
  ToolCallRecord makeRecord({
    String id = 'tc-search-1',
    ToolCallStatus status = ToolCallStatus.succeeded,
    Map<String, dynamic>? arguments,
    String? result,
    String? errorCode,
  }) => ToolCallRecord(
    id: id,
    runId: 'run-1',
    assistantMessageId: 'msg-1',
    toolName: 'tool_search',
    arguments:
        arguments ??
        const {'query': '浏览器', 'category': 'all', 'includeSchema': true},
    channel: ExecutionChannel.app,
    defaultPolicy: ToolPolicy.allow,
    status: status,
    result: result,
    errorCode: errorCode,
    createdAt: DateTime(2026, 12, 18, 12, 0),
    finishedAt: status == ToolCallStatus.succeeded
        ? DateTime(2026, 12, 18, 12, 0, 1)
        : null,
  );

  final sampleSuccessJson = jsonEncode({
    'category': 'all',
    'totalMatches': 2,
    'offset': 0,
    'hasMore': false,
    'activatedBuiltInTools': ['browser'],
    'servers': [
      {'id': 'srv-1', 'name': 'GitHub', 'toolCount': 5},
    ],
    'tools': [
      {
        'sourceKind': 'builtIn',
        'sourceId': 'builtIn',
        'sourceName': '内置工具',
        'domain': 'browser',
        'toolName': 'browser',
        'description': '操作内置网页浏览器',
        'paramNames': ['action', 'url'],
        'requiredParams': ['action'],
        'activationMode': 'activated',
        'definitionRevision': 'rev-b1',
      },
      {
        'sourceKind': 'mcp',
        'sourceId': 'srv-1',
        'sourceName': 'GitHub',
        'serverId': 'srv-1',
        'serverName': 'GitHub',
        'domain': 'mcp',
        'toolName': 'create_issue',
        'description': '创建 GitHub Issue',
        'schemaStatus': 'oversized_requires_scoped_read',
        'topLevelProperties': ['owner', 'repo', 'title'],
        'activationMode': 'mcp_proxy',
        'definitionRevision': 'rev-m1',
      },
    ],
  });

  group('Phase 8 · tool_search 六点同步与巧月专属卡片规范', () {
    test('元数据、纯文本回执解包、编排针脚与流式扫描器完全一致且不泄漏内部键名', () {
      expect(
        ToolPresentation.icon('tool_search'),
        same(QiaoyueIcons.toolSearch),
      );
      expect(ToolPresentation.toolLabel('tool_search'), '发现工具');

      final record = makeRecord(result: sampleSuccessJson);
      expect(ToolPresentation.recordLabel(record), '发现工具');
      expect(ToolCallDisplay.detail(record), '浏览器');

      final plain = presentToolOutput(record, sampleSuccessJson);
      expect(plain, contains('共匹配 2 个可用工具'));
      expect(plain, contains('已激活原生调用：browser'));
      for (final rawKey in const [
        'totalMatches',
        'inputSchema',
        'activationMode',
        'activatedBuiltInTools',
        'oversized_requires_scoped_read',
      ]) {
        expect(plain, isNot(contains(rawKey)));
      }

      // 编排：StitchKind.read + InspectKind.toolSearch
      expect(stitchKindForTool('tool_search', record: record), StitchKind.read);
      final msg = ChatMessage(
        id: 'msg-1',
        conversationId: 'c-1',
        role: ChatRole.assistant,
        status: MessageStatus.completed,
        parts: const [
          ToolCallPart(toolCallId: 'tc-search-1'),
          TextPart(text: '已发现所需工具。'),
        ],
        createdAt: DateTime(2026),
      );
      final compiled = compileTurnChoreography(
        message: msg,
        isRunning: false,
        isError: false,
        showEndActions: true,
        records: {'tc-search-1': record},
      );
      expect(compiled.steps, isNotEmpty);

      // 流式扫描器不闪原始英文枚举
      final scanner = StreamingToolArgumentScanner();
      scanner.addFragment('{"category":"builtin","query":"截图"}');
      final preview = scanner.snapshot(toolName: 'tool_search', isMcp: false);
      expect(preview.target, '截图');
    });

    for (final themeEntry in [
      (name: '浅色素绢', theme: AppTheme.light()),
      (name: '深色墨纸', theme: AppTheme.dark()),
    ]) {
      testWidgets(
        '${themeEntry.name} 320dp 2x 字体下四态（收起/展开/待确认/失败）零溢出且不露原始 JSON 键',
        (tester) async {
          tester.view.physicalSize = const Size(320, 900);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          final completed = makeRecord(result: sampleSuccessJson);
          final awaiting = makeRecord(
            id: 'tc-search-confirm',
            status: ToolCallStatus.awaitingConfirmation,
            arguments: const {'query': '数据库', 'category': 'mcp'},
          );
          final failed = makeRecord(
            id: 'tc-search-fail',
            status: ToolCallStatus.failed,
            result: '工具参数定义超出当前剩余上下文预算，请先压缩上下文或使用 propertyPath 指定属性读取。',
            errorCode: 'schemaExceedsContextBudget',
          );

          await tester.pumpWidget(
            MaterialApp(
              theme: themeEntry.theme,
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(320, 900),
                  textScaler: TextScaler.linear(2.0),
                ),
                child: Scaffold(
                  body: ListView(
                    padding: const EdgeInsets.all(8),
                    children: [
                      ToolCard(record: completed),
                      const SizedBox(height: 8),
                      ToolCard(record: awaiting),
                      const SizedBox(height: 8),
                      ToolCard(record: failed),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // 先断言收起态摘要与待确认/失败态抬升预览
          expect(find.text('发现工具'), findsAtLeastNWidgets(1));
          expect(find.text('2 项 · 激活 1'), findsOneWidget);

          // 展开已完成卡片与失败卡片以验证全部结构化面板内容
          await tester.tap(find.text('2 项 · 激活 1'));
          await tester.pumpAndSettle();
          if (find.textContaining('超出当前剩余上下文预算').evaluate().isEmpty) {
            await tester.tap(find.text('已失败'));
            await tester.pumpAndSettle();
          }

          expect(tester.takeException(), isNull);
          expect(find.textContaining('已激活原生调用'), findsOneWidget);
          expect(find.textContaining('待确认后按条件检索'), findsOneWidget);
          expect(find.textContaining('超出当前剩余上下文预算'), findsOneWidget);

          // 严格断言界面不出现内部协议包装键名
          for (final forbidden in const [
            'totalMatches',
            'inputSchema',
            'activationMode',
            'activatedBuiltInTools',
            'sourceKind',
          ]) {
            expect(find.textContaining(forbidden), findsNothing);
          }
        },
      );
    }
  });
}
