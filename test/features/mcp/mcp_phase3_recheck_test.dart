import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/artifact_storage.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/mcp_server_profile.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_permission.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/repositories/agent_run_repository.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/conversation_repository.dart';
import 'package:phase/data/repositories/mcp_server_repository.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/mcp/mcp_client.dart';
import 'package:phase/features/mcp/mcp_connections.dart';
import 'package:phase/features/mcp/mcp_proxy_tools.dart';
import 'package:phase/features/mcp/mcp_runtime.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_executor.dart';
import 'package:phase/features/tools/tool_permission_grants.dart';
import 'package:phase/features/tools/tool_permission_policy.dart';

import '../../support/fake_secure_storage.dart';
import '../../support/test_database.dart';
import 'mcp_memory_transport.dart';

void main() {
  late AppDatabase db;
  late McpServerRepository repository;
  late AssistantRepository assistants;
  late ToolCallRepository toolCalls;
  late McpMemoryTransport transport;
  late int connectionCreateCount;
  late McpConnections connections;
  late String assistantId;
  late ToolContext context;
  late ToolStorage storage;
  late Directory fixtureDir;

  setUp(() async {
    final fixture = createTestDatabase(name: 'mcp_phase3_recheck');
    fixtureDir = fixture.directory;
    db = fixture.database;
    repository = McpServerRepository(db, SecureKeyStorage(FakeSecureStorage()));
    assistants = AssistantRepository(db);
    toolCalls = ToolCallRepository(db);
    assistantId = (await assistants.ensureDefault()).id;
    transport = McpMemoryTransport();
    connectionCreateCount = 0;
    connections = McpConnections(
      createClient: (profile, bearer, headers) {
        connectionCreateCount++;
        return McpHttpClient(
          profile,
          bearer: bearer,
          headers: headers,
          dio: Dio()..httpClientAdapter = transport,
        );
      },
    );
    storage = ArtifactStorage(
      root: fixture.directory,
      loadAttachments: (_) async => const [],
      saveAttachment: (_) async {},
    );
    context = ToolContext(
      conversationId: 'conv-1',
      runId: 'run-1',
      toolCallId: 'call-1',
      storage: storage,
      attachments: const [],
      confirmed: true,
    );
    addTearDown(() async {
      await connections.close();
      await db.close();
      fixture.directory.deleteSync(recursive: true);
    });
  });

  Future<(McpServerProfile, ToolSnapshot, McpRunRuntime)> setupServer({
    String id = 'srv-1',
    String name = 'github',
    String revision = 'rev-1',
    bool bindToAssistant = true,
    String conversationId = 'conv-1',
  }) async {
    final profile = await repository.save(
      McpServerProfile(
        id: id,
        name: name,
        endpoint: 'https://mcp.example.com/$id',
        enabled: true,
        definitionRevision: revision,
        createdAt: DateTime(2026, 12, 18),
        updatedAt: DateTime(2026, 12, 18),
      ),
    );
    final snapshot = ToolSnapshot(
      name: 'mcp:$id:create_issue',
      description: '创建 Issue',
      inputSchema: const {
        'type': 'object',
        'properties': {
          'title': {'type': 'string'},
          'count': {'type': 'integer'},
        },
        'required': ['title'],
      },
      source: ToolSource(
        kind: ToolSourceKind.mcp,
        id: id,
        originalName: 'create_issue',
        definitionRevision: revision,
      ),
    );
    await repository.saveCatalog(profile, [snapshot], '2025-11-25');
    final assistant = (await assistants.getById(assistantId))!;
    await assistants.save(
      assistant.copyWith(mcpServerIds: bindToAssistant ? {id} : const {}),
    );
    final run = AgentRun(
      id: 'run-1',
      conversationId: conversationId,
      assistantId: assistantId,
      inputMessageId: 'msg-1',
      configuration: RunConfiguration(
        connection: const RunConnection(
          profileId: 'p1',
          protocol: 'openaiCompletions',
          baseUrl: 'https://api.example.com/v1',
          requiresKey: true,
        ),
        modelSelection: const ModelSelection(profileId: 'p1', modelId: 'm1'),
        systemPrompt: 'test',
        enabledTools: const {'mcp_search', 'mcp_call'},
        mcpServers: [profile],
        toolSnapshots: [snapshot],
      ),
      createdAt: DateTime(2026, 12, 18),
    );
    final runtime = McpRunRuntime(
      run: run,
      repository: repository,
      assistants: assistants,
      connections: connections,
      initialEntries: [
        McpServerEntry(profile: profile, tools: [snapshot]),
      ],
    );
    return (profile, snapshot, runtime);
  }

  test('McpCallTool.validateArguments 在确认前拦截不存在目标及缺失必填参数', () async {
    final (_, _, runtime) = await setupServer();
    final callTool = McpCallTool(runtime);

    expect(
      callTool.validateArguments({'server': 'github', 'tool': 'missing'}),
      contains('未在已启用 MCP 服务中找到'),
    );
    expect(
      callTool.validateArguments({
        'server': 'github',
        'tool': 'create_issue',
        'arguments': <String, dynamic>{},
      }),
      contains('title'),
    );
    expect(
      callTool.validateArguments({
        'server': 'github',
        'tool': 'create_issue',
        'arguments': {'title': 'ok', 'count': 'not-an-int'},
      }),
      contains('integer'),
    );
    expect(
      callTool.validateArguments({
        'server': 'github',
        'tool': 'create_issue',
        'arguments': {'title': 'ok', 'count': 3},
      }),
      isNull,
    );
  });

  test('mcp_call 审批前复核解绑/停用服务：不弹窗、不建立连接', () async {
    final convRepo = ConversationRepository(
      db,
      workspaces: WorkspaceRepository(db, fixtureDir),
    );
    final runRepo = AgentRunRepository(db);
    final conv = await convRepo.createConversation(
      title: '测试会话',
      assistantId: assistantId,
    );
    final (_, _, runtime) = await setupServer(
      bindToAssistant: false,
      conversationId: conv.id,
    );
    await convRepo.appendMessage(
      ChatMessage(
        id: 'msg-1',
        conversationId: conv.id,
        role: ChatRole.user,
        parts: const [TextPart(text: 'hi')],
        createdAt: DateTime(2026, 12, 18),
      ),
    );
    await convRepo.appendMessage(
      ChatMessage(
        id: 'a-1',
        conversationId: conv.id,
        parentId: 'msg-1',
        role: ChatRole.assistant,
        parts: const [TextPart(text: '')],
        createdAt: DateTime(2026, 12, 18),
      ),
    );
    await runRepo.create(runtime.run);
    final callTool = McpCallTool(runtime);
    var confirmCalls = 0;

    final executor = ToolExecutor(
      registry: ToolRegistry([callTool]),
      toolCalls: toolCalls,
      permissionMode: PermissionMode.basic,
      currentPolicy: (tool, arguments) async {
        if (tool is McpCallTool) {
          final target = tool.resolveTarget(arguments);
          if (target != null) {
            await runtime.checkAvailable(target.$2);
            return runtime.currentPolicy(target.$2);
          }
        }
        return ToolPolicy.allow;
      },
      onConfirmationRequired: (_) async {
        confirmCalls++;
        return ToolDecision.approved;
      },
    );

    final result = await executor.execute(
      ToolExecutionRequest(
        runId: 'run-1',
        assistantMessageId: 'a-1',
        toolName: 'mcp_call',
        arguments: const {
          'server': 'github',
          'tool': 'create_issue',
          'arguments': {'title': 'bug'},
        },
        channel: ExecutionChannel.app,
        conversationId: conv.id,
        attachments: const [],
        storage: storage,
        enabledTools: const {'mcp_call'},
        toolPolicies: const {'mcp_call': ToolPolicy.ask},
      ),
      RunCancellation(),
    );

    expect(result.record.status, ToolCallStatus.rejected);
    expect(confirmCalls, 0);
    expect(connectionCreateCount, 0);
  });

  test(
    'McpRunRuntime._invokeSnapshot 与 readResource/getPrompt 解绑后零连接建立',
    () async {
      final (_, _, runtime) = await setupServer(bindToAssistant: false);

      final invokeOutcome = await runtime.invokeByServerAndTool(
        'github',
        'create_issue',
        const {'title': 'x'},
        context,
        RunCancellation(),
      );
      expect(invokeOutcome.ok, isFalse);
      expect(invokeOutcome.errorCode, 'policyChanged');
      await expectLater(
        () => runtime.readResource(
          'github',
          'file:///README.md',
          RunCancellation(),
          context,
        ),
        throwsA(
          isA<McpFailure>().having((e) => e.code, 'code', 'policyChanged'),
        ),
      );
      await expectLater(
        () => runtime.getPrompt(
          'github',
          'summarize',
          const {},
          RunCancellation(),
          context,
        ),
        throwsA(
          isA<McpFailure>().having((e) => e.code, 'code', 'policyChanged'),
        ),
      );
      expect(connectionCreateCount, 0);
    },
  );

  test('ToolPermissionGrants 锁定 mcp_call 目标 ToolSnapshot.definitionRevision，目标修订变化后旧授权失效', () async {
    final (profile, snapshotV1, runtime) = await setupServer(revision: 'rev-1');
    final callTool = McpCallTool(runtime);
    final grants = ToolPermissionGrants();
    final cancel = RunCancellation();
    grants.bind('run-1', cancel);

    const args = {
      'server': 'github',
      'tool': 'create_issue',
      'arguments': {'title': 'hello'},
    };
    final record = ToolCallRecord(
      id: 'call-1',
      runId: 'run-1',
      assistantMessageId: 'a-1',
      toolName: 'mcp_call',
      arguments: args,
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.ask,
      status: ToolCallStatus.prepared,
      createdAt: DateTime(2026, 12, 18),
    );
    final decision = evaluateToolPermission(
      mode: PermissionMode.basic,
      tool: callTool,
      arguments: args,
      snapshotPolicy: ToolPolicy.ask,
    );
    final grant = grants.issue(
      record: record,
      tool: callTool,
      decision: decision,
      scope: PermissionGrantScope.once,
      rulesRevision: 'rules-1',
      registry: ToolRegistry([callTool]),
      enabledTools: const {'mcp_call'},
    );
    expect(
      grants.covers(
        grant,
        record: record,
        tool: callTool,
        decision: decision,
        rulesRevision: 'rules-1',
      ),
      isTrue,
    );

    // 模拟目标 MCP 工具重载并变更定义修订 → 旧授权立即失效
    final snapshotV2 = ToolSnapshot(
      name: snapshotV1.name,
      description: '创建 Issue（已变更）',
      inputSchema: snapshotV1.inputSchema,
      source: ToolSource(
        kind: ToolSourceKind.mcp,
        id: profile.id,
        originalName: 'create_issue',
        definitionRevision: 'rev-2',
      ),
    );
    await runtime.reload([
      McpServerEntry(profile: profile, tools: [snapshotV2]),
    ]);
    expect(
      grants.covers(
        grant,
        record: record,
        tool: callTool,
        decision: decision,
        rulesRevision: 'rules-1',
      ),
      isFalse,
    );
  });

  test('McpServerRepository.list 固定按 id 升序输出，确保跨次序列化顺序稳定', () async {
    for (final id in ['srv-z', 'srv-a', 'srv-m']) {
      await repository.save(
        McpServerProfile(
          id: id,
          name: 'name-$id',
          endpoint: 'https://mcp.example.com/$id',
          enabled: true,
          definitionRevision: 'rev-$id',
          createdAt: DateTime(2026, 12, 18),
          updatedAt: DateTime(2026, 12, 18),
        ),
      );
    }
    final listed = await repository.list();
    expect([for (final e in listed) e.profile.id], ['srv-a', 'srv-m', 'srv-z']);
  });
}
