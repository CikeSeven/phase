import 'dart:convert';

import '../../../data/models/mcp_server_profile.dart';
import '../../../data/models/tool_call_record.dart';
import '../chat/context/request_debug_snapshot.dart';
import '../mcp/mcp_config_import.dart';
import 'extension_tool_presentation.dart';

/// MCP 管理与按需代理工具（`manage_mcp` / `mcp_search` / `mcp_call`）的展示视图模型与脱敏格式化。
///
/// 输入：单条 [ToolCallRecord]（含调用参数与执行回执）。
/// 输出：脱敏后的收起行详情/右侧摘要、纯文本投影与卡片渲染数据模型；
/// 副作用：无。

/// 对工具卡片、单行摘要与纯文本回执中的展示文本统一脱敏：
/// 剥离内联 URL 的用户信息、查询参数与片段，并遮蔽内联密钥凭据。
String redactToolDisplayText(String input) {
  var out = input;
  if (out.contains('://')) {
    out = out.replaceAllMapped(
      RegExp(r'[A-Za-z][A-Za-z0-9+.-]*://[^\s"\x27<>]+'),
      (match) {
        final raw = match.group(0)!;
        final uri = Uri.tryParse(raw);
        if (uri == null ||
            !uri.hasScheme ||
            (uri.userInfo.isEmpty && !uri.hasQuery && !uri.hasFragment)) {
          return raw;
        }
        return redactedMcpEndpoint(raw);
      },
    );
  }
  return RequestRedactor.redactString(out);
}

String? _redactNullableDisplayText(String? input) =>
    input == null ? null : redactToolDisplayText(input);

String? manageMcpDetail(ToolCallRecord record) {
  final args = record.arguments;
  final action = stringOrNull(args['action']) ?? '';
  if (action == 'list') return null;
  if (action == 'import_json') {
    final decoded = tryDecodeJsonMap(record.result);
    final rawServers = decoded?['servers'];
    if (rawServers is List && rawServers.isNotEmpty) {
      final names = <String>[];
      for (final item in rawServers) {
        final serverMap = mapOrNull(mapOrNull(item)?['server']);
        final name = stringOrNull(serverMap?['name']);
        if (name != null) names.add(name);
      }
      if (names.isNotEmpty) return names.join('、');
    }
    final rawJson = stringOrNull(args['json']);
    if (rawJson != null) {
      final names = _peekImportedServerNames(rawJson);
      if (names.isNotEmpty) return names.join('、');
    }
    return null;
  }
  final decoded = tryDecodeJsonMap(record.result);
  final serverMap = mapOrNull(decoded?['server']);
  return stringOrNull(serverMap?['name']) ??
      stringOrNull(decoded?['serverName']) ??
      stringOrNull(decoded?['removed']) ??
      (decoded?['server'] is String
          ? stringOrNull(decoded?['server'])
          : null) ??
      stringOrNull(args['name']) ??
      stringOrNull(args['server']);
}

String? manageMcpRightSummary(
  ToolCallRecord record,
  Map<String, dynamic>? decoded,
) {
  final action =
      stringOrNull(decoded?['action']) ??
      stringOrNull(record.arguments['action']) ??
      (decoded?.containsKey('ok') == true ? 'test' : null);
  switch (action) {
    case 'list':
      final count = decoded?['count'];
      if (count is num) {
        return count.toInt() == 0 ? '暂无服务' : '${count.toInt()} 个服务';
      }
    case 'add':
      return _mutationWithTestSummary('已添加', decoded);
    case 'update':
      return _mutationWithTestSummary('已更新', decoded);
    case 'test':
      if (decoded?['ok'] == true) {
        final count = decoded?['toolCount'];
        if (count is num) return '${count.toInt()} 个工具';
        return '连接正常';
      }
      return '连接失败';
    case 'set_enabled':
      final server = mapOrNull(decoded?['server']);
      if (server?['enabled'] == false) return '已停用';
      if (server?['boundToAssistant'] == false) return '已解绑';
      return '已启用';
    case 'remove':
      return '已移除';
    case 'import_json':
      final count = decoded?['count'];
      if (count is num) return '已导入 ${count.toInt()} 个';
      return '已导入';
    case 'request_secrets':
      if (decoded?['submitted'] == false) return '已取消';
      final saved = stringListFrom(decoded?['configuredSecrets']);
      return saved.isEmpty ? '已保存' : '已保存 ${saved.length} 项';
  }
  return null;
}

