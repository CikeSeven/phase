import '../../core/error/failure.dart';
import 'mcp_capabilities.dart';
import 'tool_source.dart';

/// 支持 Streamable HTTP（2025-03-26+）、旧版 HTTP+SSE（2024-11-05）与本地 stdio。
enum McpTransport { streamableHttp, sse, stdio }

extension McpTransportInfo on McpTransport {
  bool get isRemoteHttp =>
      this == McpTransport.streamableHttp || this == McpTransport.sse;

  String get shortLabel => switch (this) {
    McpTransport.streamableHttp => 'HTTP',
    McpTransport.sse => 'SSE',
    McpTransport.stdio => 'stdio',
  };
}

/// 远程 MCP 服务鉴权方式。
enum McpAuthMode { none, bearer, oauth }

/// MCP 工具向模型暴露的方式：智能按数量切换、始终直连展开或始终按需代理。
enum McpToolExposureMode { auto, direct, proxy }

const mcpAutoProxyThreshold = 12;

McpToolExposureMode mcpToolExposureModeFromName(String? name) => switch (name) {
  'direct' => McpToolExposureMode.direct,
  'proxy' => McpToolExposureMode.proxy,
  _ => McpToolExposureMode.auto,
};

extension McpToolExposureModeLabel on McpToolExposureMode {
  String get label => switch (this) {
    McpToolExposureMode.auto => '智能切换',
    McpToolExposureMode.direct => '全部直连',
    McpToolExposureMode.proxy => '按需代理',
  };

  String get description => switch (this) {
    McpToolExposureMode.auto => '超过 $mcpAutoProxyThreshold 个 MCP 工具时自动切为按需搜索调用',
    McpToolExposureMode.direct => '始终直接暴露全部已启用 MCP 工具定义',
    McpToolExposureMode.proxy => '始终用 mcp_search 与 mcp_call 按需发现并调用',
  };
}

/// 隐藏 URL 中的用户信息、查询参数与片段，避免将敏感凭据展示给模型、界面或日志。
String redactedMcpEndpoint(String endpoint) {
  final uri = Uri.tryParse(endpoint);
  if (uri == null || !uri.hasScheme) return endpoint;
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path,
  ).toString();
}

/// stdio 启动命令：executable + argv；cwd 未指定时使用 guest 服务目录，不拼接 shell 命令。
/// environment 为明文变量；environmentSecretRefs 只保存安全存储引用。
class McpStdioCommand {
  const McpStdioCommand({
    required this.executable,
    this.args = const [],
    this.cwd,
    this.environment = const {},
    this.environmentSecretRefs = const {},
  });
  final String executable;
  final List<String> args;
  final String? cwd;
  final Map<String, String> environment;
  final Map<String, String> environmentSecretRefs;

  McpStdioCommand copyWith({
    String? executable,
    List<String>? args,
    String? cwd,
    bool clearCwd = false,
    Map<String, String>? environment,
    Map<String, String>? environmentSecretRefs,
  }) => McpStdioCommand(
    executable: executable ?? this.executable,
    args: args ?? this.args,
    cwd: clearCwd ? null : (cwd ?? this.cwd),
    environment: environment ?? this.environment,
    environmentSecretRefs: environmentSecretRefs ?? this.environmentSecretRefs,
  );

  /// 仓储保存敏感环境变量引用时整体替换；空映射即清除全部引用。
  McpStdioCommand withSecretRefs(Map<String, String> refs) => McpStdioCommand(
    executable: executable,
    args: args,
    cwd: cwd,
    environment: environment,
    environmentSecretRefs: Map.unmodifiable(refs),
  );

  Map<String, dynamic> toJson() => {
    'executable': executable,
    'args': args,
    'cwd': cwd,
    'environment': environment,
    'environmentSecretRefs': environmentSecretRefs,
  };

  factory McpStdioCommand.fromJson(Map<String, dynamic> json) =>
      McpStdioCommand(
        executable: json['executable'] as String,
        args: List<String>.unmodifiable(
          (json['args'] as List? ?? const []).cast<String>(),
        ),
        cwd: json['cwd'] as String?,
        environment: Map<String, String>.unmodifiable(
          (json['environment'] as Map? ?? const {}).cast<String, String>(),
        ),
        environmentSecretRefs: Map<String, String>.unmodifiable(
          (json['environmentSecretRefs'] as Map? ?? const {})
              .cast<String, String>(),
        ),
      );
}

