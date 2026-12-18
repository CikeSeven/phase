import 'dart:convert';

import '../../../core/error/failure.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../tools/tool.dart';
import '../tools/tool_catalog_search.dart';
import 'mcp_runtime.dart';

/// 离线检索已绑定 MCP 服务缓存的工具定义（不启动任何进程或网络连接）。
///
/// 职责边界：
/// - 默认仅返回精简工具摘要（`includeSchema: false`），需要参数定义时再按需展开；
/// - 通过 [ToolCatalogSearchEngine] 保证确定性排序、严格前进分页与超大 Schema 受控读取。
class McpSearchTool extends Tool {
  McpSearchTool(this.runtime);

  final McpRunRuntime runtime;

  static const toolName = 'mcp_search';

  @override
  String get name => toolName;

  @override
  String get description =>
      '按关键词、精确工具名或服务名检索已启用 MCP 服务的工具定义。默认返回精简摘要；传 includeSchema=true 获取完整参数定义，超大定义可用 propertyPath 分段读取。找到后用 mcp_call 调用。';

  @override
  String get promptSnippet => '按需搜索已启用 MCP 服务的工具与参数';

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'query': {'type': 'string', 'description': '按工具名或说明模糊搜索（留空列出所有已启用服务的工具）'},
      'tool': {'type': 'string', 'description': '可选，按精确工具名称查找单个工具'},
      'server': {'type': 'string', 'description': '可选，限定某个 MCP 服务名称或 ID'},
      'limit': {
        'type': 'integer',
        'minimum': 1,
        'maximum': 20,
        'description': '最多返回条数，默认 8，上限 20',
      },
      'offset': {'type': 'integer', 'minimum': 0, 'description': '分页偏移量，默认 0'},
      'includeSchema': {
        'type': 'boolean',
        'description': '是否返回完整参数 inputSchema，默认 false（仅返回参数摘要）',
      },
      'propertyPath': {
        'type': 'string',
        'description': '可选，读取超大 Schema 中指定顶层或点分隔属性路径的完整定义',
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
    for (final key in const ['query', 'tool', 'server', 'propertyPath']) {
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
    final rawIncludeSchema = arguments['includeSchema'];
    if (rawIncludeSchema != null && rawIncludeSchema is! bool) {
      return '参数「includeSchema」必须为布尔值';
    }
    return null;
  }

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final tool = _optionalTrimmedString(arguments, 'tool');
    final query = _optionalTrimmedString(arguments, 'query');
    final server = _optionalTrimmedString(arguments, 'server');
    if (tool != null && tool.isNotEmpty) return '查看 MCP 工具：$tool';
    if (query != null && query.isNotEmpty) return '搜索 MCP 工具：$query';
    if (server != null && server.isNotEmpty) return '列出 MCP 服务「$server」的工具';
    return '查看已启用 MCP 工具';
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

    final sortedEntries = [...await runtime.authorizedActiveEntries()]
      ..sort((a, b) => a.profile.id.compareTo(b.profile.id));
    final serverSummaries = <Map<String, dynamic>>[
      for (final entry in sortedEntries)
        {
          'id': entry.profile.id,
          'name': entry.profile.name,
          'toolCount': entry.tools.length,
        },
    ];
    final catalogEntries = <ToolCatalogEntry>[
      for (final entry in sortedEntries)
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
          ),
    ];

    final wrapperOverheadBytes =
        utf8
            .encode(
              jsonEncode({
                'servers': serverSummaries,
                'totalMatches': catalogEntries.length,
                'offset': offset,
                'hasMore': true,
                'nextOffset': catalogEntries.length,
                'oversizedSingleEntry': true,
                'tools': const [],
              }),
            )
            .length +
        128;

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

    return ToolOutcome.success(
      jsonEncode({
        'servers': serverSummaries,
        'totalMatches': result.totalMatches,
        'offset': result.offset,
        'hasMore': result.hasMore,
        if (result.nextOffset != null) 'nextOffset': result.nextOffset,
        if (result.oversizedSingleEntry) 'oversizedSingleEntry': true,
        'tools': result.items,
      }),
    );
  }
}

/// 按需懒连接并调用指定 MCP 服务的工具。
class McpCallTool extends Tool {
  McpCallTool(this.runtime);

  final McpRunRuntime runtime;

  static const toolName = 'mcp_call';

  @override
  String get name => toolName;

  @override
  String get description =>
      '调用已启用 MCP 服务的指定工具；先通过 tool_search 或 mcp_search 获取 server 与 tool 名称及参数格式。';

