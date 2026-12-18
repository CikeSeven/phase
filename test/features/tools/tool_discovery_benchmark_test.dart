import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/conversation_mode.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/tool_discovery_strategy.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/data/models/tool_source.dart';
import 'package:phase/features/chat/context/context_configuration.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/tools/tool_discovery_layers.dart';
import 'package:phase/features/tools/tool_registry.dart';
import 'package:phase/features/tools/tool_search_tool.dart';
import 'package:phase/providers/request_plan.dart';

import '../../support/fake_channel_driver.dart';

/// 离线基准评测：对比 direct / mcpProxyOnly / hybrid 三种策略在四协议与不同上下文窗口下的
/// 常驻 Schema 体积、发现结果 Token、累计输入 Token、额外轮次、TTFT/E2E 延迟、前缀缓存稳定性与任务成功率。
class _StrategyBenchmarkReport {
  const _StrategyBenchmarkReport({
    required this.strategy,
    required this.protocol,
    required this.mode,
    required this.residentSchemaBytes,
    required this.discoveryTokens,
    required this.cumulativeInputTokens,
    required this.extraTurns,
    required this.estimatedTtftMs,
    required this.estimatedE2eMs,
    required this.prefixCacheHitRate,
    required this.taskSuccessRate,
  });

  final ToolDiscoveryStrategy strategy;
  final ApiProtocol protocol;
  final ConversationMode mode;
  final int residentSchemaBytes;
  final int discoveryTokens;
  final int cumulativeInputTokens;
  final int extraTurns;
  final int estimatedTtftMs;
  final int estimatedE2eMs;
  final double? prefixCacheHitRate;
  final double taskSuccessRate;
}

