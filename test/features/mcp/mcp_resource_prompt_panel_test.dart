import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/tools/tool_mcp_resource_prompt_panel.dart';

void main() {
  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets(
      'ToolMcpResourcePromptPanel 覆盖 4 种状态且严禁倾倒原始 JSON ($brightness)',
      (tester) async {
        final now = DateTime.now();
        final resReadRecord = ToolCallRecord(
          id: 'tc-res-read',
          runId: 'r1',
          assistantMessageId: 'm1',
          toolName: 'mcp_resource',
          arguments: const {
            'action': 'read',
            'server': '文档库',
            'uri': 'docs://guide/overview',
          },
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.allow,
          status: ToolCallStatus.succeeded,
          createdAt: now,
        );
        final resReadOutput = jsonEncode({
          'action': 'read',
          'server': '文档库',
          'uri': 'docs://guide/overview',
          'contents': [
            {
              'uri': 'docs://guide/overview',
              'mimeType': 'text/markdown',
              'text': '巧月架构设计正文',
            },
          ],
        });

        final promptGetRecord = ToolCallRecord(
          id: 'tc-prompt-get',
          runId: 'r1',
          assistantMessageId: 'm1',
          toolName: 'mcp_prompt',
          arguments: const {'action': 'get', 'server': '模板库', 'name': 'review'},
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.allow,
          status: ToolCallStatus.succeeded,
          createdAt: now,
        );
        final promptGetOutput = jsonEncode({
          'action': 'get',
          'server': '模板库',
          'name': 'review',
          'description': '代码审查模板',
          'messages': [
            {'role': 'user', 'text': '重点检查安全边界'},
          ],
        });

        final pendingRecord = ToolCallRecord(
          id: 'tc-res-pending',
          runId: 'r1',
          assistantMessageId: 'm1',
          toolName: 'mcp_resource',
          arguments: const {
            'action': 'read',
            'server': '文档库',
            'uri': 'docs://pending',
          },
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.ask,
          status: ToolCallStatus.awaitingConfirmation,
          createdAt: now,
        );

        final failedRecord = ToolCallRecord(
          id: 'tc-res-fail',
          runId: 'r1',
          assistantMessageId: 'm1',
          toolName: 'mcp_resource',
          arguments: const {
            'action': 'read',
            'server': '文档库',
            'uri': 'docs://missing',
          },
          channel: ExecutionChannel.app,
          defaultPolicy: ToolPolicy.allow,
          status: ToolCallStatus.failed,
          result: '资源不存在或无权限访问',
          createdAt: now,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: brightness == Brightness.dark
                ? ThemeMode.dark
                : ThemeMode.light,
            home: Scaffold(
              body: SingleChildScrollView(
                child: Column(
                  children: [
                    ToolMcpResourcePromptPanel(
                      record: resReadRecord,
                      output: resReadOutput,
                    ),
                    ToolMcpResourcePromptPanel(
                      record: promptGetRecord,
                      output: promptGetOutput,
                    ),
                    ToolMcpResourcePromptPanel(
                      record: pendingRecord,
                      output: '',
                    ),
                    ToolMcpResourcePromptPanel(
                      record: failedRecord,
                      output: '',
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(
          find.textContaining('巧月架构设计正文', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.textContaining('重点检查安全边界', findRichText: true),
          findsOneWidget,
        );
        expect(find.textContaining('docs://pending'), findsOneWidget);
        expect(find.textContaining('资源不存在或无权限访问'), findsOneWidget);
        // 严禁倾倒原始协议 JSON 键
        expect(
          find.textContaining('"contents":', findRichText: true),
          findsNothing,
        );
        expect(
          find.textContaining('"messages":', findRichText: true),
          findsNothing,
        );
      },
    );
  }
}
