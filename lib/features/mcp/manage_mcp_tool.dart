import 'dart:convert';

import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../tools/tool.dart';
import 'mcp_management_service.dart';
import 'mcp_secret_request.dart';

typedef RequestMcpSecrets = Future<McpSecretInputResult> Function(
  McpSecretInputRequest request,
  RunCancellation cancellation,
);

/// AI 自管理 MCP 服务的内置工具：列出、增删改、JSON 导入、连通测试与安全凭据收集。
class ManageMcpTool extends Tool {
  ManageMcpTool({
    McpManagementService? service,
    Future<McpManagementService> Function()? loadService,
    required this.assistantId,
    this.requestSecrets,
    this.onMutated,
  }) : assert(service != null || loadService != null),
       _loadService = loadService ?? (() async => service!);

  final Future<McpManagementService> Function() _loadService;
  final String? assistantId;
  final RequestMcpSecrets? requestSecrets;
  final void Function()? onMutated;

  Future<McpManagementService> get _service => _loadService();

  static const toolName = 'manage_mcp';

  @override
  String get name => toolName;

  @override
  String get description =>
      '管理相月（Phase）的 MCP 服务：列出、添加、更新、删除、切换启用与当前助手绑定、'
      '导入标准 mcpServers JSON、执行连接检查并获取工具列表/诊断日志，以及通过应用安全输入卡收集所需凭据。'
      '添加或启用并测试通过后，工具会在下一步自动生效。';

  @override
  String get promptSnippet => '管理 MCP 服务（列出、添加、更新、导入 JSON、测试连接、收集凭据）';

