import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/datasources/local/artifact_storage.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/mcp_server_profile.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/mcp_server_repository.dart';
import 'package:phase/features/chat/runtime/chat_tool_runtime.dart';
import 'package:phase/features/mcp/manage_mcp_tool.dart';
import 'package:phase/features/mcp/mcp_client.dart';
import 'package:phase/features/mcp/mcp_config_import.dart';
import 'package:phase/features/mcp/mcp_connections.dart';
import 'package:phase/features/mcp/mcp_management_service.dart';
import 'package:phase/features/mcp/mcp_proxy_tools.dart';
import 'package:phase/features/mcp/mcp_runtime.dart';
import 'package:phase/features/mcp/mcp_secret_request.dart';
import 'package:phase/features/tools/tool.dart';

import '../../support/fake_secure_storage.dart';
import '../../support/test_database.dart';
import 'mcp_memory_transport.dart';

void main() {
  late AppDatabase db;
  late FakeSecureStorage secureStorage;
  late McpServerRepository repository;
  late AssistantRepository assistants;
  late McpMemoryTransport transport;
  late McpConnections connections;
  late McpManagementService service;
  late String assistantId;
  late ToolContext context;

  setUp(() async {
    final fixture = createTestDatabase(name: 'manage_mcp');
    db = fixture.database;
    secureStorage = FakeSecureStorage();
    repository = McpServerRepository(db, SecureKeyStorage(secureStorage));
    assistants = AssistantRepository(db);
    assistantId = (await assistants.ensureDefault()).id;
    transport = McpMemoryTransport();
    connections = McpConnections(
      createClient: (profile, bearer, headers) => McpHttpClient(
        profile,
        bearer: bearer,
        headers: headers,
        dio: Dio()..httpClientAdapter = transport,
      ),
    );
    service = McpManagementService(
      repository: repository,
      assistants: assistants,
      connections: connections,
    );
    context = ToolContext(
      conversationId: 'conv-1',
      runId: 'run-1',
      toolCallId: 'call-1',
      storage: ArtifactStorage(
        root: fixture.directory,
        loadAttachments: (_) async => const [],
        saveAttachment: (_) async {},
      ),
      attachments: const [],
    );
    addTearDown(() async {
      await connections.close();
      await db.close();
      fixture.directory.deleteSync(recursive: true);
    });
  });

  test('parseMcpConfigImport 解析标准 mcpServers 并区分内联凭据与占位符', () {
    const raw = '''
{
  "mcpServers": {
    "github": {
      "command": "npx",
      "args": ["-y", "@modelcontextprotocol/server-github"],
      "env": {
        "GITHUB_TOKEN": "ghp_real_secret_value",
        "LOG_LEVEL": "info"
      }
    },
    "remote-api": {
      "url": "https://api.example.test/mcp?version=2",
      "headers": {
        "Authorization": "Bearer <YOUR_TOKEN>",
        "X-Workspace": "team-a"
      }
    }
  }
}
''';

    // UI 导入（acceptInlineSecrets: true）：真值入安全存储，占位符标记待补充。
    final uiParsed = parseMcpConfigImport(raw, acceptInlineSecrets: true);
    expect(uiParsed, hasLength(2));
    expect(uiParsed[0].profile.transport, McpTransport.stdio);
    expect(uiParsed[0].profile.command!.executable, 'npx');
    expect(uiParsed[0].profile.command!.environment, {'LOG_LEVEL': 'info'});
    expect(uiParsed[0].inlineEnvSecrets, {
      'GITHUB_TOKEN': 'ghp_real_secret_value',
    });
    expect(uiParsed[1].profile.transport, McpTransport.streamableHttp);
    expect(uiParsed[1].missingBearer, isTrue);
    expect(uiParsed[1].inlineHeaders, {'X-Workspace': 'team-a'});

    // AI 导入（acceptInlineSecrets: false）：绝不接收内联明文，全部转成待安全输入项。
    final aiParsed = parseMcpConfigImport(raw, acceptInlineSecrets: false);
    expect(aiParsed[0].inlineEnvSecrets, isEmpty);
    expect(aiParsed[0].missingEnvSecretKeys, ['GITHUB_TOKEN']);
    expect(aiParsed[1].missingBearer, isTrue);

    expect(
      () => parseMcpConfigImport('{invalid'),
      throwsA(isA<OperationFailure>()),
    );
  });

  test('manage_mcp 端到端：add / list 脱敏 / request_secrets 安全落盘 / test / update 清旧密钥 / remove', () async {
    McpSecretInputRequest? capturedRequest;
    var mutated = 0;
    final tool = ManageMcpTool(
      loadService: () async => service,
      assistantId: assistantId,
      requestSecrets: (req, _) async {
        capturedRequest = req;
        return const McpSecretInputResult(
          submitted: true,
          bearer: 'super-secret-bearer',
          headers: {'X-Api-Key': 'super-secret-header'},
        );
      },
      onMutated: () => mutated++,
    );

    // 1. 添加 HTTP MCP 服务（含 query 参数；add 阶段关闭自动测连以便单独验证 request_secrets）
    final added = await tool.execute(
      {
        'action': 'add',
        'name': 'sample-mcp',
        'transport': 'streamableHttp',
        'url': 'https://mcp.test/mcp?token=query-secret',
        'requiresBearer': true,
        'autoTest': false,
      },
      context,
      RunCancellation(),
    );
    expect(added.ok, isTrue);
    expect(mutated, 1);
    expect(added.content, isNot(contains('query-secret')));

    // 2. request_secrets 弹出宿主输入并直接写安全存储，绝不把明文返给模型
    final secretOutcome = await tool.execute(
      {
        'action': 'request_secrets',
        'server': 'sample-mcp',
        'requiresBearer': true,
        'secretHeaderKeys': ['X-Api-Key'],
        'autoTest': false,
      },
      context,
      RunCancellation(),
    );
    expect(secretOutcome.ok, isTrue);
    expect(capturedRequest, isNotNull);
    expect(capturedRequest!.serverName, 'sample-mcp');
    expect(secretOutcome.content, contains('Authorization (Bearer)'));
    expect(secretOutcome.content, contains('X-Api-Key'));
    expect(secretOutcome.content, isNot(contains('super-secret-bearer')));
    expect(secretOutcome.content, isNot(contains('super-secret-header')));

    final savedEntry = (await repository.findByNameOrId('sample-mcp'))!;
    expect(
      await repository.readBearer(savedEntry.profile),
      'super-secret-bearer',
    );
    expect(await repository.readHeaders(savedEntry.profile), {
      'X-Api-Key': 'super-secret-header',
    });

    // 3. test 测试连接并保存发现的工具
    final tested = await tool.execute(
      {'action': 'test', 'server': 'sample-mcp'},
      context,
      RunCancellation(),
    );
    expect(tested.ok, isTrue);
    final testJson = jsonDecode(tested.content) as Map<String, dynamic>;
    expect(testJson['ok'], isTrue);
    expect(testJson['toolCount'], 1);

    // 4. list 返回脱敏摘要，不包含任何密文
    final listed = await tool.execute(
      {'action': 'list'},
      context,
      RunCancellation(),
    );
    expect(listed.ok, isTrue);
    expect(listed.content, isNot(contains('super-secret')));
    expect(listed.content, isNot(contains('query-secret')));
    expect(listed.content, contains('https://mcp.test/mcp'));

    // 5. update 修改 url 时强制清空旧凭据，防止密钥重定向
    final updated = await tool.execute(
      {
        'action': 'update',
        'server': 'sample-mcp',
        'url': 'https://another-host.test/mcp',
        'autoTest': false,
      },
      context,
      RunCancellation(),
    );
    expect(updated.ok, isTrue);
    final afterUpdate = (await repository.findByNameOrId('sample-mcp'))!;
    expect(afterUpdate.profile.credentialRef, isNull);
    expect(afterUpdate.profile.headerRefs, isEmpty);
    expect(await repository.readBearer(afterUpdate.profile), isNull);

    // 6. remove 删除服务并解绑助手
    final removed = await tool.execute(
      {'action': 'remove', 'server': 'sample-mcp'},
      context,
      RunCancellation(),
    );
    expect(removed.ok, isTrue);
    expect(await repository.findByNameOrId('sample-mcp'), isNull);
    expect((await assistants.getById(assistantId))!.mcpServerIds, isEmpty);
  });

  test('request_secrets 用户取消时明确回报未提交且不写入凭据', () async {
    await service.saveServer(
      transport.profile(),
      bindAssistantId: assistantId,
      bindToAssistant: true,
    );
    final tool = ManageMcpTool(
      loadService: () async => service,
      assistantId: assistantId,
      requestSecrets: (_, _) async => const McpSecretInputResult.cancelled(),
    );
    final outcome = await tool.execute(
      {
        'action': 'request_secrets',
        'server': transport.profile().name,
        'requiresBearer': true,
      },
      context,
      RunCancellation(),
    );
    expect(outcome.ok, isTrue);
    final payload = jsonDecode(outcome.content) as Map<String, dynamic>;
    expect(payload['submitted'], isFalse);
    expect(secureStorage.values, isEmpty);
  });

  test('shouldUseMcpProxy 阈值判断与 mcp_search / mcp_call 按需代理调用', () async {
    final saved = await repository.save(transport.profile());
    final discovery = await connections.create(
      saved,
      bearer: null,
      headers: const {},
    );
    final tools = await discovery.connect(RunCancellation());
    await repository.saveCatalog(saved, tools, discovery.protocolVersion!);
    await connections.release(discovery);
    await assistants.save(
      (await assistants.getById(assistantId))!
          .copyWith(mcpServerIds: {saved.id}),
    );
    final entry = (await repository.get(saved.id))!;

    // 1 个工具：auto 直连，proxy 代理
    expect(shouldUseMcpProxy(McpToolExposureMode.auto, [entry]), isFalse);
    expect(shouldUseMcpProxy(McpToolExposureMode.direct, [entry]), isFalse);
    expect(shouldUseMcpProxy(McpToolExposureMode.proxy, [entry]), isTrue);

    // 13 个工具：auto 切为代理，direct 仍直连
    final manyTools = [
      for (var i = 0; i < mcpAutoProxyThreshold + 1; i++)
        ToolSnapshot(
          name: 'mcp__sample__tool_$i',
          description: '工具 $i',
          inputSchema: const {'type': 'object', 'properties': {}},
          source: ToolSource(
            kind: ToolSourceKind.mcp,
            id: saved.id,
            originalName: 'tool_$i',
            definitionRevision: 'rev-$i',
          ),
        ),
    ];
    final manyEntry = McpServerEntry(
      profile: saved,
      tools: manyTools,
      protocolVersion: '2025-06-18',
    );
    expect(shouldUseMcpProxy(McpToolExposureMode.auto, [manyEntry]), isTrue);
    expect(shouldUseMcpProxy(McpToolExposureMode.direct, [manyEntry]), isFalse);

    final runtime = McpRunRuntime(
      run: AgentRun(
        id: 'run-1',
        conversationId: 'conv-1',
        inputMessageId: 'msg-1',
        assistantId: assistantId,
        createdAt: DateTime(2026),
        configuration: RunConfiguration(
          connection: const RunConnection(
            profileId: 'p',
            protocol: 'openaiCompletions',
            baseUrl: 'https://example.test',
            requiresKey: false,
          ),
          modelSelection: const ModelSelection(profileId: 'p', modelId: 'm'),
          systemPrompt: '',
          toolSnapshots: tools,
          mcpServers: [saved],
        ),
      ),
      repository: repository,
      assistants: assistants,
      connections: connections,
      initialEntries: [entry],
    );
    addTearDown(runtime.close);

    final search = McpSearchTool(runtime);
    final searchRes = await search.execute(
      {'query': 'sample'},
      context,
      RunCancellation(),
    );
    expect(searchRes.ok, isTrue);
    final searchJson = jsonDecode(searchRes.content) as Map<String, dynamic>;
    expect(searchJson['totalMatches'], 1);
    expect((searchJson['tools'] as List).single['toolName'], 'read_sample');

    final call = McpCallTool(runtime);
    final callRes = await call.execute(
      {'server': saved.name, 'tool': 'read_sample', 'arguments': {}},
      ToolContext(
        conversationId: 'conv-1',
        runId: 'run-1',
        toolCallId: 'call-2',
        storage: context.storage,
        attachments: const [],
        confirmed: true,
      ),
      RunCancellation(),
    );
    expect(callRes.ok, isTrue);
    expect(callRes.content, contains('月相记录'));

    final missing = await call.execute(
      {'server': saved.name, 'tool': 'no_such_tool'},
      context,
      RunCancellation(),
    );
    expect(missing.ok, isFalse);
  });
}