String _mutationWithTestSummary(String base, Map<String, dynamic>? decoded) {
  if (decoded == null) return base;
  if (decoded['secretsCancelled'] == true) return '待填凭据';
  final test = mapOrNull(decoded['test']);
  if (test != null) {
    if (test['ok'] == true) {
      final count = test['toolCount'];
      if (count is num) return '$base · ${count.toInt()} 个工具';
      return '$base · 连接正常';
    }
    return '$base · 连接失败';
  }
  return base;
}

String presentManageMcpText(
  ToolCallRecord record,
  Map<String, dynamic> decoded,
) {
  final data = ManageMcpViewData.fromRecord(record);
  if (data.action == 'list') {
    if (data.servers.isEmpty) return '暂无已配置的 MCP 服务';
    return [
      for (final s in data.servers)
        '${s.name}（${s.transportLabel} · ${s.statusLabel} · ${s.toolCount} 个工具）${s.endpointOrCommand.isEmpty ? '' : '\n  ${s.endpointOrCommand}'}',
    ].join('\n');
  }
  if (data.action == 'test' && data.test != null) {
    final t = data.test!;
    return [
      '${t.serverName}：${t.ok ? '连接正常（${t.toolCount} 个工具）' : '连接失败'}',
      if (t.errorMessage != null) t.errorMessage!,
      if (t.stderrTail != null && t.stderrTail!.isNotEmpty)
        'stderr:\n${t.stderrTail}',
    ].join('\n');
  }
  if (data.action == 'remove') {
    return '已移除 MCP 服务「${data.removedName ?? ''}」';
  }
  if (data.action == 'request_secrets') {
    if (data.secretsSubmitted == false) {
      return data.secretsMessage ?? '已取消凭据输入';
    }
    final keys = data.configuredSecrets.join('、');
    return keys.isEmpty ? '已保存凭据' : '已保存凭据：$keys';
  }
  if (data.action == 'import_json') {
    return [
      '已导入 ${data.servers.length} 个 MCP 服务',
      for (final s in data.servers)
        '- ${s.name}（${s.transportLabel}）${s.test != null ? (s.test!.ok ? ' · 连接正常（${s.test!.toolCount} 个工具）' : ' · 连接失败') : ''}',
    ].join('\n');
  }
  final s = data.server;
  if (s == null) return '${data.badgeLabel}已完成';
  return [
    '${data.badgeLabel} MCP 服务「${s.name}」（${s.transportLabel}）',
    if (s.endpointOrCommand.isNotEmpty) s.endpointOrCommand,
    if (s.test != null)
      s.test!.ok
          ? '连接正常 · ${s.test!.toolCount} 个工具'
          : '连接失败：${s.test!.errorMessage ?? ''}',
  ].join('\n');
}

