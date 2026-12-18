import 'dart:convert';

import '../../data/models/mcp_server_profile.dart';
import '../../data/models/tool_policy.dart';
import '../../data/models/tool_source.dart';
import '../mcp/mcp_runtime.dart';
import 'tool.dart';
import 'tool_catalog_search.dart';
import 'tool_discovery_layers.dart';

/// 统一能力发现工具（`tool_search`）：按需检索当前会话已授权的内置低频工具与外部 MCP 工具。
///
/// 职责边界：
/// - 严格受当前会话/助手权限与平台能力约束，仅检索已授权且可用的工具目录，绝不授予新权限；
/// - 内置低频工具命中且 `activate != false` 时触发轮间原生激活，下轮直接走原生工具名、专属卡片与细粒度审批；
/// - 外部 MCP 工具保持经 `mcp_call` 代理执行，复用 [ToolCatalogSearchEngine] 的超大 Schema 安全分页与预算保护。
class ToolSearchTool extends Tool {
  ToolSearchTool({
    required this.loadAuthorizedBuiltIns,
    required this.loadExposedBuiltInNames,
    this.loadMcpRuntime,
    this.isMcpProxied,
    this.onActivateBuiltIns,
  });

  static const toolName = 'tool_search';

  /// 返回当前会话已授权且允许按需检索的内置工具集合（不含未授权或不支持平台的工具）。
  final List<Tool> Function() loadAuthorizedBuiltIns;

  /// 返回当前轮已在 `ChatRequest.tools` 直接暴露的内置工具名称集合。
  final Set<String> Function() loadExposedBuiltInNames;

  /// 当前运行绑定的 MCP 运行时（无 MCP 时返回 null）。
  final McpRunRuntime? Function()? loadMcpRuntime;

  /// 当前运行是否通过 `mcp_call` 代理执行 MCP 工具；为 false 时 MCP 工具已直接注册为原生调用名。
  final bool Function()? isMcpProxied;

  /// 将命中的低频内置工具标记为本运行已激活，供下一轮原生下发。
  final void Function(Set<String> toolNames)? onActivateBuiltIns;

  @override
  String get name => toolName;

  @override
  String get description =>
      '按关键词、能力域、服务名或精确工具名检索当前已授权的内置低频工具与 MCP 工具。'
      '内置工具命中后默认自动激活供下一步原生调用；MCP 工具命中后经 mcp_call 调用。'
      '默认返回精简参数摘要；传 includeSchema=true 读取完整参数定义，超大定义可用 propertyPath 分段读取。';

  @override
  String get promptSnippet => '按需发现并激活低频内置工具或检索 MCP 工具参数';