  @override
  List<String> get promptGuidelines => const [
    '管理 MCP 服务使用 manage_mcp；需要 API Key / Token 等凭据时通过 secretEnvKeys / secretHeaderKeys / requiresBearer 或 action: "request_secrets" 弹出应用安全输入卡收集。',
  ];

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'action': {
        'type': 'string',
        'enum': [
          'list',
          'add',
          'update',
          'test',
          'set_enabled',
          'remove',
          'import_json',
          'request_secrets',
        ],
        'description': '操作类型',
      },
      'server': {
        'type': 'string',
        'description':
            '已有服务 ID 或名称（update/test/set_enabled/remove/request_secrets 使用）',
      },
      'name': {'type': 'string', 'description': '服务名称（add 必填，update 可选重命名）'},
      'transport': {
        'type': 'string',
        'enum': ['streamableHttp', 'stdio'],
        'description': '传输方式；传 url 默认 streamableHttp，传 command 默认 stdio',
      },
      'url': {
        'type': 'string',
        'description': '远程 Streamable HTTP 地址（http:// 或 https://）',
      },
      'command': {
        'type': 'string',
        'description': '本地 stdio 启动程序（如 npx、node、python3 或绝对路径）',
      },
      'args': {
        'type': 'array',
        'items': {'type': 'string'},
        'description': '本地 stdio 启动参数列表',
      },
      'cwd': {'type': 'string', 'description': '可选本地 stdio 工作目录（Ubuntu 绝对路径）'},
      'env': {
        'type': 'object',
        'additionalProperties': {'type': 'string'},
        'description': '非敏感明文环境变量（如 PORT、LOG_LEVEL）',
      },
      'requiresBearer': {
        'type': 'boolean',
        'description': '远程服务是否需要 Bearer Token',
      },
      'secretHeaderKeys': {
        'type': 'array',
        'items': {'type': 'string'},
        'description': '需要通过安全输入卡填写的自定义 HTTP Header 名称列表',
      },
      'secretEnvKeys': {
        'type': 'array',
        'items': {'type': 'string'},
        'description': '需要通过安全输入卡填写的敏感环境变量名称列表（如 GITHUB_PERSONAL_ACCESS_TOKEN）',
      },
      'prompt': {'type': 'string', 'description': '安全凭据输入卡中展示给用户的说明文字'},
      'enabled': {'type': 'boolean', 'description': '全局启用状态'},
      'bindToAssistant': {
        'type': 'boolean',
        'description': '是否绑定到当前助手（add/import_json 默认 true）',
      },
      'autoTest': {
        'type': 'boolean',
        'description': '保存或填完凭据后是否立即连接测试并发现工具（默认 true）',
      },
      'json': {
        'type': 'string',
        'description': 'import_json 的标准 mcpServers JSON 文本',
      },
      'connectTimeoutSeconds': {
        'type': 'integer',
        'minimum': 1,
        'maximum': 120,
      },
      'callTimeoutSeconds': {'type': 'integer', 'minimum': 1, 'maximum': 300},
    },
    'required': ['action'],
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
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.ask;

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final action = arguments['action'] as String? ?? '';
    final target = (arguments['name'] ?? arguments['server'] ?? '').toString();
    return switch (action) {
      'list' => '列出 MCP 服务',
      'add' => '添加 MCP 服务「$target」',
      'update' => '更新 MCP 服务「$target」',
      'test' => '测试 MCP 服务「$target」连接',
      'set_enabled' =>
        '${arguments['enabled'] == false || arguments['bindToAssistant'] == false ? '停用' : '启用'} MCP 服务「$target」',
      'remove' => '删除 MCP 服务「$target」',
      'import_json' => '从 JSON 导入 MCP 服务',
      'request_secrets' => '收集 MCP 服务「$target」凭据',
      _ => '管理 MCP 服务',
    };
  }

  static bool isLowRiskAction(Map<String, dynamic> arguments) {
    final action = arguments['action'] as String?;
    if (action == 'list' || action == 'test' || action == 'request_secrets') {
      return true;
    }
    if (action == 'set_enabled') {
      final enablesGlobal = arguments['enabled'] == true;
      final enablesAssistant = arguments['bindToAssistant'] == true;
      return !enablesGlobal && !enablesAssistant;
    }
    return false;
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    try {
      final action = arguments['action'] as String?;
      return switch (action) {
        'list' => await _list(cancellation),
        'add' => await _add(arguments, context, cancellation),
        'update' => await _update(arguments, context, cancellation),
        'test' => await _test(arguments, cancellation),
        'set_enabled' => await _setEnabled(arguments, cancellation),
        'remove' => await _remove(arguments, cancellation),
        'import_json' => await _importJson(arguments, context, cancellation),
        'request_secrets' => await _requestSecretsAction(
          arguments,
          context,
          cancellation,
        ),
        _ => const ToolOutcome.failure(
          '不支持的 action 参数',
          errorCode: 'invalidArguments',
        ),
      };
    } on ToolCancelled {
      return const ToolOutcome.cancelled('已取消 MCP 管理操作');
    } on Failure catch (error) {
      return ToolOutcome.failure(
        error.userMessage,
        errorCode: error is McpFailure ? error.code : 'mcpManageFailed',
      );
    }
  }

  Future<ToolOutcome> _list(RunCancellation cancellation) async {
    cancellation.throwIfCancelled();
    final service = await _service;
    final servers = await service.listServerSummaries(assistantId: assistantId);
    return ToolOutcome.success(
      jsonEncode({'count': servers.length, 'servers': servers}),
    );
  }

  Future<ToolOutcome> _add(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final service = await _service;
    final name = (arguments['name'] as String?)?.trim() ?? '';
    if (name.isEmpty) {
      return const ToolOutcome.failure(
        'add 需要提供服务名称 name',
        errorCode: 'invalidArguments',
      );
    }
    final existing = await service.repository.findByNameOrId(name);
    if (existing != null && !existing.profile.deleting) {
      return ToolOutcome.failure(
        '已存在同名 MCP 服务「${existing.profile.name}」，如需修改请用 action: "update"',
        errorCode: 'duplicateName',
      );
    }
    final rawUrl = ((arguments['url'] ?? arguments['endpoint']) as String?)
        ?.trim();
    final rawCmd = (arguments['command'] as String?)?.trim();
    final rawTransport = arguments['transport'] as String?;
    final transport = switch (rawTransport) {
      'stdio' => McpTransport.stdio,
      'streamableHttp' => McpTransport.streamableHttp,
      _ =>
        (rawCmd != null && rawCmd.isNotEmpty)
            ? McpTransport.stdio
            : McpTransport.streamableHttp,
    };
    final now = DateTime.now();
    final requiresBearer =
        transport == McpTransport.streamableHttp &&
        arguments['requiresBearer'] == true;
    final profile = McpServerProfile(
      id: generateId(),
      name: name,
      endpoint: transport == McpTransport.streamableHttp ? (rawUrl ?? '') : '',
      transport: transport,
      command: transport == McpTransport.stdio
          ? McpStdioCommand(
              executable: rawCmd ?? '',
              args: _stringList(arguments['args']),
              cwd: (arguments['cwd'] as String?)?.trim().isEmpty ?? true
                  ? null
                  : (arguments['cwd'] as String).trim(),
              environment: _stringMap(arguments['env']),
            )
          : null,
      definitionRevision: generateId(),
      createdAt: now,
      updatedAt: now,
      enabled: arguments['enabled'] as bool? ?? true,
      requiresBearer: requiresBearer,
      connectTimeoutSeconds:
          (arguments['connectTimeoutSeconds'] as num?)?.toInt() ?? 15,
      callTimeoutSeconds:
          (arguments['callTimeoutSeconds'] as num?)?.toInt() ?? 60,
    );
    final bind = arguments['bindToAssistant'] as bool? ?? true;
    final saved = await service.saveServer(
      profile,
      bindAssistantId: assistantId,
      bindToAssistant: bind,
    );
    onMutated?.call();

    final secretFields = _buildSecretFields(
      saved.entry.profile,
      includeBearer: requiresBearer,
      headerKeys: _stringList(arguments['secretHeaderKeys']),
      envKeys: _stringList(arguments['secretEnvKeys']),
    );
    List<String> savedSecrets = const [];
    var secretsCancelled = false;
    if (secretFields.isNotEmpty) {
      final collected = await _collectSecrets(
        service,
        saved.entry.profile,
        secretFields,
        context,
        cancellation,
        prompt: arguments['prompt'] as String?,
      );
      savedSecrets = collected.savedKeys;
      secretsCancelled = collected.cancelled;
    }

    final autoTest = arguments['autoTest'] as bool? ?? true;
    McpTestResult? testResult;
    if (autoTest && saved.entry.profile.enabled && !secretsCancelled) {
      testResult = await service.testServer(
        saved.entry.profile.id,
        cancellation,
      );
      if (testResult.ok) onMutated?.call();
    }
    final latest =
        (await service.repository.get(saved.entry.profile.id)) ?? saved.entry;
    return ToolOutcome.success(
      jsonEncode({
        'action': 'add',
        'server': service.summarizeEntry(
          latest,
          boundToAssistant: bind && assistantId != null,
        ),
        if (savedSecrets.isNotEmpty) 'configuredSecrets': savedSecrets,
        if (secretsCancelled) 'secretsCancelled': true,
        if (testResult != null) 'test': testResult.toSummaryJson(),
      }),
    );
  }

  Future<ToolOutcome> _update(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final service = await _service;
    final target = (arguments['server'] ?? arguments['name'] ?? '')
        .toString()
        .trim();
    if (target.isEmpty) {
      return const ToolOutcome.failure(
        'update 需要提供 server（服务 ID 或名称）',
        errorCode: 'invalidArguments',
      );
    }
    final existing = await service.repository.findByNameOrId(target);
    if (existing == null || existing.profile.deleting) {
      return ToolOutcome.failure('MCP 服务「$target」不存在', errorCode: 'notFound');
    }
    final old = existing.profile;
    final nextName = (arguments['name'] as String?)?.trim();
    final nextUrl = ((arguments['url'] ?? arguments['endpoint']) as String?)
        ?.trim();
    final nextCmd = (arguments['command'] as String?)?.trim();
    final nextArgs = arguments.containsKey('args')
        ? _stringList(arguments['args'])
        : old.command?.args;
    final nextCwd = arguments.containsKey('cwd')
        ? ((arguments['cwd'] as String?)?.trim().isEmpty ?? true
              ? null
              : (arguments['cwd'] as String).trim())
        : old.command?.cwd;
    final nextEnv = arguments.containsKey('env')
        ? _stringMap(arguments['env'])
        : old.command?.environment;
    final nextRequiresBearer = arguments['requiresBearer'] as bool?;

    final updatedProfile = old.copyWith(
      name: nextName != null && nextName.isNotEmpty ? nextName : old.name,
      endpoint: old.transport == McpTransport.streamableHttp
          ? (nextUrl != null && nextUrl.isNotEmpty ? nextUrl : old.endpoint)
          : '',
      command: old.transport == McpTransport.stdio
          ? McpStdioCommand(
              executable: nextCmd != null && nextCmd.isNotEmpty
                  ? nextCmd
                  : (old.command?.executable ?? ''),
              args: nextArgs ?? const [],
              cwd: nextCwd,
              environment: nextEnv ?? const {},
              environmentSecretRefs:
                  old.command?.environmentSecretRefs ?? const {},
            )
          : null,
      enabled: arguments['enabled'] as bool? ?? old.enabled,
      requiresBearer: old.transport == McpTransport.streamableHttp
          ? (nextRequiresBearer ?? old.requiresBearer)
          : false,
      connectTimeoutSeconds:
          (arguments['connectTimeoutSeconds'] as num?)?.toInt() ??
          old.connectTimeoutSeconds,
      callTimeoutSeconds:
          (arguments['callTimeoutSeconds'] as num?)?.toInt() ??
          old.callTimeoutSeconds,
    );

    final bind = arguments['bindToAssistant'] as bool?;
    final saved = await service.saveServer(
      updatedProfile,
      clearSecretsOnDestinationChange: true,
      bindAssistantId: assistantId,
      bindToAssistant: bind,
    );
    onMutated?.call();

    final secretFields = _buildSecretFields(
      saved.entry.profile,
      includeBearer:
          nextRequiresBearer == true &&
          saved.entry.profile.credentialRef == null,
      headerKeys: _stringList(arguments['secretHeaderKeys']),
      envKeys: _stringList(arguments['secretEnvKeys']),
    );
    List<String> savedSecrets = const [];
    var secretsCancelled = false;
    if (secretFields.isNotEmpty) {
      final collected = await _collectSecrets(
        service,
        saved.entry.profile,
        secretFields,
        context,
        cancellation,
        prompt: arguments['prompt'] as String?,
      );
      savedSecrets = collected.savedKeys;
      secretsCancelled = collected.cancelled;
    }

    final autoTest = arguments['autoTest'] as bool? ?? true;
    McpTestResult? testResult;
    if (autoTest && saved.entry.profile.enabled && !secretsCancelled) {
      testResult = await service.testServer(
        saved.entry.profile.id,
        cancellation,
      );
      if (testResult.ok) onMutated?.call();
    }
    final latest =
        (await service.repository.get(saved.entry.profile.id)) ?? saved.entry;
    return ToolOutcome.success(
      jsonEncode({
        'action': 'update',
        'server': service.summarizeEntry(latest),
        if (saved.clearedSecretKeys.isNotEmpty)
          'clearedSecretKeys': saved.clearedSecretKeys,
        if (savedSecrets.isNotEmpty) 'configuredSecrets': savedSecrets,
        if (secretsCancelled) 'secretsCancelled': true,
        if (testResult != null) 'test': testResult.toSummaryJson(),
      }),
    );
  }

  Future<ToolOutcome> _test(
    Map<String, dynamic> arguments,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final service = await _service;
    final target = (arguments['server'] ?? arguments['name'] ?? '')
        .toString()
        .trim();
    if (target.isEmpty) {
      return const ToolOutcome.failure(
        'test 需要提供 server（服务 ID 或名称）',
        errorCode: 'invalidArguments',
      );
    }
    final existing = await service.repository.findByNameOrId(target);
    if (existing == null || existing.profile.deleting) {
      return ToolOutcome.failure('MCP 服务「$target」不存在', errorCode: 'notFound');
    }
    final result = await service.testServer(existing.profile.id, cancellation);
    if (result.ok) onMutated?.call();
    return ToolOutcome(
      ok: result.ok,
      content: jsonEncode(result.toSummaryJson()),
      errorCode: result.ok ? null : result.errorCode,
    );
  }

  Future<ToolOutcome> _setEnabled(
    Map<String, dynamic> arguments,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final service = await _service;
    final target = (arguments['server'] ?? arguments['name'] ?? '')
        .toString()
        .trim();
    if (target.isEmpty) {
      return const ToolOutcome.failure(
        'set_enabled 需要提供 server（服务 ID 或名称）',
        errorCode: 'invalidArguments',
      );
    }
    final existing = await service.repository.findByNameOrId(target);
    if (existing == null || existing.profile.deleting) {
      return ToolOutcome.failure('MCP 服务「$target」不存在', errorCode: 'notFound');
    }
    final updated = await service.setEnabled(
      existing.profile.id,
      enabled: arguments['enabled'] as bool?,
      assistantId: assistantId,
      bindToAssistant: arguments['bindToAssistant'] as bool?,
    );
    onMutated?.call();
    final autoTest =
        arguments['autoTest'] as bool? ??
        (arguments['enabled'] == true && updated.tools.isEmpty);
    McpTestResult? testResult;
    if (autoTest && updated.profile.enabled) {
      testResult = await service.testServer(updated.profile.id, cancellation);
      if (testResult.ok) onMutated?.call();
    }
    final latest =
        (await service.repository.get(updated.profile.id)) ?? updated;
    return ToolOutcome.success(
      jsonEncode({
        'action': 'set_enabled',
        'server': service.summarizeEntry(latest),
        if (testResult != null) 'test': testResult.toSummaryJson(),
      }),
    );
  }

  Future<ToolOutcome> _remove(
    Map<String, dynamic> arguments,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final service = await _service;
    final target = (arguments['server'] ?? arguments['name'] ?? '')
        .toString()
        .trim();
    if (target.isEmpty) {
      return const ToolOutcome.failure(
        'remove 需要提供 server（服务 ID 或名称）',
        errorCode: 'invalidArguments',
      );
    }
    final existing = await service.repository.findByNameOrId(target);
    if (existing == null) {
      return ToolOutcome.failure('MCP 服务「$target」不存在', errorCode: 'notFound');
    }
    await service.deleteServer(existing.profile.id);
    onMutated?.call();
    return ToolOutcome.success(
      jsonEncode({
        'action': 'remove',
        'removed': existing.profile.name,
        'id': existing.profile.id,
      }),
    );
  }

  Future<ToolOutcome> _importJson(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final service = await _service;
    final rawJson = (arguments['json'] as String?)?.trim() ?? '';
    if (rawJson.isEmpty) {
      return const ToolOutcome.failure(
        'import_json 需要提供 json 配置文本',
        errorCode: 'invalidArguments',
      );
    }
    final bind = arguments['bindToAssistant'] as bool? ?? true;
    final items = await service.importFromJson(
      rawJson,
      assistantId: assistantId,
      bindToAssistant: bind,
      acceptInlineSecrets: false,
    );
    onMutated?.call();
    final autoTest = arguments['autoTest'] as bool? ?? true;
    final results = <Map<String, dynamic>>[];
    for (final item in items) {
      final profile = item.entry.profile;
      var secretsCancelled = false;
      var configuredSecrets = const <String>[];
      if (item.needsSecrets) {
        final fields = _buildSecretFields(
          profile,
          includeBearer: item.missingBearer,
          headerKeys: item.missingHeaderKeys,
          envKeys: item.missingEnvSecretKeys,
        );
        final collected = await _collectSecrets(
          service,
          profile,
          fields,
          context,
          cancellation,
          prompt: arguments['prompt'] as String?,
        );
        configuredSecrets = collected.savedKeys;
        secretsCancelled = collected.cancelled;
      }
      McpTestResult? testResult;
      if (autoTest && profile.enabled && !secretsCancelled) {
        testResult = await service.testServer(profile.id, cancellation);
        if (testResult.ok) onMutated?.call();
      }
      final latest = (await service.repository.get(profile.id)) ?? item.entry;
      results.add({
        'server': service.summarizeEntry(
          latest,
          boundToAssistant: bind && assistantId != null,
        ),
        if (configuredSecrets.isNotEmpty)
          'configuredSecrets': configuredSecrets,
        if (secretsCancelled) 'secretsCancelled': true,
        if (testResult != null) 'test': testResult.toSummaryJson(),
      });
    }
    return ToolOutcome.success(
      jsonEncode({
        'action': 'import_json',
        'count': results.length,
        'servers': results,
      }),
    );
  }

  Future<ToolOutcome> _requestSecretsAction(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final service = await _service;
    final target = (arguments['server'] ?? arguments['name'] ?? '')
        .toString()
        .trim();
    if (target.isEmpty) {
      return const ToolOutcome.failure(
        'request_secrets 需要提供 server（服务 ID 或名称）',
        errorCode: 'invalidArguments',
      );
    }
    final existing = await service.repository.findByNameOrId(target);
    if (existing == null || existing.profile.deleting) {
      return ToolOutcome.failure('MCP 服务「$target」不存在', errorCode: 'notFound');
    }
    final profile = existing.profile;
    final fields = _buildSecretFields(
      profile,
      includeBearer:
          arguments['requiresBearer'] == true ||
          (profile.transport == McpTransport.streamableHttp &&
              _stringList(arguments['secretHeaderKeys']).isEmpty &&
              _stringList(arguments['secretEnvKeys']).isEmpty),
      headerKeys: _stringList(arguments['secretHeaderKeys']),
      envKeys: _stringList(arguments['secretEnvKeys']),
    );
    if (fields.isEmpty) {
      return const ToolOutcome.failure(
        '请指定需要收集的凭据项（requiresBearer、secretHeaderKeys 或 secretEnvKeys）',
        errorCode: 'invalidArguments',
      );
    }
    final collected = await _collectSecrets(
      service,
      profile,
      fields,
      context,
      cancellation,
      prompt: arguments['prompt'] as String?,
    );
    if (collected.cancelled) {
      return ToolOutcome.success(
        jsonEncode({
          'action': 'request_secrets',
          'server': profile.name,
          'submitted': false,
          'message': '用户取消了凭据输入',
        }),
      );
    }
    onMutated?.call();
    final autoTest = arguments['autoTest'] as bool? ?? true;
    McpTestResult? testResult;
    if (autoTest && profile.enabled) {
      testResult = await service.testServer(profile.id, cancellation);
      if (testResult.ok) onMutated?.call();
    }
    return ToolOutcome.success(
      jsonEncode({
        'action': 'request_secrets',
        'server': profile.name,
        'submitted': true,
        'configuredSecrets': collected.savedKeys,
        if (testResult != null) 'test': testResult.toSummaryJson(),
      }),
    );
  }

  List<McpSecretField> _buildSecretFields(
    McpServerProfile profile, {
    required bool includeBearer,
    required List<String> headerKeys,
    required List<String> envKeys,
  }) {
    final fields = <McpSecretField>[];
    if (includeBearer && profile.transport == McpTransport.streamableHttp) {
      fields.add(
        McpSecretField(
          kind: McpSecretFieldKind.bearer,
          key: 'Authorization',
          label: 'Bearer Token',
          hint: '填入访问令牌（无需带 Bearer 前缀）',
          alreadyConfigured: profile.credentialRef != null,
        ),
      );
    }
    for (final key in headerKeys) {
      if (profile.transport != McpTransport.streamableHttp) continue;
      fields.add(
        McpSecretField(
          kind: McpSecretFieldKind.header,
          key: key,
          label: 'HTTP 请求头 · $key',
          alreadyConfigured: profile.headerRefs.containsKey(key),
        ),
      );
    }
    for (final key in envKeys) {
      if (profile.transport != McpTransport.stdio) continue;
      fields.add(
        McpSecretField(
          kind: McpSecretFieldKind.env,
          key: key,
          label: '环境变量 · $key',
          alreadyConfigured:
              profile.command?.environmentSecretRefs.containsKey(key) ?? false,
        ),
      );
    }
    return fields;
  }

  Future<({List<String> savedKeys, bool cancelled})> _collectSecrets(
    McpManagementService service,
    McpServerProfile profile,
    List<McpSecretField> fields,
    ToolContext context,
    RunCancellation cancellation, {
    String? prompt,
  }) async {
    final handler = requestSecrets;
    if (handler == null) {
      throw const OperationFailure('当前会话暂不支持安全凭据输入，请前往「设置 → MCP 服务」填写凭据');
    }
    final result = await handler(
      McpSecretInputRequest(
        runId: context.runId,
        toolCallId: context.toolCallId,
        serverId: profile.id,
        serverName: profile.name,
        fields: fields,
        prompt: prompt,
      ),
      cancellation,
    );
    cancellation.throwIfCancelled();
    if (!result.submitted) {
      return (savedKeys: const <String>[], cancelled: true);
    }
    final savedKeys = await service.saveSecrets(profile.id, result);
    return (savedKeys: savedKeys, cancelled: false);
  }

  List<String> _stringList(Object? raw) {
    if (raw == null) return const [];
    if (raw is! List || raw.any((e) => e is! String)) {
      throw const OperationFailure('列表参数必须是字符串数组');
    }
    return [
      for (final item in raw.cast<String>())
        if (item.trim().isNotEmpty) item.trim(),
    ];
  }

  Map<String, String> _stringMap(Object? raw) {
    if (raw == null) return const {};
    if (raw is! Map) throw const OperationFailure('env 必须是键值对对象');
    final map = <String, String>{};
    for (final entry in raw.entries) {
      if (entry.value is! String) {
        throw OperationFailure('env 中的「${entry.key}」必须是字符串');
      }
      map[entry.key.toString()] = entry.value as String;
    }
    return map;
  }
}