String presentMcpSearchText(
  Map<String, dynamic> decoded, {
  bool unified = false,
}) {
  final total = (decoded['totalMatches'] as num?)?.toInt() ?? 0;
  final hasMore = decoded['hasMore'] == true;
  final activated = stringListFrom(decoded['activatedBuiltInTools']);
  final kindLabel = unified ? '可用工具' : 'MCP 工具';
  final rawTools = decoded['tools'];
  if (rawTools is! List || rawTools.isEmpty) {
    return total == 0 ? '未找到匹配的$kindLabel' : '共匹配 $total 个$kindLabel';
  }
  final lines = <String>[
    hasMore
        ? '共匹配 $total 个$kindLabel（当前展示 ${rawTools.length} 个，还有更多）'
        : '共匹配 $total 个$kindLabel',
    if (activated.isNotEmpty) '已激活原生调用：${activated.join('、')}',
  ];
  for (final raw in rawTools) {
    final map = mapOrNull(raw);
    if (map == null) continue;
    final server = redactToolDisplayText(
      stringOrNull(map['serverName']) ?? stringOrNull(map['sourceName']) ?? '',
    );
    final tool = redactToolDisplayText(stringOrNull(map['toolName']) ?? '');
    final rawDesc = stringOrNull(map['description']) ?? '';
    final desc = rawDesc.isEmpty ? '' : redactToolDisplayText(rawDesc);
    final params = _extractCatalogItemParams(map);
    final paramSuffix = params.isEmpty ? '' : '（参数：${params.join(', ')}）';
    lines.add('- [$server] $tool${desc.isEmpty ? '' : '：$desc'}$paramSuffix');
  }
  return lines.join('\n');
}

/// 对 CLI 参数中的疑似密钥参数做脱敏，避免确认态与卡片泄露凭据。
List<String> redactCliArgs(List<String> args) {
  final result = <String>[];
  var redactNext = false;
  for (final arg in args) {
    if (redactNext) {
      result.add('***');
      redactNext = false;
      continue;
    }
    final eq = arg.indexOf('=');
    if (eq > 0 && isLikelySecretKey(arg.substring(0, eq))) {
      result.add('${arg.substring(0, eq + 1)}***');
      continue;
    }
    if (arg.startsWith('-') &&
        isLikelySecretKey(arg.replaceFirst(RegExp(r'^-+'), ''))) {
      result.add(arg);
      redactNext = true;
      continue;
    }
    result.add(arg);
  }
  return result;
}

/// MCP 连接测试结果视图数据。
class McpTestViewData {
  const McpTestViewData({
    required this.ok,
    required this.serverName,
    required this.toolCount,
    this.protocolVersion,
    this.tools = const [],
    this.errorMessage,
    this.stderrTail,
    this.needsAuth = false,
    this.needsUbuntu = false,
  });

  final bool ok;
  final String serverName;
  final int toolCount;
  final String? protocolVersion;
  final List<String> tools;
  final String? errorMessage;
  final String? stderrTail;
  final bool needsAuth;
  final bool needsUbuntu;

  static McpTestViewData? fromMap(
    Map<String, dynamic>? map, {
    String? fallbackServerName,
  }) {
    if (map == null || map['ok'] is! bool) return null;
    final tools = stringListFrom(map['tools']);
    return McpTestViewData(
      ok: map['ok'] as bool,
      serverName:
          stringOrNull(map['serverName']) ?? fallbackServerName ?? 'MCP 服务',
      protocolVersion: stringOrNull(map['protocolVersion']),
      toolCount: (map['toolCount'] as num?)?.toInt() ?? tools.length,
      tools: tools,
      errorMessage: stringOrNull(map['error']),
      stderrTail: stringOrNull(map['stderr']),
      needsAuth: map['needsAuth'] == true,
      needsUbuntu: map['needsUbuntu'] == true,
    );
  }
}

/// 单个 MCP 服务条目展示数据（已脱敏）。
class McpServerViewItem {
  const McpServerViewItem({
    required this.name,
    required this.isStdio,
    required this.endpointOrCommand,
    required this.enabled,
    required this.toolCount,
    this.boundToAssistant,
    this.cwd,
    this.protocolVersion,
    this.tools = const [],
    this.plainEnvKeys = const [],
    this.secretKeys = const [],
    this.clearedSecretKeys = const [],
    this.configuredSecrets = const [],
    this.secretsCancelled = false,
    this.test,
  });