  @override
  List<String> get promptGuidelines => const [
    '需要当前未直接展开的能力时先调用 tool_search 检索；内置工具激活后直接按原名调用，MCP 工具经 mcp_call 调用。',
  ];

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'query': {
        'type': 'string',
        'description': '按工具名、能力域或用途关键词搜索（留空列出当前可发现工具）',
      },
      'category': {
        'type': 'string',
        'enum': ['all', 'builtin', 'mcp'],
        'description': '限定检索范围：all（全部）、builtin（仅内置低频工具）、mcp（仅外部 MCP 工具），默认 all',
      },
      'server': {'type': 'string', 'description': '可选，仅检索指定 MCP 服务名称或 ID 下的工具'},
      'tool': {'type': 'string', 'description': '可选，按精确工具名称查找单个工具'},
      'limit': {
        'type': 'integer',
        'minimum': 1,
        'maximum': 20,
        'description': '最多返回条数，默认 8，上限 20',
      },
      'offset': {'type': 'integer', 'minimum': 0, 'description': '分页偏移量，默认 0'},
      'includeSchema': {
        'type': 'boolean',
        'description': '是否返回完整参数 inputSchema，默认 false（仅返回精简参数摘要）',
      },
      'propertyPath': {
        'type': 'string',
        'description': '可选，读取超大 Schema 中指定顶层或点分隔属性路径的完整定义',
      },
      'activate': {
        'type': 'boolean',
        'description': '命中低频内置工具时是否立即激活供下轮原生调用，默认在精确查找或小范围命中时开启',
      },
    },
    'additionalProperties': false,
  };

  @override
  ToolSource get source => ToolSource(
    kind: ToolSourceKind.builtIn,
    id: 'builtIn',
    originalName: toolName,
    definitionRevision: definitionDigest([name, description, inputSchema]),
    effectClass: ToolEffectClass.readOnly,
  );

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  static String? _optionalTrimmedString(
    Map<String, dynamic> arguments,
    String key,
  ) {
    final value = arguments[key];
    return value is String ? value.trim() : null;
  }

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    for (final key in const [
      'query',
      'category',
      'tool',
      'server',
      'propertyPath',
    ]) {
      final raw = arguments[key];
      if (raw != null && raw is! String) {
        return '参数「$key」必须为字符串';
      }
    }
    final rawLimit = arguments['limit'];
    if (rawLimit != null) {
      if (rawLimit is! int) return '参数「limit」必须为整数';
      if (rawLimit < 1) return '参数「limit」必须大于等于 1';
    }
    final rawOffset = arguments['offset'];
    if (rawOffset != null) {
      if (rawOffset is! int) return '参数「offset」必须为整数';
      if (rawOffset < 0) return '参数「offset」不能为负数';
    }
    for (final key in const ['includeSchema', 'activate']) {
      final raw = arguments[key];
      if (raw != null && raw is! bool) {
        return '参数「$key」必须为布尔值';
      }
    }
    return null;
  }

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final exactTool = _optionalTrimmedString(arguments, 'tool');
    final query = _optionalTrimmedString(arguments, 'query');
    final server = _optionalTrimmedString(arguments, 'server');
    final category = _optionalTrimmedString(arguments, 'category');
    if (exactTool != null && exactTool.isNotEmpty) return '查看工具：$exactTool';
    if (query != null && query.isNotEmpty) return '发现工具：$query';
    if (server != null && server.isNotEmpty) return '检索服务「$server」的工具';
    return switch (category) {
      'builtin' => '浏览可按需激活的内置工具',
      'mcp' => '浏览已启用 MCP 工具',
      _ => '浏览可发现的工具能力',
    };
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    cancellation.throwIfCancelled();

    final query = _optionalTrimmedString(arguments, 'query') ?? '';
    final rawCategory = (_optionalTrimmedString(arguments, 'category') ?? 'all')
        .toLowerCase();
    final category = const {'all', 'builtin', 'mcp'}.contains(rawCategory)
        ? rawCategory
        : 'all';
    final exactTool = _optionalTrimmedString(arguments, 'tool');
    final serverFilter = _optionalTrimmedString(arguments, 'server');
    final limit =
        ((arguments['limit'] is num
                    ? (arguments['limit'] as num).toInt()
                    : null) ??
                ToolCatalogSearchEngine.defaultLimit)
            .clamp(1, ToolCatalogSearchEngine.maxLimit);
    final offset = arguments['offset'] is num
        ? (arguments['offset'] as num).toInt()
        : 0;
    final includeSchema = arguments['includeSchema'] == true;
    final propertyPath = _optionalTrimmedString(arguments, 'propertyPath');
    final explicitActivate = arguments['activate'] is bool
        ? arguments['activate'] as bool
        : null;

    final includeBuiltIn =
        category != 'mcp' && (serverFilter == null || serverFilter.isEmpty);
    final includeMcp = category != 'builtin';

    final exposedBuiltIns = loadExposedBuiltInNames();
    final authorizedBuiltIns = includeBuiltIn
        ? (loadAuthorizedBuiltIns().toList()
            ..sort((a, b) => a.name.compareTo(b.name)))
        : const <Tool>[];

    final mcp = includeMcp ? loadMcpRuntime?.call() : null;
    final mcpProxied = isMcpProxied?.call() ?? true;
    final sortedMcpEntries = mcp == null
        ? const <McpServerEntry>[]
        : ([...await mcp.authorizedActiveEntries()]
            ..sort((a, b) => a.profile.id.compareTo(b.profile.id)));
    final authorizedServerIds = {
      for (final entry in sortedMcpEntries) entry.profile.id,
    };
    final directMcpTools = (!mcpProxied && mcp != null)
        ? (mcp
              .tools()
              .where((tool) => authorizedServerIds.contains(tool.source.id))
              .toList()
            ..sort((a, b) => a.name.compareTo(b.name)))
        : const <Tool>[];
    final serverNameById = {
      for (final entry in sortedMcpEntries)
        entry.profile.id: entry.profile.name,
    };

    final catalogEntries = <ToolCatalogEntry>[
      for (final tool in authorizedBuiltIns)
        ToolDiscoveryLayers.builtInToCatalogEntry(
          tool,
          isAlreadyActive: exposedBuiltIns.contains(tool.name),
        ),
      if (mcpProxied)
        for (final entry in sortedMcpEntries)
          for (final tool in entry.tools)
            ToolCatalogEntry(
              sourceKind: 'mcp',
              sourceId: entry.profile.id,
              sourceName: entry.profile.name,
              domain: 'mcp',
              toolName: tool.source.originalName,
              description: tool.description,
              inputSchema: tool.inputSchema,
              definitionRevision: tool.source.definitionRevision,
              activationMode: 'mcp_proxy',
            )
      else
        for (final tool in directMcpTools)
          ToolCatalogEntry(
            sourceKind: 'mcp',
            sourceId: tool.source.id,
            sourceName: serverNameById[tool.source.id] ?? tool.source.id,
            domain: 'mcp',
            toolName: tool.name,
            description: tool.description,
            inputSchema: tool.inputSchema,
            definitionRevision: tool.source.definitionRevision,
            activationMode: 'already_active',
          ),
    ];

    final serverSummaries = <Map<String, dynamic>>[
      for (final entry in sortedMcpEntries)
        {
          'id': entry.profile.id,
          'name': entry.profile.name,
          'toolCount': entry.tools.length,
        },
    ];
    final wrapperOverheadBytes =
        utf8
            .encode(
              jsonEncode({
                'category': category,
                if (serverSummaries.isNotEmpty) 'servers': serverSummaries,
                'totalMatches': catalogEntries.length,
                'offset': offset,
                'hasMore': true,
                'nextOffset': catalogEntries.length,
                'oversizedSingleEntry': true,
                'activatedBuiltInTools': [
                  for (final tool in authorizedBuiltIns) tool.name,
                ],
                'tools': const [],
              }),
            )
            .length +
        256;

    final result = ToolCatalogSearchEngine.search(
      entries: catalogEntries,
      query: query,
      exactTool: exactTool,
      sourceFilter: serverFilter,
      limit: limit,
      offset: offset,
      includeSchema: includeSchema,
      propertyPath: propertyPath,
      remainingContextBudgetBytes: context.remainingContextBudgetBytes,
      wrapperOverheadBytes: wrapperOverheadBytes,
      includeMcpAliases: true,
    );

    if (result.isError) {
      return ToolOutcome.failure(
        result.errorMessage ?? '无法展开工具参数定义',
        errorCode: result.errorCode,
      );
    }

    // 决定哪些命中的低频内置工具自动激活供下一轮原生调用：
    // - 显式 activate=true 时激活本页全部命中的延迟内置工具；
    // - 默认（activate 未指定）仅在精确查找或高置信名/关键词命中时激活，避免因描述交叉提及误激活重工具。
    final authorizedBuiltInNames = {for (final t in authorizedBuiltIns) t.name};
    final matchedDeferredBuiltIns = <String>[
      for (final item in result.items)
        if (item['sourceKind'] == 'builtIn' &&
            item['toolName'] is String &&
            authorizedBuiltInNames.contains(item['toolName']) &&
            !exposedBuiltIns.contains(item['toolName']))
          item['toolName'] as String,
    ];
    final lowerQuery = query.toLowerCase();
    final queryTerms = lowerQuery
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    bool isHighConfidenceMatch(String toolName) {
      if (exactTool != null && exactTool.isNotEmpty) return true;
      if (queryTerms.isEmpty) return false;
      final lowerName = toolName.toLowerCase();
      final keywords = ToolDiscoveryLayers.keywordsForBuiltIn(toolName)
          .map((k) => k.toLowerCase())
          .toList();
      return queryTerms.every(
        (term) =>
            lowerName.contains(term) ||
            keywords.any((keyword) => keyword.contains(term)),
      );
    }

    final highConfidenceDeferred = [
      for (final name in matchedDeferredBuiltIns)
        if (isHighConfidenceMatch(name)) name,
    ];
    final candidatesToActivate = explicitActivate == true
        ? matchedDeferredBuiltIns
        : (highConfidenceDeferred.isNotEmpty
              ? highConfidenceDeferred
              : matchedDeferredBuiltIns);
    final isTargetedLookup =
        (exactTool != null && exactTool.isNotEmpty) ||
        query.isNotEmpty ||
        includeSchema;
    final shouldActivate =
        explicitActivate ??
        (isTargetedLookup &&
            candidatesToActivate.isNotEmpty &&
            candidatesToActivate.length <= 4);

    final activatedBuiltIns = <String>[];
    if (shouldActivate && candidatesToActivate.isNotEmpty) {
      final toActivate = candidatesToActivate.toSet();
      onActivateBuiltIns?.call(toActivate);
      activatedBuiltIns.addAll(toActivate.toList()..sort());
    }

    final activatedSet = activatedBuiltIns.toSet();
    final updatedItems = <Map<String, dynamic>>[
      for (final item in result.items)
        if (item['sourceKind'] == 'builtIn' &&
            activatedSet.contains(item['toolName']))
          {...item, 'activationMode': 'activated'}
        else
          item,
    ];

    return ToolOutcome.success(
      jsonEncode({
        'category': category,
        if (serverSummaries.isNotEmpty) 'servers': serverSummaries,
        'totalMatches': result.totalMatches,
        'offset': result.offset,
        'hasMore': result.hasMore,
        if (result.nextOffset != null) 'nextOffset': result.nextOffset,
        if (result.oversizedSingleEntry) 'oversizedSingleEntry': true,
        if (activatedBuiltIns.isNotEmpty)
          'activatedBuiltInTools': activatedBuiltIns,
        'tools': updatedItems,
      }),
    );
  }
}
