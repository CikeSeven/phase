import 'dart:convert';

import '../../../core/error/failure.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../tools/tool.dart';
import 'mcp_runtime.dart';

/// 离线检索已绑定 MCP 服务缓存的工具定义（不启动任何进程或网络连接）。
class McpSearchTool extends Tool {
  McpSearchTool(this.runtime);

  final McpRunRuntime runtime;

  static const toolName = 'mcp_search';

  @override
  String get name => toolName;

  @override
  String get description =>
      '按关键词或服务名检索已启用 MCP 服务的工具定义与参数 schema，找到后用 mcp_call 调用。';

  @override
  String get promptSnippet => '按需搜索已启用 MCP 服务的工具与参数';

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'query': {
        'type': 'string',
        'description': '按工具名或说明模糊搜索（留空列出所有服务及前 30 个工具）',
      },
      'server': {'type': 'string', 'description': '可选，限定某个 MCP 服务名称或 ID'},
      'limit': {
        'type': 'integer',
        'minimum': 1,
        'maximum': 50,
        'description': '最多返回条数，默认 20',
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

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final query = (arguments['query'] as String?)?.trim();
    final server = (arguments['server'] as String?)?.trim();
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
    final query = ((arguments['query'] as String?) ?? '').trim().toLowerCase();
    final serverFilter = ((arguments['server'] as String?) ?? '')
        .trim()
        .toLowerCase();
    final limit = ((arguments['limit'] as num?)?.toInt() ?? 20).clamp(1, 50);

    final matches = <Map<String, dynamic>>[];
    final serverSummaries = <Map<String, dynamic>>[];
    final terms = query
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();

    for (final entry in runtime.activeEntries) {
      final p = entry.profile;
      serverSummaries.add({
        'id': p.id,
        'name': p.name,
        'toolCount': entry.tools.length,
      });
      if (serverFilter.isNotEmpty &&
          p.id.toLowerCase() != serverFilter &&
          p.name.toLowerCase() != serverFilter) {
        continue;
      }
      for (final tool in entry.tools) {
        final haystack =
            '${p.name} ${tool.source.originalName} ${tool.description}'
                .toLowerCase();
        if (terms.isEmpty || terms.every(haystack.contains)) {
          matches.add({
            'serverId': p.id,
            'serverName': p.name,
            'toolName': tool.source.originalName,
            'description': tool.description,
            'inputSchema': tool.inputSchema,
          });
        }
      }
    }
    return ToolOutcome.success(
      jsonEncode({
        'servers': serverSummaries,
        'totalMatches': matches.length,
        'tools': matches.take(limit).toList(),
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
      '调用已启用 MCP 服务的指定工具；先通过 mcp_search 获取 server 与 tool 名称及参数格式。';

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
  Set<String> get requiredCapabilities => const {'network'};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.ask;

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final server = (arguments['server'] ?? '').toString();
    final tool = (arguments['tool'] ?? '').toString();
    return '$server · $tool';
  }

  /// 解析对应的底层 MCP 工具定义（用于权限规则匹配与目标展示）。
  (McpServerEntry, ToolSnapshot)? resolveTarget(
    Map<String, dynamic> arguments,
  ) {
    final server = (arguments['server'] as String?)?.trim() ?? '';
    final tool = (arguments['tool'] as String?)?.trim() ?? '';
    if (server.isEmpty || tool.isEmpty) return null;
    return runtime.resolveTool(server, tool);
  }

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