  final String name;
  final bool isStdio;
  final String endpointOrCommand;
  final bool enabled;
  final bool? boundToAssistant;
  final String? cwd;
  final String? protocolVersion;
  final int toolCount;
  final List<String> tools;
  final List<String> plainEnvKeys;
  final List<String> secretKeys;
  final List<String> clearedSecretKeys;
  final List<String> configuredSecrets;
  final bool secretsCancelled;
  final McpTestViewData? test;

  String get transportLabel => isStdio ? 'stdio' : 'HTTP';

  String get statusLabel {
    if (!enabled) return '已停用';
    if (boundToAssistant == false) return '未绑定';
    return '已启用';
  }

  static McpServerViewItem fromSummaryMap(
    Map<String, dynamic> map, {
    List<String> clearedSecretKeys = const [],
    List<String> configuredSecrets = const [],
    bool secretsCancelled = false,
    McpTestViewData? test,
  }) {
    final name = stringOrNull(map['name']) ?? 'MCP 服务';
    final transport = stringOrNull(map['transport']) ?? 'streamableHttp';
    final isStdio = transport == 'stdio';
    final String target;
    if (isStdio) {
      final cmd = stringOrNull(map['command']) ?? '';
      final args = redactCliArgs(stringListFrom(map['args']));
      target = cmd.isEmpty
          ? ''
          : args.isEmpty
          ? '\$ $cmd'
          : '\$ $cmd ${args.join(' ')}';
    } else {
      final rawUrl = stringOrNull(map['endpoint']) ?? '';
      target = rawUrl.isEmpty ? '' : redactedMcpEndpoint(rawUrl);
    }

    final secrets = <String>[
      if (map['requiresBearer'] == true || map['bearerConfigured'] == true)
        'Authorization (Bearer)',
      ...stringListFrom(map['configuredHeaderKeys']),
      ...stringListFrom(map['configuredEnvSecretKeys']),
    ];

    final tools = stringListFrom(map['tools']);
    return McpServerViewItem(
      name: name,
      isStdio: isStdio,
      endpointOrCommand: target,
      enabled: map['enabled'] as bool? ?? true,
      boundToAssistant: map['boundToAssistant'] as bool?,
      cwd: stringOrNull(map['cwd']),
      protocolVersion: stringOrNull(map['protocolVersion']),
      toolCount: (map['toolCount'] as num?)?.toInt() ?? tools.length,
      tools: tools,
      plainEnvKeys: stringListFrom(map['plainEnvKeys']),
      secretKeys: secrets,
      clearedSecretKeys: clearedSecretKeys,
      configuredSecrets: configuredSecrets,
      secretsCancelled: secretsCancelled,
      test: test,
    );
  }
}

/// `manage_mcp` 卡片的统一视图模型（涵盖 8 种操作与全生命周期状态）。
class ManageMcpViewData {
  const ManageMcpViewData({
    required this.action,
    required this.badgeLabel,
    required this.isDestructive,
    required this.hasResult,
    this.servers = const [],
    this.server,
    this.test,
    this.secretPrompt,
    this.requestedSecretKeys = const [],
    this.configuredSecrets = const [],
    this.secretsSubmitted,
    this.secretsMessage,
    this.removedName,
    this.desiredEnabled,
    this.desiredBind,
    this.importJsonError,
  });

  final String action;
  final String badgeLabel;
  final bool isDestructive;
  final bool hasResult;
  final List<McpServerViewItem> servers;
  final McpServerViewItem? server;
  final McpTestViewData? test;
  final String? secretPrompt;
  final List<String> requestedSecretKeys;
  final List<String> configuredSecrets;
  final bool? secretsSubmitted;
  final String? secretsMessage;
  final String? removedName;
  final bool? desiredEnabled;
  final bool? desiredBind;
  final String? importJsonError;