class McpServerProfile {
  McpServerProfile({
    required this.id,
    required this.name,
    required this.endpoint,
    required this.definitionRevision,
    required this.createdAt,
    required this.updatedAt,
    this.transport = McpTransport.streamableHttp,
    this.command,
    this.enabled = true,
    bool requiresBearer = false,
    McpAuthMode? authMode,
    this.credentialRef,
    this.credentialRefs = const [],
    this.headerRefs = const {},
    this.oauthClientId,
    this.oauthScopes = const [],
    this.oauthCredentialRef,
    this.connectTimeoutSeconds = 15,
    this.callTimeoutSeconds = 60,
    this.deleting = false,
  }) : authMode =
           authMode ?? (requiresBearer ? McpAuthMode.bearer : McpAuthMode.none),
       requiresBearer = authMode != null
           ? authMode == McpAuthMode.bearer
           : requiresBearer;

  final String id;
  final String name;

  /// stdio 传输不使用 endpoint，固定为空字符串。
  final String endpoint;
  final McpTransport transport;
  final McpStdioCommand? command;
  final String definitionRevision;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool enabled;
  final McpAuthMode authMode;
  final bool requiresBearer;
  final String? credentialRef;
  final List<String> credentialRefs;
  final Map<String, String> headerRefs;

  /// 可选预注册 OAuth Client ID；为空时在授权流程中自动走 RFC 7591 动态注册。
  final String? oauthClientId;

  /// 可选 OAuth Scope 列表。
  final List<String> oauthScopes;

  /// `SecureKeyStorage` 中保存 OAuth Token 集合的引用键（不存明文）。
  final String? oauthCredentialRef;
  final int connectTimeoutSeconds;
  final int callTimeoutSeconds;
  final bool deleting;

  bool get isOAuthAuthorized =>
      authMode == McpAuthMode.oauth &&
      oauthCredentialRef != null &&
      oauthCredentialRef!.isNotEmpty;

