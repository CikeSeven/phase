import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/agent_run.dart';
import 'package:phase/data/models/memory_entry.dart';
import 'package:phase/data/models/model_selection.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_permission.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/repositories/assistant_repository.dart';
import 'package:phase/data/repositories/mcp_server_repository.dart';
import 'package:phase/data/repositories/memory_repository.dart';
import 'package:phase/data/repositories/skill_repository.dart';
import 'package:phase/features/chat/context/read_history_tool.dart';
import 'package:phase/data/repositories/tool_call_repository.dart';
import 'package:phase/features/mcp/manage_mcp_tool.dart';
import 'package:phase/features/mcp/mcp_connections.dart';
import 'package:phase/features/mcp/mcp_management_service.dart';
import 'package:phase/features/mcp/mcp_proxy_tools.dart';
import 'package:phase/features/mcp/mcp_runtime.dart';
import 'package:phase/features/memory/memory_tools.dart';
import 'package:phase/features/skills/manage_skill_tool.dart';
import 'package:phase/features/skills/read_skill_tool.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_permission_policy.dart';
import 'package:phase/features/tools/tool_registry.dart';

import '../../support/fake_channel_driver.dart';
import 'tool_loop_harness.dart';

void main() {
  test('模式名称、描述与旧计划模式回退映射正确', () {
    expect(PermissionMode.values, [
      PermissionMode.basic,
      PermissionMode.fullAccess,
    ]);
    expect(PermissionMode.basic.label, '审批');
    expect(PermissionMode.fullAccess.label, '放行');
    expect(PermissionMode.basic.description, '仅放行只读操作');
    expect(PermissionMode.fullAccess.description, '无限制运行所有命令');
    expect(permissionModeFromName('basic'), PermissionMode.basic);
    expect(permissionModeFromName('fullAccess'), PermissionMode.fullAccess);
    expect(permissionModeFromName('plan'), PermissionMode.basic);
    expect(permissionModeFromName(null), PermissionMode.basic);
  });

  test('真实内置工具两档矩阵；应用列表只读，命令与安装同组', () {
    final driver = FakeChannelDriver();
    addTearDown(driver.dispose);
    final registry = buildBuiltInRegistry(
      httpFetch: (_) => throw StateError('no network'),
      platform: () => driver,
    );
    const askInBasic = {
      'write_file',
      'edit_file',
      'shell',
      'install_packages',
      ...applicationOperationTools,
      'http_request',
    };
    for (final tool in registry.tools) {
      expect(
        policyForMode(PermissionMode.basic, tool),
        askInBasic.contains(tool.name) ? ToolPolicy.ask : ToolPolicy.allow,
        reason: 'basic ${tool.name}',
      );
      expect(
        policyForMode(PermissionMode.fullAccess, tool),
        ToolPolicy.allow,
        reason: 'full ${tool.name}',
      );
    }
    expect(registry.byName('shell')!.policyKey, commandExecutionPolicyKey);
    expect(
      registry.byName('install_packages')!.policyKey,
      commandExecutionPolicyKey,
    );
  });

  test('调用级规则按实际动作匹配，deny/ask/allow 不被全权限越过', () {
    final driver = FakeChannelDriver();
    addTearDown(driver.dispose);
    final registry = buildBuiltInRegistry(
      httpFetch: (_) => throw StateError('no network'),
      platform: () => driver,
    );
    final http = registry.byName('http_request')!;
    final postRule = ToolPermissionRule(
      sourceKind: ToolSourceKind.builtIn,
      sourceId: 'builtIn',
      toolName: 'http_request',
      action: 'POST',
      policy: ToolPolicy.deny,
    );
    const getRule = ToolPermissionRule(
      sourceKind: ToolSourceKind.builtIn,
      sourceId: 'builtIn',
      toolName: 'http_request',
      action: 'GET',
      policy: ToolPolicy.ask,
    );
    final post = evaluateToolPermission(
      mode: PermissionMode.fullAccess,
      tool: http,
      arguments: {'url': 'https://example.com', 'method': 'POST'},
      snapshotPolicy: ToolPolicy.allow,
      rules: [postRule],
    );
    final get = evaluateToolPermission(
      mode: PermissionMode.fullAccess,
      tool: http,
      arguments: {'url': 'https://example.com', 'method': 'GET'},
      snapshotPolicy: ToolPolicy.allow,
      rules: [getRule],
    );
    expect(post.policy, ToolPolicy.deny);
    expect(post.reason, contains('禁止'));
    expect(get.policy, ToolPolicy.ask);
    expect(get.request.action, 'GET');
  });

  test('审批模式对通用 HTTP 默认询问，放行模式默认直接执行', () {
    final driver = FakeChannelDriver();
    addTearDown(driver.dispose);
    final registry = buildBuiltInRegistry(
      httpFetch: (_) => throw StateError('no network'),
      platform: () => driver,
    );
    final http = registry.byName('http_request')!;
    final basic = evaluateToolPermission(
      mode: PermissionMode.basic,
      tool: http,
      arguments: {'url': 'https://example.com', 'method': 'GET'},
      snapshotPolicy: ToolPolicy.ask,
    );
    final full = evaluateToolPermission(
      mode: PermissionMode.fullAccess,
      tool: http,
      arguments: {'url': 'https://example.com', 'method': 'GET'},
      snapshotPolicy: ToolPolicy.allow,
    );
    expect(basic.policy, ToolPolicy.ask);
    expect(basic.request.effects, contains(ToolEffect.networkRequest));
    expect(full.policy, ToolPolicy.allow);
    expect(full.reason, contains('放行'));
  });

  test('Skill 与 MCP 管理工具按 action 分级判定；只读工具放行、写操作在审批模式询问', () async {
    final h = await ToolLoopHarness.create(registry: ToolRegistry([]));
    final assistants = await h.container.read(
      assistantRepositoryProvider.future,
    );
    final assistant = await assistants.ensureDefault();
    final skills = await h.container.read(skillRepositoryProvider.future);
    final mcpRepo = await h.container.read(mcpServerRepositoryProvider.future);
    final connections = McpConnections();
    addTearDown(connections.close);
    final mcpService = McpManagementService(
      repository: mcpRepo,
      assistants: assistants,
      connections: connections,
    );

    final reader = ReadSkillTool(
      loadRepository: () async => skills,
      assistants: assistants,
      assistantId: assistant.id,
    );
    final manageSkill = ManageSkillTool(
      loadRepository: () async => skills,
      assistants: assistants,
      assistantId: assistant.id,
    );
    final manageMcp = ManageMcpTool(
      loadService: () async => mcpService,
      assistantId: assistant.id,
    );
    final mcpSearch = McpSearchTool(
      McpRunRuntime(
        run: AgentRun(
          id: 'run',
          conversationId: 'conv',
          inputMessageId: 'msg',
          assistantId: assistant.id,
          createdAt: DateTime(2026),
          configuration: const RunConfiguration(
            connection: RunConnection(
              profileId: 'p',
              protocol: 'openaiCompletions',
              baseUrl: 'https://example.test',
              requiresKey: false,
            ),
            modelSelection: ModelSelection(profileId: 'p', modelId: 'm'),
            systemPrompt: '',
          ),
        ),
        repository: mcpRepo,
        assistants: assistants,
        connections: connections,
      ),
    );
    final tools = [
      reader,
      mcpSearch,
      ReadHistoryTool(
        await h.conversations(),
        await h.container.read(toolCallRepositoryProvider.future),
      ),
      for (final write in [false, true])
        MemoryTool(
          repository: await h.container.read(memoryRepositoryProvider.future),
          assistants: assistants,
          assistantId: assistant.id,
          scope: MemoryScope.assistant,
          sourceMessageId: 'source',
          write: write,
        ),
    ];
    for (final tool in tools) {
      final mutating = tool is MemoryTool && tool.write;
      expect(
        policyForMode(PermissionMode.basic, tool),
        mutating ? ToolPolicy.ask : ToolPolicy.allow,
      );
      expect(policyForMode(PermissionMode.fullAccess, tool), ToolPolicy.allow);
    }

    // manage_skill: list 在审批模式自动放行，create/delete/import_github 询问。
    expect(
      evaluateToolPermission(
        mode: PermissionMode.basic,
        tool: manageSkill,
        arguments: const {'action': 'list'},
        snapshotPolicy: ToolPolicy.ask,
      ).policy,
      ToolPolicy.allow,
    );
    for (final action in ['create', 'update', 'delete', 'import_github']) {
      expect(
        evaluateToolPermission(
          mode: PermissionMode.basic,
          tool: manageSkill,
          arguments: {'action': action, 'name': 'demo'},
          snapshotPolicy: ToolPolicy.ask,
        ).policy,
        ToolPolicy.ask,
        reason: 'manage_skill $action in basic',
      );
      expect(
        evaluateToolPermission(
          mode: PermissionMode.fullAccess,
          tool: manageSkill,
          arguments: {'action': action, 'name': 'demo'},
          snapshotPolicy: ToolPolicy.allow,
        ).policy,
        ToolPolicy.allow,
        reason: 'manage_skill $action in fullAccess',
      );
    }

    // manage_mcp: list/test/request_secrets 在审批模式放行（request_secrets 自带交互安全底板），写操作询问。
    for (final action in ['list', 'test', 'request_secrets']) {
      expect(
        evaluateToolPermission(
          mode: PermissionMode.basic,
          tool: manageMcp,
          arguments: {'action': action},
          snapshotPolicy: ToolPolicy.ask,
        ).policy,
        ToolPolicy.allow,
        reason: 'manage_mcp $action in basic',
      );
    }
    for (final action in ['add', 'update', 'remove', 'import_json']) {
      expect(
        evaluateToolPermission(
          mode: PermissionMode.basic,
          tool: manageMcp,
          arguments: {'action': action, 'name': 'srv'},
          snapshotPolicy: ToolPolicy.ask,
        ).policy,
        ToolPolicy.ask,
        reason: 'manage_mcp $action in basic',
      );
    }
  });
}