  factory ManageMcpViewData.fromRecord(ToolCallRecord record) {
    final args = record.arguments;
    final decoded = tryDecodeJsonMap(record.result);
    final action =
        stringOrNull(decoded?['action']) ??
        stringOrNull(args['action']) ??
        (decoded?.containsKey('ok') == true
            ? 'test'
            : (decoded?.containsKey('servers') == true ? 'list' : ''));
    final hasResult = decoded != null;

    if (action == 'list') {
      final rawList = decoded?['servers'];
      final servers = <McpServerViewItem>[
        if (rawList is List)
          for (final item in rawList)
            if (item is Map)
              McpServerViewItem.fromSummaryMap(Map<String, dynamic>.from(item)),
      ];
      return ManageMcpViewData(
        action: action,
        badgeLabel: manageMcpActionShortLabel(action),
        isDestructive: false,
        hasResult: hasResult,
        servers: servers,
      );
    }

    if (action == 'test') {
      final fallbackName =
          stringOrNull(args['server']) ??
          stringOrNull(args['name']) ??
          'MCP 服务';
      final test = McpTestViewData.fromMap(
        decoded,
        fallbackServerName: fallbackName,
      );
      return ManageMcpViewData(
        action: action,
        badgeLabel: manageMcpActionShortLabel(action),
        isDestructive: false,
        hasResult: hasResult,
        test: test,
        removedName: fallbackName,
      );
    }

    if (action == 'import_json') {
      return _fromImportJson(args, decoded, hasResult);
    }

    if (action == 'request_secrets') {
      final serverName =
          (decoded?['server'] is String
              ? stringOrNull(decoded?['server'])
              : null) ??
          stringOrNull(args['server']) ??
          stringOrNull(args['name']) ??
          'MCP 服务';
      final requested = _collectRequestedSecretKeys(args);
      final configured = stringListFrom(decoded?['configuredSecrets']);
      final test = McpTestViewData.fromMap(
        mapOrNull(decoded?['test']),
        fallbackServerName: serverName,
      );
      return ManageMcpViewData(
        action: action,
        badgeLabel: manageMcpActionShortLabel(action),
        isDestructive: false,
        hasResult: hasResult,
        removedName: serverName,
        secretPrompt: stringOrNull(args['prompt']),
        requestedSecretKeys: requested,
        configuredSecrets: configured,
        secretsSubmitted: decoded?['submitted'] as bool?,
        secretsMessage: stringOrNull(decoded?['message']),
        test: test,
      );
    }

    if (action == 'remove') {
      return ManageMcpViewData(
        action: action,
        badgeLabel: manageMcpActionShortLabel(action),
        isDestructive: true,
        hasResult: hasResult,
        removedName:
            stringOrNull(decoded?['removed']) ??
            stringOrNull(args['server']) ??
            stringOrNull(args['name']),
      );
    }

    // add / update / set_enabled
    final serverMap = mapOrNull(decoded?['server']);
    final test = McpTestViewData.fromMap(
      mapOrNull(decoded?['test']),
      fallbackServerName:
          stringOrNull(serverMap?['name']) ??
          stringOrNull(args['name']) ??
          stringOrNull(args['server']),
    );
    final cleared = stringListFrom(decoded?['clearedSecretKeys']);
    final configured = stringListFrom(decoded?['configuredSecrets']);
    final cancelled = decoded?['secretsCancelled'] == true;
    final server = serverMap != null
        ? McpServerViewItem.fromSummaryMap(
            serverMap,
            clearedSecretKeys: cleared,
            configuredSecrets: configured,
            secretsCancelled: cancelled,
            test: test,
          )
        : _previewServerFromArgs(args);

    return ManageMcpViewData(
      action: action,
      badgeLabel: manageMcpActionShortLabel(action),
      isDestructive: false,
      hasResult: hasResult,
      server: server,
      test: test,
      secretPrompt: stringOrNull(args['prompt']),
      requestedSecretKeys: _collectRequestedSecretKeys(args),
      configuredSecrets: configured,
      desiredEnabled: args['enabled'] as bool?,
      desiredBind: args['bindToAssistant'] as bool?,
    );
  }