  void validate() {
    if (name.trim().isEmpty || name.length > 100) {
      throw const OperationFailure('MCP 服务名称应为 1–100 个字符');
    }
    if (connectTimeoutSeconds < 1 ||
        connectTimeoutSeconds > 120 ||
        callTimeoutSeconds < 1 ||
        callTimeoutSeconds > 300) {
      throw const OperationFailure('连接超时应为 1–120 秒，调用超时应为 1–300 秒');
    }
    if (transport.isRemoteHttp) {
      final uri = Uri.tryParse(endpoint);
      if (uri == null ||
          !['http', 'https'].contains(uri.scheme) ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasFragment) {
        throw const OperationFailure('请填写不含内嵌用户名密码或片段的 HTTP(S) 地址');
      }
      return;
    }
    final command = this.command;
    if (command == null) {
      throw const OperationFailure('stdio 服务需要启动命令');
    }
    final exe = command.executable.trim();
    if (exe.isEmpty ||
        exe.contains('\u0000') ||
        exe.contains(RegExp(r'[\r\n]')) ||
        exe.length > 4096) {
      throw const OperationFailure('请填写有效的启动程序（如 npx、node、python3 或绝对路径）');
    }
    if (command.args.length > 128 ||
        command.args.fold(0, (total, arg) => total + arg.length) > 131072 ||
        command.args.any((arg) => arg.contains('\u0000'))) {
      throw const OperationFailure('启动参数过长或包含无效字符');
    }
    final cwd = command.cwd;
    if (cwd != null &&
        (!cwd.startsWith('/') || cwd.contains('\u0000') || cwd.length > 4096)) {
      throw const OperationFailure('guest 工作目录应为以 / 开头的路径');
    }
    if (command.environment.length > 32 ||
        command.environmentSecretRefs.length > 32) {
      throw const OperationFailure('环境变量最多 32 项');
    }
    for (final entry in {
      ...command.environment,
      ...command.environmentSecretRefs,
    }.entries) {
      if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(entry.key)) {
        throw const OperationFailure('环境变量名称只允许字母、数字与下划线，且不以数字开头');
      }
      if (command.environment.containsKey(entry.key) &&
          command.environmentSecretRefs.containsKey(entry.key)) {
        throw const OperationFailure('同名环境变量不能同时明文保存与加密保存');
      }
    }
    for (final value in command.environment.values) {
      if (value.contains('\u0000') || value.length > 32768) {
        throw const OperationFailure('环境变量值过长或包含无效字符');
      }
    }
  }

  McpServerProfile copyWith({
    String? name,
    String? endpoint,
    McpTransport? transport,
    McpStdioCommand? command,
    bool dropCommand = false,
    String? definitionRevision,
    DateTime? updatedAt,
    bool? enabled,
    McpAuthMode? authMode,
    bool? requiresBearer,
    String? credentialRef,
    bool clearCredentialRef = false,
    List<String>? credentialRefs,
    Map<String, String>? headerRefs,
    String? oauthClientId,
    bool clearOAuthClientId = false,
    List<String>? oauthScopes,
    String? oauthCredentialRef,
    bool clearOAuthCredentialRef = false,
    int? connectTimeoutSeconds,
    int? callTimeoutSeconds,
    bool? deleting,
  }) {
    final resolvedAuthMode =
        authMode ??
        (requiresBearer != null
            ? (requiresBearer
                  ? McpAuthMode.bearer
                  : (this.authMode == McpAuthMode.bearer
                        ? McpAuthMode.none
                        : this.authMode))
            : this.authMode);
    return McpServerProfile(
      id: id,
      name: name ?? this.name,
      endpoint: endpoint ?? this.endpoint,
      transport: transport ?? this.transport,
      command: dropCommand ? null : (command ?? this.command),
      definitionRevision: definitionRevision ?? this.definitionRevision,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      enabled: enabled ?? this.enabled,
      authMode: resolvedAuthMode,
      credentialRef: clearCredentialRef
          ? null
          : (credentialRef ?? this.credentialRef),
      credentialRefs: credentialRefs ?? this.credentialRefs,
      headerRefs: headerRefs ?? this.headerRefs,
      oauthClientId: clearOAuthClientId
          ? null
          : (oauthClientId ?? this.oauthClientId),
      oauthScopes: oauthScopes ?? this.oauthScopes,
      oauthCredentialRef: clearOAuthCredentialRef
          ? null
          : (oauthCredentialRef ?? this.oauthCredentialRef),
      connectTimeoutSeconds:
          connectTimeoutSeconds ?? this.connectTimeoutSeconds,
      callTimeoutSeconds: callTimeoutSeconds ?? this.callTimeoutSeconds,
      deleting: deleting ?? this.deleting,
    );
  }

  Map<String, dynamic> toJson() {
    final command = this.command;
    return {
      'id': id,
      'name': name,
      'transport': transport.name,
      'endpoint': endpoint,
      if (command != null) 'command': command.toJson(),
      'definitionRevision': definitionRevision,
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
      'enabled': enabled,
      'authMode': authMode.name,
      'requiresBearer': requiresBearer,
      'credentialRef': credentialRef,
      'credentialRefs': credentialRefs,
      'headerRefs': headerRefs,
      if (oauthClientId != null) 'oauthClientId': oauthClientId,
      if (oauthScopes.isNotEmpty) 'oauthScopes': oauthScopes,
      if (oauthCredentialRef != null) 'oauthCredentialRef': oauthCredentialRef,
      'connectTimeoutSeconds': connectTimeoutSeconds,
      'callTimeoutSeconds': callTimeoutSeconds,
      'deleting': deleting,
    };
  }

  factory McpServerProfile.fromJson(Map<String, dynamic> json) {
    final transport = McpServerProfile._transport(json['transport'] as String?);
    final requiresBearer = json['requiresBearer'] as bool? ?? false;
    final authMode = McpServerProfile._authMode(
      json['authMode'] as String?,
      requiresBearer: requiresBearer,
    );
    return McpServerProfile(
      id: json['id'] as String,
      name: json['name'] as String,
      endpoint: json['endpoint'] as String? ?? '',
      transport: transport,
      command: json['command'] is Map<String, dynamic>
          ? McpStdioCommand.fromJson(json['command'] as Map<String, dynamic>)
          : null,
      definitionRevision: json['definitionRevision'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
      enabled: json['enabled'] as bool,
      authMode: authMode,
      credentialRef: json['credentialRef'] as String?,
      credentialRefs: List<String>.unmodifiable(
        (json['credentialRefs'] as List).cast<String>(),
      ),
      headerRefs: Map<String, String>.unmodifiable(
        (json['headerRefs'] as Map).cast<String, String>(),
      ),
      oauthClientId: json['oauthClientId'] as String?,
      oauthScopes: List<String>.unmodifiable(
        (json['oauthScopes'] as List? ?? const []).cast<String>(),
      ),
      oauthCredentialRef: json['oauthCredentialRef'] as String?,
      connectTimeoutSeconds: json['connectTimeoutSeconds'] as int,
      callTimeoutSeconds: json['callTimeoutSeconds'] as int,
      deleting: json['deleting'] as bool,
    );
  }

  static McpTransport _transport(String? name) => switch (name) {
    'stdio' => McpTransport.stdio,
    'sse' => McpTransport.sse,
    _ => McpTransport.streamableHttp,
  };

  static McpAuthMode _authMode(String? name, {required bool requiresBearer}) =>
      switch (name) {
        'oauth' => McpAuthMode.oauth,
        'bearer' => McpAuthMode.bearer,
        'none' => McpAuthMode.none,
        _ => requiresBearer ? McpAuthMode.bearer : McpAuthMode.none,
      };
}

