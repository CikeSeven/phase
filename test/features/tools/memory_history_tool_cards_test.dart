import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/tools/tool_card.dart';

void main() {
  ToolCallRecord record({
    required String toolName,
    required Map<String, dynamic> args,
    ToolCallStatus status = ToolCallStatus.succeeded,
    String? output,
    String? errorMessage,
  }) => ToolCallRecord(
    id: 'tc-$toolName-${status.name}',
    runId: 'r1',
    assistantMessageId: 'm1',
    providerCallId: 'call-$toolName',
    toolName: toolName,
    arguments: args,
    channel: ExecutionChannel.app,
    defaultPolicy: ToolPolicy.allow,
    status: status,
    result: output ?? errorMessage,
    errorCode: errorMessage == null ? null : 'tool_error',
    createdAt: DateTime(2026, 6, 1),
    finishedAt: DateTime(2026, 6, 1),
  );

  final cases = <ToolCallRecord>[
    record(
      toolName: 'read_memory',
      args: {'query': '数据库架构'},
      output: jsonEncode({
        'count': 1,
        'memories': [
          {
            'id': 'mem-1',
            'scopeType': 'global',
            'category': 'preference',
            'revision': 2,
            'pinned': true,
            'content': '修改数据库后必须补齐迁移测试',
          },
        ],
      }),
    ),
    record(
      toolName: 'write_memory',
      args: {
        'content': '回答优先给出关键权衡',
        'scope': 'global',
        'category': 'preference',
      },
      status: ToolCallStatus.awaitingConfirmation,
    ),
    record(
      toolName: 'update_memory',
      args: {
        'id': 'mem-1',
        'content': '修改数据库后必须补齐前后台迁移测试',
        'expectedRevision': 2,
      },
      output: jsonEncode({
        'status': 'updated',
        'id': 'mem-1',
        'scopeType': 'global',
        'category': 'preference',
        'revision': 3,
        'content': '修改数据库后必须补齐前后台迁移测试',
      }),
    ),
    record(
      toolName: 'delete_memory',
      args: {'id': 'mem-2', 'suppress': true},
      output: jsonEncode({
        'status': 'deleted',
        'id': 'mem-2',
        'suppressed': true,
      }),
    ),
    record(
      toolName: 'search_history',
      args: {'query': '架构评审'},
      output: jsonEncode({
        'query': '架构评审',
        'count': 1,
        'lookbackDays': 30,
        'hits': [
          {
            'conversationId': 'conv-old',
            'conversationTitle': '架构评审记录',
            'messageId': 'msg-9',
            'role': 'user',
            'createdAt': '2026-06-01T10:00:00.000Z',
            'snippet': '决定采用单二进制 Rust 核心',
          },
        ],
      }),
    ),
    record(
      toolName: 'read_conversation',
      args: {'conversationId': 'conv-old', 'window': 4},
      output: jsonEncode({
        'conversationId': 'conv-old',
        'conversationTitle': '架构评审记录',
        'hasMore': false,
        'messages': [
          {'messageId': 'msg-9', 'role': 'user', 'text': '决定采用单二进制 Rust 核心'},
        ],
      }),
    ),
    record(
      toolName: 'update_memory',
      args: {'id': 'mem-1', 'content': '过期写入', 'expectedRevision': 1},
      status: ToolCallStatus.failed,
      errorMessage: '版本已过期（预期 v1），先读取最新版本',
    ),
  ];

  for (final dark in [false, true]) {
    testWidgets(
      '6 个记忆与跨会话工具全部渲染巧月结构化卡片，展开后无原始 JSON 倾倒 (${dark ? '深色' : '浅色'})',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 1200);
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final item in cases) ...[
                      ToolCard(key: ValueKey(item.id), record: item),
                      const SizedBox(height: 10),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 逐个展开非默认展开的卡片，验证结构化详情面板与无原始 JSON 倾倒。
        for (final item in cases) {
          if (!ToolCard.isElevatedStatus(item.status)) {
            final cardFinder = find.byKey(ValueKey(item.id));
            await tester.ensureVisible(cardFinder);
            await tester.tap(cardFinder);
            await tester.pumpAndSettle();
          }
        }

        expect(find.textContaining('修改数据库后必须补齐迁移测试'), findsWidgets);
        expect(find.textContaining('回答优先给出关键权衡'), findsWidgets);
        expect(find.textContaining('架构评审记录'), findsWidgets);
        expect(find.textContaining('单二进制 Rust 核心'), findsWidgets);
        expect(find.textContaining('版本已过期'), findsOneWidget);

        // 绝不能把原始 JSON 字段名暴露到巧月卡片里。
        expect(find.textContaining('"scopeType"'), findsNothing);
        expect(find.textContaining('"conversationId"'), findsNothing);
        expect(find.textContaining('"expectedRevision"'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('删除与替换确认卡展示实际目标、非法参数类型失败不抛 TypeError、分页回读单页正常渲染', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1200);
    addTearDown(tester.view.reset);

    final edgeCases = <ToolCallRecord>[
      record(
        toolName: 'delete_memory',
        args: {'id': 'mem-target-del', 'suppress': true},
        status: ToolCallStatus.awaitingConfirmation,
      ),
      record(
        toolName: 'write_memory',
        args: {
          'mode': 'replace',
          'targetId': 'mem-target-rep',
          'expectedRevision': 2,
          'scope': 'global',
          'content': '替换后的新记忆正文',
        },
        status: ToolCallStatus.awaitingConfirmation,
      ),
      // 模拟模型传入错误类型参数（scope 为数字、content 为数组）导致校验失败的记录。
      record(
        toolName: 'write_memory',
        args: {
          'scope': 123,
          'content': ['invalid'],
        },
        status: ToolCallStatus.failed,
        errorMessage: '记忆内容或范围无效',
      ),
      // 模拟跨会话按记录分页回读（第一页 complete: false）。
      record(
        toolName: 'read_conversation',
        args: {'conversationId': 'conv-paged', 'maxBytes': 1024},
        output: jsonEncode({
          'sourceId': 'conversation:conv-paged',
          'historicalData': true,
          'conversationId': 'conv-paged',
          'conversationTitle': '超长架构讨论',
          'totalMessages': 12,
          'messages': [
            {
              'messageId': 'm-1',
              'role': 'user',
              'createdAt': '2026-06-01T10:00:00.000Z',
              'text': '第一页可独立解析的消息正文',
              'truncated': true,
            },
          ],
          'complete': false,
          'nextCursor': 'abc',
        }),
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final item in edgeCases) ...[
                  ToolCard(key: ValueKey(item.id), record: item),
                  const SizedBox(height: 10),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    for (final item in edgeCases) {
      if (!ToolCard.isElevatedStatus(item.status)) {
        final finder = find.byKey(ValueKey(item.id));
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }
    }

    expect(find.textContaining('mem-target-del'), findsWidgets);
    expect(find.textContaining('mem-target-rep'), findsWidgets);
    expect(find.textContaining('记忆内容或范围无效'), findsOneWidget);
    expect(find.textContaining('第一页可独立解析的消息正文'), findsOneWidget);
    expect(find.textContaining('仍有后续分页'), findsOneWidget);
    expect(find.textContaining('0 条消息'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