  static ManageMcpViewData _fromImportJson(
    Map<String, dynamic> args,
    Map<String, dynamic>? decoded,
    bool hasResult,
  ) {
    final rawServers = decoded?['servers'];
    if (rawServers is List) {
      final items = <McpServerViewItem>[];
      for (final raw in rawServers) {
        final entry = mapOrNull(raw);
        final serverMap = mapOrNull(entry?['server']);
        if (serverMap == null) continue;
        final test = McpTestViewData.fromMap(
          mapOrNull(entry?['test']),
          fallbackServerName: stringOrNull(serverMap['name']),
        );
        items.add(
          McpServerViewItem.fromSummaryMap(
            serverMap,
            configuredSecrets: stringListFrom(entry?['configuredSecrets']),
            secretsCancelled: entry?['secretsCancelled'] == true,
            test: test,
          ),
        );
      }
      return ManageMcpViewData(
        action: 'import_json',
        badgeLabel: manageMcpActionShortLabel('import_json'),
        isDestructive: false,
        hasResult: hasResult,
        servers: items,
      );
    }

    final rawJson = stringOrNull(args['json']);
    if (rawJson != null) {
      try {
        final parsed = parseMcpConfigImport(
          rawJson,
          acceptInlineSecrets: false,
        );
        final preview = <McpServerViewItem>[
          for (final item in parsed) _fromImportedPreview(item),
        ];
        return ManageMcpViewData(
          action: 'import_json',
          badgeLabel: manageMcpActionShortLabel('import_json'),
          isDestructive: false,
          hasResult: false,
          servers: preview,
        );
      } on Object {
        return const ManageMcpViewData(
          action: 'import_json',
          badgeLabel: '导入配置',
          isDestructive: false,
          hasResult: false,
          importJsonError: '包含待解析的 MCP JSON 配置',
        );
      }
    }
    return const ManageMcpViewData(
      action: 'import_json',
      badgeLabel: '导入配置',
      isDestructive: false,
      hasResult: false,
    );
  }

  static McpServerViewItem _fromImportedPreview(ImportedMcpServer item) {
    final p = item.profile;
    final isStdio = p.transport == McpTransport.stdio;
    final cmd = p.command;
    final target = isStdio
        ? (cmd == null
              ? ''
              : cmd.args.isEmpty
              ? '\$ ${cmd.executable}'
              : '\$ ${cmd.executable} ${redactCliArgs(cmd.args).join(' ')}')
        : redactedMcpEndpoint(p.endpoint);
    final secrets = <String>[
      if (item.missingBearer) 'Authorization (Bearer)',
      ...item.missingHeaderKeys,
      ...item.missingEnvSecretKeys,
    ];
    return McpServerViewItem(
      name: p.name,
      isStdio: isStdio,
      endpointOrCommand: target,
      enabled: p.enabled,
      cwd: cmd?.cwd,
      toolCount: 0,
      plainEnvKeys: cmd?.environment.keys.toList() ?? const [],
      secretKeys: secrets,
    );
  }

  static McpServerViewItem _previewServerFromArgs(Map<String, dynamic> args) {
    final rawCmd = stringOrNull(args['command']);
    final rawUrl = stringOrNull(args['url']) ?? stringOrNull(args['endpoint']);
    final rawTransport = stringOrNull(args['transport']);
    final isStdio =
        rawTransport == 'stdio' || (rawTransport == null && rawCmd != null);
    final redactedArgs = redactCliArgs(stringListFrom(args['args']));
    final target = isStdio
        ? (rawCmd == null
              ? ''
              : redactedArgs.isEmpty
              ? '\$ $rawCmd'
              : '\$ $rawCmd ${redactedArgs.join(' ')}')
        : (rawUrl == null ? '' : redactedMcpEndpoint(rawUrl));
    final envMap = mapOrNull(args['env']);
    return McpServerViewItem(
      name:
          stringOrNull(args['name']) ??
          stringOrNull(args['server']) ??
          'MCP 服务',
      isStdio: isStdio,
      endpointOrCommand: target,
      enabled: args['enabled'] as bool? ?? true,
      boundToAssistant: args['bindToAssistant'] as bool?,
      cwd: stringOrNull(args['cwd']),
      toolCount: 0,
      plainEnvKeys: envMap?.keys.toList() ?? const [],
      secretKeys: _collectRequestedSecretKeys(args),
    );
  }
}