class McpServerEntry {
  McpServerEntry({
    required this.profile,
    this.tools = const [],
    this.protocolVersion,
    this.capabilities = const McpServerCapabilities(),
    this.resources = const [],
    this.resourceTemplates = const [],
    this.prompts = const [],
  });

  final McpServerProfile profile;
  final List<ToolSnapshot> tools;
  final String? protocolVersion;
  final McpServerCapabilities capabilities;
  final List<McpResource> resources;
  final List<McpResourceTemplate> resourceTemplates;
  final List<McpPrompt> prompts;
}

/// 名称只是模型侧别名；执行使用持久化的来源 ID 和原名，不反解别名。
String mcpToolName(String serverId, String originalName, {String? serverName}) {
  String cleanSegment(String value) => value
      .toLowerCase()
      .replaceAll(RegExp('[^a-z0-9_-]'), '_')
      .replaceAll(RegExp('_+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');

  final rawServer = serverName != null && serverName.trim().isNotEmpty
      ? cleanSegment(serverName.trim())
      : '';
  final serverPart = rawServer.isNotEmpty
      ? rawServer.substring(0, rawServer.length.clamp(0, 20))
      : cleanSegment(serverId)
            .substring(0, cleanSegment(serverId).length.clamp(0, 12));
  final toolClean = originalName.replaceAll(RegExp('[^a-zA-Z0-9_-]'), '_');
  final joined = 'mcp__${serverPart.isEmpty ? 'srv' : serverPart}__$toolClean';
  final needsHash =
      toolClean != originalName || rawServer.isEmpty || joined.length > 64;
  if (!needsHash) return joined;
  final digest = definitionDigest([serverId, originalName]).substring(0, 10);
  final prefix = joined.substring(0, joined.length.clamp(0, 64 - 11));
  return '${prefix}_$digest';
}

ToolSnapshot mcpToolSnapshot(
  McpServerProfile profile,
  Map<String, dynamic> tool,
) {
  final original = tool['name'];
  final schema = tool['inputSchema'];
  if (original is! String ||
      original.isEmpty ||
      schema is! Map<String, dynamic> ||
      schema['type'] != 'object' ||
      (tool['description'] != null && tool['description'] is! String)) {
    throw const McpFailure('invalidDefinition', 'MCP 返回了无效的工具定义');
  }
  return ToolSnapshot(
    name: mcpToolName(profile.id, original, serverName: profile.name),
    description: tool['description'] as String? ?? '',
    inputSchema: schema,
    source: ToolSource(
      kind: ToolSourceKind.mcp,
      id: profile.id,
      originalName: original,
      definitionRevision: definitionDigest([profile.definitionRevision, tool]),
      // 服务端 annotations 不授予只读权限。
      effectClass: ToolEffectClass.unknown,
    ),
  );
}
