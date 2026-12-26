import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/settings_storage.dart';
import 'package:phase/data/models/conversation_mode.dart';
import 'package:phase/data/models/mcp_server_profile.dart';
import 'package:phase/data/models/permission_mode.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_discovery_strategy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/chat/context/context_configuration.dart';
import 'package:phase/features/chat/runtime/chat_run_factory.dart';
import 'package:phase/features/tools/file_tools.dart';
import 'package:phase/features/tools/http_tool.dart';
import 'package:phase/features/tools/tool_discovery_layers.dart';
import 'package:phase/features/tools/tool_registry.dart';
import 'package:phase/features/tools/tool_search_tool.dart';

import '../../support/fake_channel_driver.dart';
import '../workspace/local_process_driver.dart';
import 'tool_loop_harness.dart';

void main() {
  group('Phase 8 · T1–T4 工具分层与 auto 自动策略路由', () {
    test('auto 策略按工具总数、有效窗口与 Schema 占比精准路由，小工具集自动回退 direct', () {
      // ≤12 个工具自动回退 direct，避免为省极少 Token 多走一轮发现
      expect(
        ToolDiscoveryLayers.resolveEffectiveStrategy(
          configured: ToolDiscoveryStrategy.auto,
          contextWindowTokens: 32000,
          totalToolCount: 10,
          totalSchemaBytes: 8000,
          activeMcpToolCount: 0,
        ),
        ToolDiscoveryStrategy.direct,
      );

      // 弱发现兼容模型强制回退 direct
      expect(
        ToolDiscoveryLayers.resolveEffectiveStrategy(
          configured: ToolDiscoveryStrategy.auto,
          contextWindowTokens: 32000,
          totalToolCount: 30,
          totalSchemaBytes: 40000,
          activeMcpToolCount: 12,
          weakDiscoveryCompat: true,
        ),
        ToolDiscoveryStrategy.direct,
      );

      // 标准 128K 窗口 + >12 工具 → hybrid
      expect(
        ToolDiscoveryLayers.resolveEffectiveStrategy(
          configured: ToolDiscoveryStrategy.auto,
          contextWindowTokens: 128000,
          totalToolCount: 14,
          totalSchemaBytes: 18000,
          activeMcpToolCount: 0,
        ),
        ToolDiscoveryStrategy.hybrid,
      );

      // 超大窗口（200K）但总工具数 > 16 → hybrid
      expect(
        ToolDiscoveryLayers.resolveEffectiveStrategy(
          configured: ToolDiscoveryStrategy.auto,
          contextWindowTokens: 200000,
          totalToolCount: 24,
          totalSchemaBytes: 28000,
          activeMcpToolCount: 4,
        ),
        ToolDiscoveryStrategy.hybrid,
      );

      // 超大窗口（1M）+ 16 工具 + 13 MCP（超 mcpAutoProxyThreshold=12 且未超 hybrid 阈值）→ mcpProxyOnly
      expect(
        ToolDiscoveryLayers.resolveEffectiveStrategy(
          configured: ToolDiscoveryStrategy.auto,
          contextWindowTokens: 1000000,
          totalToolCount: 16,
          totalSchemaBytes: 12000,
          activeMcpToolCount: 13,
        ),
        ToolDiscoveryStrategy.mcpProxyOnly,
      );

      // 手动配置优先生效
      for (final explicit in const [
        ToolDiscoveryStrategy.direct,
        ToolDiscoveryStrategy.mcpProxyOnly,
        ToolDiscoveryStrategy.hybrid,
      ]) {
        expect(
          ToolDiscoveryLayers.resolveEffectiveStrategy(
            configured: explicit,
            contextWindowTokens: 32000,
            totalToolCount: 5,
            totalSchemaBytes: 2000,
            activeMcpToolCount: 0,
          ),
          explicit,
        );
      }
    });

    test('Chat 与 Agent 模式 T1–T4 分层准确，T2 按状态确定性晋升', () {
      const authorized = {
        'web_search',
        'web_fetch',
        'read_history',
        'read_memory',
        'write_memory',
        'update_memory',
        'delete_memory',
        'read_ui_spec',
        'ask_question',
        'read_file',
        'write_file',
        'edit_file',
        'list_files',
        'grep',
        'find',
        'shell',
        'system_info',
        'task_list',
        'task_output',
        'task_stop',
        'browser',
        'http_request',
        'manage_mcp',
        'manage_skill',
        'delegate_task',
        'open_app',
        'capture_screen',
        'root_display',
      };

      // Chat 空闲态：核心 T1（含 read_file 与 shell）首轮直出，写入/浏览器/设备操控沉入 T3
      final chatIdle = ToolDiscoveryLayers.partitionBuiltIns(
        authorizedBuiltInNames: authorized,
        conversationMode: ConversationMode.chat,
        effectiveStrategy: ToolDiscoveryStrategy.hybrid,
      );
      expect(
        chatIdle.exposedNames,
        containsAll([
          'web_search',
          'read_history',
          'read_memory',
          'read_file',
          'shell',
          'ask_question',
        ]),
      );
      expect(chatIdle.tiers['shell'], ToolDiscoveryTier.t1AlwaysOn);
      expect(
        chatIdle.deferredNames,
        containsAll([
          'edit_file',
          'browser',
          'http_request',
          'open_app',
          'capture_screen',
          'delegate_task',
        ]),
      );
      expect(chatIdle.deferredNames, isNot(contains('read_file')));
      expect(chatIdle.deferredNames, isNot(contains('shell')));

      // Agent 常规态：工作区核心文件与搜索/终端处于 T1，重型低频（browser/device/http/manage_*）处于 T3
      final agentBase = ToolDiscoveryLayers.partitionBuiltIns(
        authorizedBuiltInNames: authorized,
        conversationMode: ConversationMode.agent,
        effectiveStrategy: ToolDiscoveryStrategy.hybrid,
      );
      expect(
        agentBase.exposedNames,
        containsAll([
          'read_file',
          'edit_file',
          'write_file',
          'list_files',
          'grep',
          'find',
          'shell',
          'system_info',
        ]),
      );
      expect(
        agentBase.deferredNames,
        containsAll(['browser', 'http_request', 'open_app', 'manage_mcp']),
      );

      // T2 确定性晋升：有活跃后台任务、活跃浏览器会话、活跃虚拟屏与记忆管理线索 → 零发现轮次直出
      final promoted = ToolDiscoveryLayers.partitionBuiltIns(
        authorizedBuiltInNames: authorized,
        conversationMode: ConversationMode.chat,
        effectiveStrategy: ToolDiscoveryStrategy.hybrid,
        promotion: const ToolPromotionContext(
          hasActiveOrPendingTasks: true,
          hasActiveBrowserSession: true,
          hasActiveVirtualDisplay: true,
          memoryManagementCue: true,
        ),
        activatedDeferredTools: const {'http_request'},
      );
      expect(
        promoted.exposedNames,
        containsAll([
          'task_list',
          'task_output',
          'task_stop',
          'browser',
          'root_display',
          'capture_screen',
          'update_memory',
          'delete_memory',
          'http_request',
        ]),
      );
      expect(promoted.tiers['browser'], ToolDiscoveryTier.t2ContextPromoted);
      expect(
        promoted.tiers['http_request'],
        ToolDiscoveryTier.t4SessionActivated,
      );
    });

    test('精简能力索引按实际可用域动态拼接，桌面端不提设备控制，无 MCP 不提 MCP', () {
      final desktopNoMcp = ToolDiscoveryLayers.buildCompactCapabilityIndex(
        deferredBuiltInNames: const {'browser', 'http_request', 'manage_skill'},
        activeMcpEntries: const [],
        usesUnifiedToolSearch: true,
        usesMcpProxy: false,
      );
      expect(desktopNoMcp, isNotNull);
      expect(desktopNoMcp, contains('tool_search'));
      expect(desktopNoMcp, contains('内置网页浏览器'));
      expect(desktopNoMcp, contains('HTTP 接口请求'));
      expect(desktopNoMcp, isNot(contains('Android')));
      expect(desktopNoMcp, isNot(contains('MCP 服务')));

      final withMcp = ToolDiscoveryLayers.buildCompactCapabilityIndex(
        deferredBuiltInNames: const {'open_app', 'capture_screen'},
        activeMcpEntries: [
          McpServerEntry(
            profile: McpServerProfile(
              id: 'gh',
              name: 'GitHub',
              transport: McpTransport.streamableHttp,
              endpoint: 'https://mcp.example.test',
              definitionRevision: 'rev-s1',
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026),
            ),
            tools: [
              ToolSnapshot(
                name: 'mcp__gh__list_prs',
                description: 'list PRs',
                inputSchema: const {'type': 'object'},
                source: const ToolSource(
                  kind: ToolSourceKind.mcp,
                  id: 'gh',
                  originalName: 'list_prs',
                  definitionRevision: 'rev1',
                ),
              ),
            ],
          ),
        ],
        usesUnifiedToolSearch: true,
        usesMcpProxy: true,
      );
      expect(withMcp, contains('Android 设备与应用操控'));
      expect(withMcp, contains('GitHub（1 项）'));
      expect(withMcp, contains('mcp_call'));
    });
  });

  group('Phase 8 · tool_search 轮间原生激活、权限隔离与压缩后重发现', () {
    test('hybrid 模式下首轮精简暴露，tool_search 命中后下轮原生激活并走完整权限审批', () async {
      final driver = FakeChannelDriver();
      addTearDown(driver.dispose);
      final fetchedUrls = <String>[];
      final registry = buildBuiltInRegistry(
        platform: () => driver,
        httpFetch: (request) async {
          fetchedUrls.add(request.uri.toString());
          return HttpFetchResult(
            statusCode: 200,
            body: utf8.encode('{"ok":true}'),
            truncated: false,
          );
        },
      );
      final h = await ToolLoopHarness.create(
        registry: registry,
        models: const [
          ProfileModel(
            id: 'model-a',
            enabled: true,
            supportsImages: false, // 明确关闭视觉，验证 tool_search 严守权限边界不暴露截图
            contextWindow: 128000,
          ),
        ],
      );
      await h.container
          .read(settingsStorageProvider)
          .writeToolDiscoveryStrategy(ToolDiscoveryStrategy.hybrid);

      var confirmCount = 0;
      String? confirmedToolName;
      h.onConfirmation = (request) async {
        confirmCount++;
        confirmedToolName = request.record.toolName;
        return ToolDecision.approved;
      };

      h.provider.turns.addAll([
        // 第 1 轮：检索 HTTP 工具并自动激活
        toolTurn(
          callId: 'discover_http',
          toolName: ToolSearchTool.toolName,
          arguments: jsonEncode({'query': 'http', 'includeSchema': true}),
        ),
        // 第 2 轮：原生直接调用已激活的 http_request（仍须走审批！）
        toolTurn(
          callId: 'call_http',
          toolName: 'http_request',
          arguments: jsonEncode({
            'url': 'https://api.example.test/health',
            'method': 'GET',
          }),
        ),
        // 第 3 轮：模拟压缩后重查同一工具定义，以及尝试搜索未授权的 capture_screen
        multiToolTurn([
          (
            callId: 'rediscover_http',
            toolName: ToolSearchTool.toolName,
            arguments: jsonEncode({
              'tool': 'http_request',
              'includeSchema': true,
            }),
          ),
          (
            callId: 'probe_unauthorized',
            toolName: ToolSearchTool.toolName,
            arguments: jsonEncode({
              'tool': 'capture_screen',
              'includeSchema': true,
            }),
          ),
        ]),
        textTurn('健康检查通过。'),
      ]);

      await h.controller().setPermissionMode(PermissionMode.basic);
      await h.controller().send('帮我检查接口健康状态');

      // 首轮仅暴露 T1 + tool_search，未携带重型低频 http_request / open_app / manage_mcp
      final turn1ToolNames = h.provider.requests[0].tools
          .map((t) => t.name)
          .toSet();
      expect(turn1ToolNames, contains(ToolSearchTool.toolName));
      expect(turn1ToolNames, isNot(contains('http_request')));
      expect(turn1ToolNames, isNot(contains('open_app')));
      expect(turn1ToolNames, isNot(contains('capture_screen')));

      // 第 2 轮：tool_search 激活后，http_request 已原生进入 ChatRequest.tools，
      // 且保持首轮工具前缀完全不变、仅将新激活工具追加到末尾以守住 KV 前缀缓存。
      final turn1Ordered = h.provider.requests[0].tools
          .map((t) => t.name)
          .toList();
      final turn2ToolNames = h.provider.requests[1].tools
          .map((t) => t.name)
          .toList();
      expect(turn2ToolNames, contains('http_request'));
      expect(turn2ToolNames.sublist(0, turn1Ordered.length), turn1Ordered);
      expect(turn2ToolNames.last, 'http_request');

      // 原生调用完整经过审批机制
      expect(confirmCount, 1);
      expect(confirmedToolName, 'http_request');
      expect(fetchedUrls, ['https://api.example.test/health']);

      final records = await h.recordsByCall();
      final discoverPayload =
          jsonDecode(records['discover_http']!.result!) as Map<String, dynamic>;
      expect(
        discoverPayload['activatedBuiltInTools'],
        contains('http_request'),
      );

      // 压缩后重发现仍可获取完整 inputSchema，且标记 already_active
      final rediscoverPayload = jsonDecode(
        records['rediscover_http']!.result!,
      ) as Map<String, dynamic>;
      final rediscoveredTools = rediscoverPayload['tools'] as List;
      expect(rediscoveredTools, hasLength(1));
      final httpEntry = rediscoveredTools.single as Map<String, dynamic>;
      expect(httpEntry['activationMode'], 'already_active');
      expect(httpEntry['inputSchema'], isA<Map>());

      // 严守权限边界：supportsImages=false 时 capture_screen 不可被发现也不可被激活
      final probePayload = jsonDecode(
        records['probe_unauthorized']!.result!,
      ) as Map<String, dynamic>;
      expect(probePayload['totalMatches'], 0);
      expect(probePayload['activatedBuiltInTools'], isNull);

      final latestRun = await h.latestRun();
      expect(latestRun.configuration.activatedDeferredTools, {'http_request'});
      expect(
        latestRun.configuration.activatedDeferredTools,
        isNot(contains('capture_screen')),
      );
      // 闲聊 / 延迟工具未暴露时，运行时 environment 分区不灌入未激活设备操控说明
      final runtimeText = contextRuntimeParts(latestRun.configuration)
          .map((p) => p.text)
          .join('\n');
      expect(runtimeText, isNot(contains('root_display')));
    });

    test(
      '跨用户轮次保持 T2 记忆晋升与 T4 已激活工具单调粘性，不收缩工具前缀；纯中文 tool_search 精准激活目标内置工具',
      () async {
        expect(detectMemoryManagementCue('请你彻底忘记并删除关于我之前所有咖啡口味偏好的记忆'), isTrue);
        expect(detectMemoryManagementCue('帮我遗忘之前的习惯'), isTrue);
        expect(detectMemoryManagementCue('今天天气怎么样'), isFalse);

        final driver = FakeChannelDriver();
        addTearDown(driver.dispose);
        final registry = buildBuiltInRegistry(
          platform: () => driver,
          httpFetch: (_) async => const HttpFetchResult(
            statusCode: 200,
            body: [],
            truncated: false,
          ),
        );
        final h = await ToolLoopHarness.create(
          registry: registry,
          models: const [
            ProfileModel(
              id: 'model-a',
              enabled: true,
              supportsImages: false,
              contextWindow: 128000,
            ),
          ],
        );
        await h.container
            .read(settingsStorageProvider)
            .writeToolDiscoveryStrategy(ToolDiscoveryStrategy.hybrid);
        await h.controller().setConversationMode(ConversationMode.chat);

        h.provider.turns.addAll([
          // 第 1 轮用户消息触发记忆线索 + 纯中文搜索编辑文件（仅激活 edit_file，且 read_file 已在首轮暴露）
          toolTurn(
            callId: 'cn_discover',
            toolName: ToolSearchTool.toolName,
            arguments: jsonEncode({'query': '修改代码文件 替换文本'}),
          ),
          textTurn('已记住你的偏好并定位到 edit_file。'),
          // 第 2 轮普通追问（本身不含记忆线索词）
          textTurn('你刚才说的新代号是星云。'),
        ]);

        await h.controller().send('记住：我的新代号叫星云，另外帮我找修改代码文件的工具');
        await h.controller().send('请问我刚才说的新代号是什么？');

        expect(h.provider.requests, hasLength(3));
        // read_file 在 Chat 首轮即已暴露，无需先走 tool_search
        expect(
          h.provider.requests.first.tools.map((t) => t.name),
          contains(const ReadFileTool().name),
        );
        final records = await h.recordsByCall();
        final discoverPayload =
            jsonDecode(records['cn_discover']!.result!) as Map<String, dynamic>;
        expect(discoverPayload['activatedBuiltInTools'], [
          const EditFileTool().name,
        ]);

        // 第 1 轮步 2 与第 2 轮步 1 的工具列表必须字节级一致（均包含 T2 记忆工具与尾部 T4 edit_file）
        final turn1Step2Tools = h.provider.requests[1].tools
            .map((t) => t.name)
            .toList();
        final turn2Step1Tools = h.provider.requests[2].tools
            .map((t) => t.name)
            .toList();
        expect(
          turn1Step2Tools,
          containsAll(['update_memory', 'delete_memory', 'read_file']),
        );
        expect(turn1Step2Tools.last, 'edit_file');
        expect(turn2Step1Tools, turn1Step2Tools);
      },
    );

    test('Chat 模式 hybrid 下环境就绪时首轮直接暴露并可执行 shell', () async {
      final processes = LocalProcessDriver();
      addTearDown(processes.dispose);
      final driver = FakeChannelDriver();
      addTearDown(driver.dispose);
      final h = await ToolLoopHarness.create(
        processes: processes,
        registry: buildBuiltInRegistry(
          platform: () => driver,
          httpFetch: (_) async => const HttpFetchResult(
            statusCode: 200,
            body: [],
            truncated: false,
          ),
        ),
        models: const [
          ProfileModel(id: 'model-a', enabled: true, contextWindow: 128000),
        ],
      );
      final workspaces = await h.container.read(
        workspaceRepositoryProvider.future,
      );
      await workspaces.saveEnvironment(
        RuntimeEnvironment(
          phase: EnvironmentPhase.ready,
          rootPath: workspaces.filesystem.layout.rootfs,
          revision: 'fixture',
        ),
      );
      await h.container
          .read(settingsStorageProvider)
          .writeToolDiscoveryStrategy(ToolDiscoveryStrategy.hybrid);
      await h.controller().setConversationMode(ConversationMode.chat);
      await h.controller().setPermissionMode(PermissionMode.basic);

      var confirmCount = 0;
      String? confirmedToolName;
      h.onConfirmation = (request) async {
        confirmCount++;
        confirmedToolName = request.record.toolName;
        return ToolDecision.approved;
      };

      h.provider.turns.addAll([
        toolTurn(
          callId: 'chat_first_turn_shell',
          toolName: 'shell',
          arguments: jsonEncode({'command': 'echo chat-shell-ready'}),
        ),
        textTurn('命令已执行完毕。'),
      ]);

      await h.controller().send('直接运行命令打印 chat-shell-ready');

      final firstTurnTools = h.provider.requests.first.tools
          .map((t) => t.name)
          .toSet();
      expect(firstTurnTools, containsAll(['shell', 'read_file']));
      expect(firstTurnTools, isNot(contains('edit_file')));
      expect(firstTurnTools, isNot(contains('http_request')));
      expect(confirmCount, 1);
      expect(confirmedToolName, 'shell');

      final records = await h.recordsByCall();
      final shellRecord = records['chat_first_turn_shell']!;
      expect(shellRecord.status, ToolCallStatus.succeeded);
      final shellOutput =
          jsonDecode(shellRecord.result!) as Map<String, dynamic>;
      expect(shellOutput['stdout'], contains('chat-shell-ready'));
    });

    test('Chat 模式 hybrid 下环境未就绪时首轮不暴露 shell 且 tool_search 无法发现', () async {
      final driver = FakeChannelDriver();
      addTearDown(driver.dispose);
      final h = await ToolLoopHarness.create(
        registry: buildBuiltInRegistry(
          platform: () => driver,
          httpFetch: (_) async => const HttpFetchResult(
            statusCode: 200,
            body: [],
            truncated: false,
          ),
        ),
        models: const [
          ProfileModel(id: 'model-a', enabled: true, contextWindow: 128000),
        ],
      );
      await h.container
          .read(settingsStorageProvider)
          .writeToolDiscoveryStrategy(ToolDiscoveryStrategy.hybrid);
      await h.controller().setConversationMode(ConversationMode.chat);
      h.provider.turns.addAll([
        toolTurn(
          callId: 'probe_unready_shell',
          toolName: ToolSearchTool.toolName,
          arguments: jsonEncode({'tool': 'shell', 'includeSchema': true}),
        ),
        textTurn('当前环境未就绪，无法使用终端命令。'),
      ]);

      await h.controller().send('试试查找 shell 工具');

      final firstTurnTools = h.provider.requests.first.tools
          .map((t) => t.name)
          .toSet();
      expect(firstTurnTools, isNot(contains('shell')));
      final records = await h.recordsByCall();
      final probePayload = jsonDecode(
        records['probe_unready_shell']!.result!,
      ) as Map<String, dynamic>;
      expect(probePayload['totalMatches'], 0);
      expect(probePayload['activatedBuiltInTools'], isNull);
    });
  });
}