List<String> _collectRequestedSecretKeys(Map<String, dynamic> args) => [
  if (args['requiresBearer'] == true) 'Authorization (Bearer)',
  ...stringListFrom(args['secretHeaderKeys']),
  ...stringListFrom(args['secretEnvKeys']),
];

List<String> _peekImportedServerNames(String rawJson) {
  try {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map) return const [];
    final raw = decoded['mcpServers'] ?? decoded['servers'] ?? decoded;
    if (raw is! Map) return const [];
    return [
      for (final key in raw.keys)
        if (key.toString().trim().isNotEmpty) key.toString().trim(),
    ];
  } on FormatException {
    return const [];
  }
}

/// `mcp_search` / `tool_search` 单条命中工具展示数据（仅提取精简参数名，不倾倒 inputSchema JSON 或内部协议键）。
class McpSearchToolViewItem {
  const McpSearchToolViewItem({
    required this.serverName,
    required this.toolName,
    required this.description,
    this.params = const [],
    this.schemaTag,
    this.activationLabel,
    this.isBuiltIn = false,
  });

  final String serverName;
  final String toolName;
  final String description;
  final List<String> params;

  /// 面向用户的中文结构化提示（如「参数较大 · 分段读取」「已展开属性」），绝不暴露内部枚举。
  final String? schemaTag;

  /// 面向用户的激活状态标牌（如「已激活」「已启用」）。
  final String? activationLabel;
  final bool isBuiltIn;
}

/// `mcp_search` / `tool_search` 卡片视图数据。
class McpSearchViewData {
  const McpSearchViewData({
    required this.totalMatches,
    required this.hasResult,
    this.isUnifiedToolSearch = false,
    this.categoryLabel,
    this.query,
    this.exactTool,
    this.serverFilter,
    this.propertyPath,
    this.hasMore = false,
    this.activatedBuiltInTools = const [],
    this.servers = const [],
    this.tools = const [],
  });

  final bool isUnifiedToolSearch;
  final String? categoryLabel;
  final String? query;
  final String? exactTool;
  final String? serverFilter;
  final String? propertyPath;
  final int totalMatches;
  final bool hasResult;
  final bool hasMore;
  final List<String> activatedBuiltInTools;
  final List<({String name, int toolCount})> servers;
  final List<McpSearchToolViewItem> tools;