  @override
  String get promptSnippet => '按需调用 MCP 工具';

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'server': {'type': 'string', 'description': 'MCP 服务名称或 ID'},
      'tool': {'type': 'string', 'description': 'MCP 原始工具名称（toolName）'},
      'arguments': {'type': 'object', 'description': '传给 MCP 工具的参数对象，默认 {}'},
    },
    'required': ['server', 'tool'],
    'additionalProperties': false,
  };

  @override
  ToolSource get source => ToolSource(
    kind: ToolSourceKind.builtIn,
    id: 'builtIn',
    originalName: toolName,
    definitionRevision: definitionDigest([name, description, inputSchema]),
    effectClass: ToolEffectClass.unknown,
  );

  @override
  ToolSource effectiveSourceFor(Map<String, dynamic> arguments) =>
      resolveTarget(arguments)?.$2.source ?? source;

  @override
  Set<String> get requiredCapabilities => const {'network'};

  @override
  bool get reportsExternalDispatch => true;

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.ask;

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final server = (arguments['server'] ?? '').toString();
    final tool = (arguments['tool'] ?? '').toString();
    return '$server · $tool';
  }

  /// 解析对应的底层 MCP 工具定义（用于权限规则匹配、修订锁定与目标展示）。
  (McpServerEntry, ToolSnapshot)? resolveTarget(
    Map<String, dynamic> arguments,
  ) {
    final rawServer = arguments['server'];
    final rawTool = arguments['tool'];
    if (rawServer is! String || rawTool is! String) return null;
    final server = rawServer.trim();
    final tool = rawTool.trim();
    if (server.isEmpty || tool.isEmpty) return null;
    return runtime.resolveTool(server, tool);
  }

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    final rawServer = arguments['server'];
    final rawTool = arguments['tool'];
    if (rawServer is! String || rawTool is! String) {
      return 'server 与 tool 必须为非空字符串';
    }
    final server = rawServer.trim();
    final toolName = rawTool.trim();
    if (server.isEmpty || toolName.isEmpty) {
      return '请提供 server 与 tool 名称';
    }
    final rawArgs = arguments['arguments'];
    if (rawArgs != null && rawArgs is! Map) {
      return 'arguments 必须是 JSON 对象';
    }
    final resolved = resolveTarget(arguments);
    if (resolved == null) {
      return '未在已启用 MCP 服务中找到「$server / $toolName」，请先用 tool_search 或 mcp_search 确认名称';
    }
    final targetArgs = rawArgs is Map
        ? Map<String, dynamic>.from(rawArgs)
        : const <String, dynamic>{};
    return _validateTargetSchema(resolved.$2.inputSchema, targetArgs);
  }

  /// 审批前对目标 MCP 工具的顶层 `required` 与基本 JSON 类型做轻量校验。
  /// 若目标 Schema 使用 `oneOf`/`anyOf`/`allOf`/`$ref` 组合约束，则跳过严格校验留给服务端判定。
  static String? _validateTargetSchema(
    Map<String, dynamic> schema,
    Map<String, dynamic> targetArgs,
  ) {
    if (schema.containsKey(r'$ref') ||
        schema.containsKey('oneOf') ||
        schema.containsKey('anyOf') ||
        schema.containsKey('allOf')) {
      return null;
    }
    final required = schema['required'];
    if (required is List) {
      for (final key in required) {
        if (key is! String) continue;
        if (!targetArgs.containsKey(key)) {
          return '缺少目标 MCP 工具必填参数「$key」';
        }
      }
    }
    final properties = schema['properties'];
    if (properties is Map) {
      for (final entry in targetArgs.entries) {
        final prop = properties[entry.key];
        if (prop is! Map) continue;
        final expected = prop['type'];
        final nullable = prop['nullable'] == true;
        final value = entry.value;
        if (expected is String) {
          if (value == null) {
            if (expected != 'null' && !nullable) {
              return '目标 MCP 工具参数「${entry.key}」类型应为 $expected';
            }
            continue;
          }
          if (!_matchesJsonSchemaType(expected, value)) {
            return '目标 MCP 工具参数「${entry.key}」类型应为 $expected';
          }
        } else if (expected is List) {
          final allowedTypes = [
            for (final item in expected)
              if (item is String) item,
          ];
          if (allowedTypes.isEmpty) continue;
          if (value == null) {
            if (!allowedTypes.contains('null') && !nullable) {
              return '目标 MCP 工具参数「${entry.key}」类型应为 ${allowedTypes.join(' / ')}';
            }
            continue;
          }
          if (!allowedTypes.any((t) => _matchesJsonSchemaType(t, value))) {
            return '目标 MCP 工具参数「${entry.key}」类型应为 ${allowedTypes.join(' / ')}';
          }
        }
      }
    }
    return null;
  }

  static bool _matchesJsonSchemaType(String expected, Object? value) =>
      switch (expected) {
        'null' => value == null,
        'string' => value is String,
        'integer' => value is int,
        'number' => value is num,
        'boolean' => value is bool,
        'object' => value is Map,
        'array' => value is List,
        _ => true,
      };

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    final server = (arguments['server'] as String?)?.trim() ?? '';
    final toolName = (arguments['tool'] as String?)?.trim() ?? '';
    final rawArgs = arguments['arguments'];
    if (server.isEmpty || toolName.isEmpty) {
      return const ToolOutcome.failure(
        '请提供 server 与 tool 名称',
        errorCode: 'invalidArguments',
      );
    }
    if (rawArgs != null && rawArgs is! Map) {
      return const ToolOutcome.failure(
        'arguments 必须是 JSON 对象',
        errorCode: 'invalidArguments',
      );
    }
    final normalizedArgs = rawArgs is Map
        ? Map<String, dynamic>.from(rawArgs)
        : const <String, dynamic>{};
    try {
      return await runtime.invokeByServerAndTool(
        server,
        toolName,
        normalizedArgs,
        context,
        cancellation,
      );
    } on ToolCancelled {
      return const ToolOutcome.cancelled('已停止等待 MCP 结果');
    } on Failure catch (error) {
      return ToolOutcome.failure(
        error.userMessage,
        errorCode: error is McpFailure ? error.code : 'mcpCallFailed',
      );
    }
  }
}