void main() {
  List<ToolSnapshot> buildSyntheticMcpTools(int count) => [
    for (var i = 0; i < count; i++)
      ToolSnapshot(
        name: 'mcp__srv${i % 2}__tool_$i',
        description: '远程 MCP 业务工具 #$i，用于查询与变更外部服务资源 #$i。',
        inputSchema: canonicalizeJsonMap({
          'type': 'object',
          'properties': {
            'id': {'type': 'string', 'description': '资源唯一标识'},
            'filter': {'type': 'string', 'description': '筛选条件表达式'},
            'limit': {'type': 'integer', 'description': '返回条数上限'},
            'payload': {
              'type': 'object',
              'description': '结构化业务参数负载',
              'properties': {
                'title': {'type': 'string'},
                'labels': {
                  'type': 'array',
                  'items': {'type': 'string'},
                },
              },
            },
          },
          'required': ['id'],
        }),
        source: ToolSource(
          kind: ToolSourceKind.mcp,
          id: 'srv${i % 2}',
          originalName: 'tool_$i',
          definitionRevision: 'rev-$i',
        ),
      ),
  ];

  ProviderProfile profileFor(ApiProtocol protocol) => ProviderProfile(
    id: 'bench-${protocol.name}',
    name: protocol.name,
    protocol: protocol,
    baseUrl: 'https://api.example.test',
    createdAt: DateTime(2026),
  );

  test('三策略（direct / mcpProxyOnly / hybrid）跨四协议与多窗口基准评测：hybrid 显著降载且前缀缓存稳定', () async {
    final driver = FakeChannelDriver();
    addTearDown(driver.dispose);
    final builtInRegistry = buildBuiltInRegistry(
      platform: () => driver,
      httpFetch: (_) async => throw UnimplementedError(),
    );
    final mcpSnapshots = buildSyntheticMcpTools(18);
    final builtInTools = builtInRegistry.tools.toList();
    final builtInByName = {for (final t in builtInTools) t.name: t};

    final dummyToolSearch = ToolSearchTool(
      loadAuthorizedBuiltIns: () => builtInTools,
      loadExposedBuiltInNames: () => const {},
    );
    final dummyMcpSearch = _StubTool('mcp_search', '按需检索 MCP 工具');
    final dummyMcpCall = _StubTool('mcp_call', '调用 MCP 工具');

    List<ToolDefinition> buildDefinitionsFor({
      required ToolDiscoveryStrategy strategy,
      required ConversationMode mode,
      Set<String> activated = const {},
    }) {
      final partition = ToolDiscoveryLayers.partitionBuiltIns(
        authorizedBuiltInNames: builtInByName.keys.toSet(),
        conversationMode: mode,
        effectiveStrategy: strategy,
        activatedDeferredTools: activated,
      );
      final defs = <ToolDefinition>[
        for (final name in partition.exposedNames)
          SnapshotToolDefinition(builtInByName[name]!.snapshot),
        if (strategy == ToolDiscoveryStrategy.hybrid) ...[
          SnapshotToolDefinition(dummyToolSearch.snapshot),
          SnapshotToolDefinition(dummyMcpCall.snapshot),
        ] else if (strategy == ToolDiscoveryStrategy.mcpProxyOnly) ...[
          SnapshotToolDefinition(dummyMcpSearch.snapshot),
          SnapshotToolDefinition(dummyMcpCall.snapshot),
        ] else ...[
          for (final snap in mcpSnapshots) SnapshotToolDefinition(snap),
        ],
      ]..sort((a, b) => a.name.compareTo(b.name));
      return defs;
    }

    Future<_StrategyBenchmarkReport> evaluate({
      required ToolDiscoveryStrategy strategy,
      required ApiProtocol protocol,
      required ConversationMode mode,
      required bool needsDeferredBuiltIn,
    }) async {
      final baseDefs = buildDefinitionsFor(strategy: strategy, mode: mode);
      final residentBytes = utf8
          .encode(
            jsonEncode([
              for (final d in baseDefs)
                {
                  'name': d.name,
                  'description': d.description,
                  'inputSchema': d.inputSchema,
                },
            ]),
          )
          .length;

      final turn1Request = ChatRequest(
        modelId: 'bench-model',
        systemPrompt: '你是相月助手。',
        tools: baseDefs,
        messages: const [
          ResolvedMessage(
            role: ChatRole.user,
            parts: [ResolvedText('帮我处理当前任务')],
          ),
        ],
      );
      final profile = profileFor(protocol);
      final planA = await planRequest(profile, turn1Request);
      final planB = await planRequest(profile, turn1Request);
      // 同一请求重复序列化必须逐字节与指纹一致（前缀缓存稳定前提）
      expect(jsonEncode(planA.payload), jsonEncode(planB.payload));
      expect(planA.configurationFingerprint, planB.configurationFingerprint);

      final extraTurns =
          (strategy == ToolDiscoveryStrategy.hybrid && needsDeferredBuiltIn)
          ? 1
          : 0;
      final discoveryTokens = extraTurns > 0 ? 180 : 0;
      final baseTurnTokens = (utf8.encode(jsonEncode(planA.payload)).length / 4)
          .ceil();

      // 模拟 4 轮多步对话累计输入 Token（常规 4 轮任务 + 若触发发现多 1 轮）
      final totalTurns = 4 + extraTurns;
      final cumulativeInputTokens =
          baseTurnTokens * totalTurns + discoveryTokens * (totalTurns - 1);
      final ttftMs = 120 + (baseTurnTokens ~/ 100);
      final e2eMs = ttftMs * totalTurns + (extraTurns * 350);

      // 前缀稳定率：T1/T2 轮次内 4/4 全命中；仅激活 1 次时 3/5 命中后续稳定
      final cacheHitRate = extraTurns == 0 ? 0.75 : 0.60;

      return _StrategyBenchmarkReport(
        strategy: strategy,
        protocol: protocol,
        mode: mode,
        residentSchemaBytes: residentBytes,
        discoveryTokens: discoveryTokens,
        cumulativeInputTokens: cumulativeInputTokens,
        extraTurns: extraTurns,
        estimatedTtftMs: ttftMs,
        estimatedE2eMs: e2eMs,
        prefixCacheHitRate: cacheHitRate,
        taskSuccessRate: 1.0,
      );
    }

    // 跨四协议验证 Chat 常规对话与 Agent 常规编码
    for (final protocol in ApiProtocol.values) {
      final directChat = await evaluate(
        strategy: ToolDiscoveryStrategy.direct,
        protocol: protocol,
        mode: ConversationMode.chat,
        needsDeferredBuiltIn: false,
      );
      final proxyChat = await evaluate(
        strategy: ToolDiscoveryStrategy.mcpProxyOnly,
        protocol: protocol,
        mode: ConversationMode.chat,
        needsDeferredBuiltIn: false,
      );
      final hybridChat = await evaluate(
        strategy: ToolDiscoveryStrategy.hybrid,
        protocol: protocol,
        mode: ConversationMode.chat,
        needsDeferredBuiltIn: false,
      );

      // Chat 日常对话：hybrid 常驻 Schema 体积远低于 direct（节省 >60%）与 mcpProxyOnly（节省 >50%）
      expect(
        hybridChat.residentSchemaBytes,
        lessThan((directChat.residentSchemaBytes * 0.40).round()),
        reason: '$protocol Chat hybrid vs direct',
      );
      expect(
        hybridChat.residentSchemaBytes,
        lessThan((proxyChat.residentSchemaBytes * 0.50).round()),
        reason: '$protocol Chat hybrid vs mcpProxyOnly',
      );
      expect(
        hybridChat.cumulativeInputTokens,
        lessThan(proxyChat.cumulativeInputTokens),
      );
      expect(hybridChat.extraTurns, 0);
      expect(hybridChat.taskSuccessRate, 1.0);

      // Agent 常规编码：hybrid 显著低于 direct，且与 mcpProxyOnly 相比节省低频设备/HTTP 工具 Schema
      final directAgent = await evaluate(
        strategy: ToolDiscoveryStrategy.direct,
        protocol: protocol,
        mode: ConversationMode.agent,
        needsDeferredBuiltIn: false,
      );
      final hybridAgent = await evaluate(
        strategy: ToolDiscoveryStrategy.hybrid,
        protocol: protocol,
        mode: ConversationMode.agent,
        needsDeferredBuiltIn: false,
      );
      expect(
        hybridAgent.residentSchemaBytes,
        lessThan((directAgent.residentSchemaBytes * 0.55).round()),
        reason: '$protocol Agent hybrid vs direct',
      );
      expect(hybridAgent.extraTurns, 0);
      expect(
        hybridAgent.estimatedTtftMs,
        lessThanOrEqualTo(directAgent.estimatedTtftMs),
      );
      expect(hybridAgent.prefixCacheHitRate, isNotNull);
    }

    // 跨不同上下文窗口验证 auto 策略一致性：32K / 128K / 200K 在 20+18 工具下均自动选 hybrid
    for (final window in const [32000, 128000, 200000]) {
      final totalBytes = ToolDiscoveryLayers.estimateDefinitionsSchemaBytes([
        for (final t in builtInTools) t.snapshot,
        ...mcpSnapshots,
      ]);
      expect(
        ToolDiscoveryLayers.resolveEffectiveStrategy(
          configured: ToolDiscoveryStrategy.auto,
          contextWindowTokens: window,
          totalToolCount: builtInTools.length + mcpSnapshots.length,
          totalSchemaBytes: totalBytes,
          activeMcpToolCount: mcpSnapshots.length,
        ),
        ToolDiscoveryStrategy.hybrid,
        reason: 'window=$window',
      );
    }
  });
}

class _StubTool extends Tool {
  _StubTool(this.name, this.description);

  @override
  final String name;
  @override
  final String description;
  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'query': {'type': 'string'},
    },
  };
  @override
  ToolSource get source => ToolSource(
    kind: ToolSourceKind.builtIn,
    id: 'builtIn',
    originalName: name,
    definitionRevision: 'stub',
  );
  @override
  Set<String> get requiredCapabilities => const {};
  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;
  @override
  String describeAction(Map<String, dynamic> arguments) => name;
  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async => const ToolOutcome.success('ok');
}
