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
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_executor.dart';

void main() {
  ToolCallRecord makeRecord({
    String id = 'ext-1',
    required String toolName,
    required Map<String, dynamic> arguments,
    ToolCallStatus status = ToolCallStatus.succeeded,
    String? result,
    String? errorCode,
  }) => ToolCallRecord(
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
    createdAt: DateTime(2026, 12, 8, 1, 0),
  );

  Widget buildHarness({required Widget child, bool dark = false}) =>
      MaterialApp(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        builder: (context, inner) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: inner!,
        ),
        home: Scaffold(
          body: ListView(padding: const EdgeInsets.all(12), children: [child]),
        ),
      );

  group('manage_skill 工具卡片', () {
    testWidgets('list 动作展示中文标题、数量摘要与结构化条目，不倾倒原始 JSON', (tester) async {
      final record = makeRecord(
        toolName: 'manage_skill',
        arguments: const {'action': 'list'},
        result: jsonEncode({
          'skillsRoot': '/skills',
          'count': 2,
          'skills': [
            {
              'id': 's1',
              'slug': 'code-review',
              'name': '代码审查',
              'description': '按规范检查 PR 代码质量与边界处理',
              'path': '/skills/code-review',
              'source': 'AI 创建',
              'enabled': true,
              'boundToAssistant': true,
              'files': ['SKILL.md', 'references/checklist.md'],
            },
            {
              'id': 's2',
              'slug': 'release-notes',
              'name': '发布说明',
              'description': '整理提交记录生成更新日志',
              'path': '/skills/release-notes',
              'source': '本地导入',
              'enabled': true,
              'boundToAssistant': false,
              'files': ['SKILL.md'],
            },
          ],
        }),
      );

      await tester.pumpWidget(buildHarness(child: ToolCard(record: record)));
      await tester.pump();

      expect(find.text('查看 Skill 列表'), findsOneWidget);
      expect(find.text('2 个 Skill'), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
      await tester.pumpAndSettle();

      expect(find.text('/skills'), findsOneWidget);
      expect(find.text('代码审查'), findsOneWidget);
      expect(find.text('发布说明'), findsOneWidget);
      expect(find.text('已启用'), findsOneWidget);
      expect(find.text('未绑定'), findsOneWidget);
      expect(find.text('含 1 个辅助文件'), findsOneWidget);
      expect(find.textContaining('boundToAssistant'), findsNothing);
      expect(find.textContaining('skillsRoot'), findsNothing);
      expect(find.text('参数'), findsNothing);
      expect(find.text('结果'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('create 与 update 展示着色 Markdown 预览与辅助文件变动，待确认底板一致', (
      tester,
    ) async {
      final awaiting = makeRecord(
        id: 'skill-create',
        toolName: 'manage_skill',
        status: ToolCallStatus.awaitingConfirmation,
        arguments: const {
          'action': 'create',
          'name': 'sql-tuning',
          'skillDescription': '定位慢查询并给出索引建议',
          'body': '# SQL 调优\n\n1. 先查看执行计划\n2. 检查索引覆盖',
          'files': [
            {'path': 'references/explain.md', 'content': '# EXPLAIN 指南'},
          ],
        },
      );

      await tester.pumpWidget(buildHarness(child: ToolCard(record: awaiting)));
      await tester.pump();

      expect(find.text('创建 Skill'), findsOneWidget);
      expect(find.text('sql-tuning'), findsWidgets);
      expect(find.text('新建'), findsOneWidget);
      expect(find.text('定位慢查询并给出索引建议'), findsOneWidget);
      expect(find.text('SKILL.md'), findsOneWidget);
      expect(find.textContaining('# SQL 调优'), findsOneWidget);
      expect(find.text('references/explain.md'), findsOneWidget);
      expect(find.text('写入'), findsOneWidget);
      expect(find.textContaining('skillDescription'), findsNothing);
      expect(find.textContaining('"action"'), findsNothing);
      expect(tester.takeException(), isNull);

      // 确认底板复用同一结构化面板，不退回原始 JSON。
      await tester.pumpWidget(
        buildHarness(
          child: ToolConfirmationSheet(
            request: ToolConfirmationRequest(
              record: awaiting,
              policy: ToolPolicy.ask,
              summary: '创建 Skill「sql-tuning」',
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('SKILL.md'), findsOneWidget);
      expect(find.text('references/explain.md'), findsOneWidget);
      expect(find.textContaining('skillDescription'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('delete 失败态与成功态正确区分且无原始封装', (tester) async {
      final deleted = makeRecord(
        id: 'skill-del',
        toolName: 'manage_skill',
        arguments: const {'action': 'delete', 'name': 'old-skill'},
        result: jsonEncode({
          'action': 'delete',
          'deleted': 'old-skill',
          'slug': 'old-skill',
        }),
      );
      await tester.pumpWidget(
        buildHarness(child: ToolCard(record: deleted), dark: true),
      );
      await tester.pump();
      expect(find.text('删除 Skill'), findsOneWidget);
      expect(find.text('已删除'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('tool-toggle-${deleted.id}')));
      await tester.pumpAndSettle();
      expect(find.text('已移除本地 Skill 目录并解除关联助手绑定'), findsOneWidget);
      expect(find.textContaining('"deleted"'), findsNothing);

      final failed = makeRecord(
        id: 'skill-fail',
        toolName: 'manage_skill',
        status: ToolCallStatus.failed,
        arguments: const {'action': 'delete', 'name': 'missing'},
        result: 'Skill「missing」不存在',
      );
      await tester.pumpWidget(
        buildHarness(child: ToolCard(record: failed), dark: true),
      );
      await tester.pump();
      await tester.tap(find.byKey(ValueKey('tool-toggle-${failed.id}')));
      await tester.pumpAndSettle();
      expect(find.text('Skill「missing」不存在'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('manage_mcp 工具卡片', () {
    testWidgets('add 待确认态对 URL 与 CLI 参数脱敏，仅展示安全凭据键名', (tester) async {
      final record = makeRecord(
        id: 'mcp-add-http',
        toolName: 'manage_mcp',
        status: ToolCallStatus.awaitingConfirmation,
        arguments: const {
          'action': 'add',
          'name': 'GitHub',
          'url': 'https://user:pass@mcp.example.com/v1?api_key=super-secret',
          'requiresBearer': true,
          'secretHeaderKeys': ['X-Org-Token'],
        },
      );

      await tester.pumpWidget(buildHarness(child: ToolCard(record: record)));
      await tester.pump();

      expect(find.text('添加 MCP 服务'), findsOneWidget);
      expect(find.text('HTTP'), findsOneWidget);
      expect(find.text('https://mcp.example.com/v1'), findsOneWidget);
      expect(find.text('Authorization (Bearer)'), findsOneWidget);
      expect(find.text('X-Org-Token'), findsOneWidget);
      expect(find.textContaining('super-secret'), findsNothing);
      expect(find.textContaining('user:pass'), findsNothing);
      expect(find.textContaining('secretHeaderKeys'), findsNothing);
      expect(tester.takeException(), isNull);

      final stdioRecord = makeRecord(
        id: 'mcp-add-stdio',
        toolName: 'manage_mcp',
        status: ToolCallStatus.awaitingConfirmation,
        arguments: const {
          'action': 'add',
          'name': 'LocalTools',
          'command': 'npx',
          'args': ['-y', 'demo-mcp', '--api-key=secret-cli-val'],
          'secretEnvKeys': ['DEMO_TOKEN'],
        },
      );
      await tester.pumpWidget(
        buildHarness(child: ToolCard(record: stdioRecord), dark: true),
      );
      await tester.pump();
      expect(find.text('stdio'), findsOneWidget);
      expect(find.text(r'$ npx -y demo-mcp --api-key=***'), findsOneWidget);
      expect(find.text('DEMO_TOKEN'), findsOneWidget);
      expect(find.textContaining('secret-cli-val'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('test 失败态解析结构化诊断卡与 stderr，不直接倾倒 JSON', (tester) async {
      final record = makeRecord(
        id: 'mcp-test-fail',
        toolName: 'manage_mcp',
        status: ToolCallStatus.failed,
        arguments: const {'action': 'test', 'server': 'GitHub'},
        result: jsonEncode({
          'ok': false,
          'serverId': 'srv-1',
          'serverName': 'GitHub',
          'toolCount': 0,
          'tools': const <String>[],
          'errorCode': 'authentication',
          'error': '服务端返回 401 未授权',
          'stderr': 'Error: missing GITHUB_TOKEN\nexit status 1',
          'needsAuth': true,
        }),
      );

      await tester.pumpWidget(
        buildHarness(child: ToolCard(record: record), dark: true),
      );
      await tester.pump();
      expect(find.text('测试 MCP 连接'), findsOneWidget);
      expect(find.text('已失败'), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
      await tester.pumpAndSettle();

      expect(find.text('连接失败'), findsOneWidget);
      expect(find.text('服务端返回 401 未授权'), findsOneWidget);
      expect(find.text('需要配置凭据'), findsOneWidget);
      expect(find.text('诊断日志 stderr'), findsOneWidget);
      expect(find.textContaining('missing GITHUB_TOKEN'), findsOneWidget);
      expect(find.textContaining('errorCode'), findsNothing);
      expect(find.textContaining('needsAuth'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('test 成功、list、request_secrets 与 import_json 正常渲染', (
      tester,
    ) async {
      final tested = makeRecord(
        id: 'mcp-test-ok',
        toolName: 'manage_mcp',
        arguments: const {'action': 'test', 'server': 'GitHub'},
        result: jsonEncode({
          'ok': true,
          'serverId': 'srv-1',
          'serverName': 'GitHub',
          'protocolVersion': '2025-06-18',
          'toolCount': 2,
          'tools': ['search_issues', 'get_file'],
        }),
      );
      await tester.pumpWidget(buildHarness(child: ToolCard(record: tested)));
      await tester.pump();
      expect(find.text('2 个工具'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('tool-toggle-${tested.id}')));
      await tester.pumpAndSettle();
      expect(find.text('连接正常'), findsOneWidget);
      expect(find.text('发现 2 个工具'), findsOneWidget);
      expect(find.text('search_issues'), findsOneWidget);
      expect(find.text('get_file'), findsOneWidget);

      final secrets = makeRecord(
        id: 'mcp-secrets',
        toolName: 'manage_mcp',
        arguments: const {
          'action': 'request_secrets',
          'server': 'GitHub',
          'secretEnvKeys': ['GITHUB_TOKEN'],
        },
        result: jsonEncode({
          'action': 'request_secrets',
          'server': 'GitHub',
          'submitted': true,
          'configuredSecrets': ['GITHUB_TOKEN'],
        }),
      );
      await tester.pumpWidget(buildHarness(child: ToolCard(record: secrets)));
      await tester.pump();
      expect(find.text('配置 MCP 凭据'), findsOneWidget);
      expect(find.text('已保存 1 项'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('tool-toggle-${secrets.id}')));
      await tester.pumpAndSettle();
      expect(find.text('已安全保存'), findsOneWidget);
      expect(find.text('GITHUB_TOKEN'), findsOneWidget);
      expect(find.textContaining('configuredSecrets'), findsNothing);

      final imported = makeRecord(
        id: 'mcp-import',
        toolName: 'manage_mcp',
        status: ToolCallStatus.awaitingConfirmation,
        arguments: {
          'action': 'import_json',
          'json': jsonEncode({
            'mcpServers': {
              'filesystem': {
                'command': 'npx',
                'args': [
                  '-y',
                  '@modelcontextprotocol/server-filesystem',
                  '/workspace',
                ],
                'env': {'API_KEY': 'secret-value-must-hide'},
              },
            },
          }),
        },
      );
      await tester.pumpWidget(buildHarness(child: ToolCard(record: imported)));
      await tester.pump();
      expect(find.text('导入 MCP 配置'), findsOneWidget);
      expect(find.text('filesystem'), findsWidgets);
      expect(find.text('stdio'), findsOneWidget);
      expect(find.text('API_KEY'), findsOneWidget);
      expect(find.textContaining('secret-value-must-hide'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('mcp_search 与 mcp_call 工具卡片', () {
    testWidgets('mcp_search 展示精简工具清单与参数名，不倾倒 inputSchema JSON', (tester) async {
      final record = makeRecord(
        id: 'mcp-search-1',
        toolName: 'mcp_search',
        arguments: const {'query': 'issue', 'server': 'GitHub'},
        result: jsonEncode({
          'servers': [
            {'id': 's1', 'name': 'GitHub', 'toolCount': 12},
          ],
          'totalMatches': 1,
          'tools': [
            {
              'serverId': 's1',
              'serverName': 'GitHub',
              'toolName': 'search_issues',
              'description': '按仓库与关键字检索 GitHub Issue',
              'inputSchema': {
                'type': 'object',
                'properties': {
                  'owner': {'type': 'string'},
                  'repo': {'type': 'string'},
                  'q': {'type': 'string'},
                },
                'required': ['owner', 'repo'],
              },
            },
          ],
        }),
      );

      for (final dark in [false, true]) {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          buildHarness(
            child: ToolCard(record: record),
            dark: dark,
          ),
        );
        await tester.pump();

        expect(find.text('搜索 MCP 工具'), findsOneWidget);
        expect(find.text('1 个工具'), findsOneWidget);

        await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
        await tester.pumpAndSettle();

        expect(find.text('issue'), findsOneWidget);
        expect(find.text('服务：GitHub'), findsOneWidget);
        expect(find.text('命中 1 个工具'), findsOneWidget);
        expect(find.text('search_issues'), findsOneWidget);
        expect(find.text('参数：owner*, repo*, q'), findsOneWidget);
        expect(find.textContaining('inputSchema'), findsNothing);
        expect(find.textContaining('totalMatches'), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      }
    });

    testWidgets('mcp_call 拆封外层 server/tool/arguments 包装并渲染 MCP 卡片', (
      tester,
    ) async {
      final record = makeRecord(
        id: 'mcp-call-1',
        toolName: 'mcp_call',
        arguments: const {
          'server': 'GitHub',
          'tool': 'search_issues',
          'arguments': {'owner': 'flutter', 'repo': 'flutter'},
        },
        result: '找到 2 条相关 Issue',
      );

      await tester.pumpWidget(buildHarness(child: ToolCard(record: record)));
      await tester.pump();
      expect(find.text('调用 MCP 工具'), findsOneWidget);
      expect(find.text('GitHub · search_issues'), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('tool-toggle-${record.id}')));
      await tester.pumpAndSettle();

      expect(find.text('MCP'), findsOneWidget);
      expect(find.text('GitHub'), findsOneWidget);
      expect(find.text('search_issues'), findsOneWidget);
      expect(find.text('owner'), findsOneWidget);
      expect(find.text('flutter'), findsWidgets);
      expect(find.text('找到 2 条相关 Issue'), findsOneWidget);
      expect(find.text('参数'), findsNothing);
      expect(find.text('结果'), findsNothing);
      expect(find.textContaining('"server"'), findsNothing);

      // 待确认态仅展示参数与操作栏，不显示运行中骨架文案。
      final awaiting = makeRecord(
        id: 'mcp-call-wait',
        toolName: 'mcp_call',
        status: ToolCallStatus.awaitingConfirmation,
        arguments: const {
          'server': 'GitHub',
          'tool': 'create_issue',
          'arguments': {'title': 'Bug'},
        },
      );
      await tester.pumpWidget(
        buildHarness(child: ToolCard(record: awaiting), dark: true),
      );
      await tester.pump();
      expect(find.text('create_issue'), findsOneWidget);
      expect(find.text('Bug'), findsOneWidget);
      expect(find.textContaining('正在调用'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('流式扫描器与轮次编排同步', () {
    test('流式扫描器输出中文操作短标牌并支持 manage_mcp server 回退', () {
      final skillScanner = StreamingToolArgumentScanner()
        ..addFragment('{"action":"create","name":"my-skill"}');
      expect(
        skillScanner.snapshot(toolName: 'manage_skill', isMcp: false).target,
        '新建 · my-skill',
      );

      final mcpScanner = StreamingToolArgumentScanner()
        ..addFragment('{"action":"test","server":"GitHub"}');
      expect(
        mcpScanner.snapshot(toolName: 'manage_mcp', isMcp: false).target,
        '测试连接 · GitHub',
      );
    });

    test('mcp_search 归入只读查阅聚合，manage_skill/manage_mcp 正确映射针脚类型', () {
      final readSkill = makeRecord(
        id: 't1',
        toolName: 'read_skill',
        arguments: const {'name': 'review'},
        result: jsonEncode({'name': 'review', 'content': 'line1\nline2'}),
      );
      final mcpSearch = makeRecord(
        id: 't2',
        toolName: 'mcp_search',
        arguments: const {'query': 'issue'},
        result: jsonEncode({
          'totalMatches': 3,
          'tools': const [],
          'servers': const [],
        }),
      );
      final createSkill = makeRecord(
        id: 't3',
        toolName: 'manage_skill',
        arguments: const {'action': 'create', 'name': 'demo'},
      );
      final listMcp = makeRecord(
        id: 't4',
        toolName: 'manage_mcp',
        arguments: const {'action': 'list'},
      );

      expect(
        stitchKindForTool('manage_skill', record: createSkill),
        StitchKind.edit,
      );
      expect(stitchKindForTool('manage_mcp', record: listMcp), StitchKind.read);
      expect(
        stitchKindForTool('mcp_search', record: mcpSearch),
        StitchKind.read,
      );

      final message = ChatMessage(
        id: 'm1',
        conversationId: 'c1',
        role: ChatRole.assistant,
        parts: const [
          ToolCallPart(toolCallId: 't1'),
          ToolCallPart(toolCallId: 't2'),
          TextPart(text: '已查阅完成'),
        ],
        createdAt: DateTime(2026, 12, 8, 1, 0),
      );
      final choreography = compileTurnChoreography(
        message: message,
        isRunning: false,
        isError: false,
        showEndActions: true,
        records: {'t1': readSkill, 't2': mcpSearch},
      );
      final cluster = choreography.sections.first.rows.first;
      expect(cluster, isA<ClusterChoreographyRow>());
      final row = cluster as ClusterChoreographyRow;
      expect(row.summary, contains('读取 Skill'));
      expect(row.summary, contains('搜索 MCP'));
      expect(row.items[0].metric, '2 行');
      expect(row.items[1].metric, '3 个');
    });
  });
}