  factory McpSearchViewData.fromRecord(ToolCallRecord record) {
    final isUnified = record.toolName == 'tool_search';
    final args = record.arguments;
    final decoded = tryDecodeJsonMap(record.result);
    final categoryLabel = switch (stringOrNull(args['category'])
        ?.toLowerCase()) {
      'builtin' => '内置工具',
      'mcp' => 'MCP 工具',
      _ => null,
    };
    final activatedBuiltInTools = stringListFrom(
      decoded?['activatedBuiltInTools'],
    );
    final servers = <({String name, int toolCount})>[];
    final rawServers = decoded?['servers'];
    if (rawServers is List) {
      for (final item in rawServers) {
        final m = mapOrNull(item);
        if (m == null) continue;
        final name = _redactNullableDisplayText(stringOrNull(m['name']));
        if (name == null) continue;
        servers.add((
          name: name,
          toolCount: (m['toolCount'] as num?)?.toInt() ?? 0,
        ));
      }
    }
    final tools = <McpSearchToolViewItem>[];
    final rawTools = decoded?['tools'];
    if (rawTools is List) {
      for (final item in rawTools) {
        final m = mapOrNull(item);
        if (m == null) continue;
        final isBuiltIn = stringOrNull(m['sourceKind']) == 'builtIn';
        final status = stringOrNull(m['schemaStatus']);
        final itemPropertyPath = _redactNullableDisplayText(
          stringOrNull(m['propertyPath']),
        );
        final schemaTag = switch (status) {
          'oversized_requires_scoped_read' => '参数定义较大 · 支持按属性展开',
          'scoped_property' => '已展开属性：${itemPropertyPath ?? ''}',
          'property_not_found' => '未找到指定属性',
          _ => m['oversizedSingleEntry'] == true ? '已单条完整展开' : null,
        };
        final activationLabel = switch (stringOrNull(m['activationMode'])) {
          'activated' => '已激活',
          'already_active' => '已启用',
          'native' when isBuiltIn => '可激活',
          _ => null,
        };
        tools.add(
          McpSearchToolViewItem(
            serverName: isBuiltIn
                ? '内置'
                : redactToolDisplayText(
                    stringOrNull(m['serverName']) ??
                        stringOrNull(m['sourceName']) ??
                        'MCP',
                  ),
            toolName: redactToolDisplayText(stringOrNull(m['toolName']) ?? ''),
            description: redactToolDisplayText(
              stringOrNull(m['description']) ?? '',
            ),
            params: _extractCatalogItemParams(m),
            schemaTag: schemaTag,
            activationLabel: activationLabel,
            isBuiltIn: isBuiltIn,
          ),
        );
      }
    }
    return McpSearchViewData(
      isUnifiedToolSearch: isUnified,
      categoryLabel: categoryLabel,
      query: _redactNullableDisplayText(stringOrNull(args['query'])),
      exactTool: _redactNullableDisplayText(stringOrNull(args['tool'])),
      serverFilter: _redactNullableDisplayText(stringOrNull(args['server'])),
      propertyPath: _redactNullableDisplayText(
        stringOrNull(args['propertyPath']),
      ),
      totalMatches: (decoded?['totalMatches'] as num?)?.toInt() ?? tools.length,
      hasResult: decoded != null,
      hasMore: decoded?['hasMore'] == true,
      activatedBuiltInTools: activatedBuiltInTools,
      servers: servers,
      tools: tools,
    );
  }
}

List<String> _extractCatalogItemParams(Map<String, dynamic> item) {
  final paramNames = stringListFrom(item['paramNames']);
  if (paramNames.isNotEmpty) {
    final required = stringListFrom(item['requiredParams']).toSet();
    return [
      for (final key in paramNames) required.contains(key) ? '$key*' : key,
    ];
  }
  return _extractSchemaParams(mapOrNull(item['inputSchema']));
}

List<String> _extractSchemaParams(Map<String, dynamic>? schema) {
  if (schema == null) return const [];
  final props = mapOrNull(schema['properties']);
  if (props == null || props.isEmpty) return const [];
  final required = stringListFrom(schema['required']).toSet();
  return [for (final key in props.keys) required.contains(key) ? '$key*' : key];
}

/// `mcp_call` 卡片视图数据：拆封外层 `server`/`tool`/`arguments` 包装。
class McpCallViewData {
  const McpCallViewData({
    required this.serverName,
    required this.toolName,
    required this.arguments,
    required this.output,
  });

  final String serverName;
  final String toolName;
  final Map<String, dynamic> arguments;
  final String output;

  factory McpCallViewData.fromRecord(ToolCallRecord record, String output) {
    final args = record.arguments;
    final inner = mapOrNull(args['arguments']) ?? const <String, dynamic>{};
    return McpCallViewData(
      serverName: stringOrNull(args['server']) ?? 'MCP',
      toolName: stringOrNull(args['tool']) ?? record.toolName,
      arguments: inner,
      output: output,
    );
  }
}
