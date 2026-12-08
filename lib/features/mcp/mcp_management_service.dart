import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../../../data/models/mcp_capabilities.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/mcp_server_repository.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../tools/tool.dart';
import 'mcp_client.dart';
import 'mcp_config_import.dart';
import 'mcp_connections.dart';
import 'mcp_oauth.dart';
import 'mcp_secret_request.dart';
import 'mcp_stdio_client.dart';

part 'mcp_management_service.g.dart';

/// 面向 UI 和 AI 的统一 MCP 连接检查结果。
class McpTestResult {
  const McpTestResult({
    required this.ok,
    required this.serverId,
    required this.serverName,
    this.protocolVersion,
    this.tools = const [],
    this.resources = const [],
    this.resourceTemplates = const [],
    this.prompts = const [],
    this.errorCode,
    this.errorMessage,
    this.stderrTail,
    this.needsAuth = false,
    this.needsUbuntu = false,
  });

  final bool ok;
  final String serverId;
  final String serverName;
  final String? protocolVersion;
  final List<ToolSnapshot> tools;
  final List<McpResource> resources;
  final List<McpResourceTemplate> resourceTemplates;
  final List<McpPrompt> prompts;
  final String? errorCode;
  final String? errorMessage;
  final String? stderrTail;
  final bool needsAuth;
  final bool needsUbuntu;

  Map<String, dynamic> toSummaryJson() => {
    'ok': ok,
    'serverId': serverId,
    'serverName': serverName,
    if (protocolVersion != null) 'protocolVersion': protocolVersion,
    'toolCount': tools.length,
    'tools': [for (final t in tools.take(100)) t.source.originalName],
    if (resources.isNotEmpty) 'resourceCount': resources.length,
    if (resourceTemplates.isNotEmpty)
      'resourceTemplateCount': resourceTemplates.length,
    if (prompts.isNotEmpty) 'promptCount': prompts.length,
    if (!ok && errorCode != null) 'errorCode': errorCode,
    if (!ok && errorMessage != null) 'error': errorMessage,
    if (stderrTail != null && stderrTail!.isNotEmpty) 'stderr': stderrTail,
    if (needsAuth) 'needsAuth': true,
    if (needsUbuntu) 'needsUbuntu': true,
  };
}

class McpSaveResult {
  const McpSaveResult({required this.entry, this.clearedSecretKeys = const []});

  final McpServerEntry entry;
  final List<String> clearedSecretKeys;
}

class McpImportItemResult {
  const McpImportItemResult({
    required this.entry,
    required this.missingBearer,
    required this.missingHeaderKeys,
    required this.missingEnvSecretKeys,
  });

  final McpServerEntry entry;
  final bool missingBearer;
  final List<String> missingHeaderKeys;
  final List<String> missingEnvSecretKeys;

  bool get needsSecrets =>
      missingBearer ||
      missingHeaderKeys.isNotEmpty ||
      missingEnvSecretKeys.isNotEmpty;
}

/// 统一 MCP 管理服务：设置页（`McpController`）与 AI 工具（`ManageMcpTool`）共用。
///
/// 职责：并发互斥、配置保存与目的地变更清密钥、连接测试与 stderr 诊断、
/// 助手绑定维护、标准 JSON 导入、凭据安全落盘与删除收口。
class McpManagementService {
  McpManagementService({
    required this.repository,
    required this.assistants,
    required this.connections,
    this.loadWorkspaces,
    McpOAuthManager? oauth,
  }) : _oauth = oauth ?? McpOAuthManager();

  final McpServerRepository repository;
  final AssistantRepository assistants;
  final McpConnections connections;
  final Future<WorkspaceRepository> Function()? loadWorkspaces;
  final McpOAuthManager _oauth;

  Future<void> _tail = Future.value();

  Future<T> _exclusive<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// 返回对模型与界面安全的服务摘要列表（仅包含凭据 key 名，绝不含密文）。
  Future<List<Map<String, dynamic>>> listServerSummaries({
    String? assistantId,
  }) async {
    final entries = await repository.list();
    final assistant = assistantId == null
        ? null
        : await assistants.getById(assistantId);
    final bound = assistant?.mcpServerIds ?? const <String>{};
    return [
      for (final entry in entries)
        if (!entry.profile.deleting)
          summarizeEntry(
            entry,
            boundToAssistant: bound.contains(entry.profile.id),
          ),
    ];
  }

  Map<String, dynamic> summarizeEntry(
    McpServerEntry entry, {
    bool? boundToAssistant,
  }) {
    final p = entry.profile;
    final cmd = p.command;
    return {
      'id': p.id,
      'name': p.name,
      'transport': p.transport.name,
      'enabled': p.enabled,
      'boundToAssistant': ?boundToAssistant,
      if (p.transport.isRemoteHttp) ...{
        'endpoint': redactedMcpEndpoint(p.endpoint),
        'authMode': p.authMode.name,
        'requiresBearer': p.requiresBearer,
        'bearerConfigured': p.credentialRef != null,
        if (p.authMode == McpAuthMode.oauth)
          'oauthAuthorized': p.isOAuthAuthorized,
        'configuredHeaderKeys': p.headerRefs.keys.toList()..sort(),
      } else if (cmd != null) ...{
        'command': cmd.executable,
        'args': _redactArgs(cmd.args),
        if (cmd.cwd != null) 'cwd': cmd.cwd,
        'plainEnvKeys': cmd.environment.keys.toList()..sort(),
        'configuredEnvSecretKeys': cmd.environmentSecretRefs.keys.toList()
          ..sort(),
      },
      if (entry.protocolVersion != null)
        'protocolVersion': entry.protocolVersion,
      'toolCount': entry.tools.length,
      'tools': [for (final t in entry.tools.take(100)) t.source.originalName],
      if (entry.resources.isNotEmpty) 'resourceCount': entry.resources.length,
      if (entry.prompts.isNotEmpty) 'promptCount': entry.prompts.length,
    };
  }

  /// 保存或更新 MCP 配置；当 [clearSecretsOnDestinationChange] 为 true 且端点/命令/明文 env
  /// 变化时，强制清空旧凭据，避免已保存密钥被重定向。
  Future<McpSaveResult> saveServer(
    McpServerProfile draft, {
    String? bearer,
    Map<String, String>? headers,
    Map<String, String>? environmentSecrets,
    bool clearSecretsOnDestinationChange = false,
    String? bindAssistantId,
    bool? bindToAssistant,
  }) => _exclusive(() async {
    final previous = await repository.get(draft.id);
    var clearedKeys = const <String>[];
    var effectiveDraft = draft;
    if (clearSecretsOnDestinationChange && previous != null) {
      if (_destinationChanged(previous.profile, draft)) {
        clearedKeys = await repository.clearAllCredentials(draft.id);
        final refreshed = await repository.get(draft.id);
        if (refreshed != null) {
          effectiveDraft = draft.copyWith(
            clearCredentialRef: true,
            clearOAuthCredentialRef: true,
            credentialRefs: const [],
            headerRefs: const {},
            command: draft.command?.withSecretRefs(const {}),
          );
        }
      }
    }
    final saved = await repository.save(
      effectiveDraft,
      bearer: bearer,
      headers: headers,
      environmentSecrets: environmentSecrets,
    );
    if (!saved.enabled) {
      await connections.closeServer(saved.id);
    }
    if (bindAssistantId != null && bindToAssistant != null) {
      await _setAssistantBindingLocked(
        bindAssistantId,
        saved.id,
        bindToAssistant,
      );
    }
    final entry = (await repository.get(saved.id))!;
    return McpSaveResult(entry: entry, clearedSecretKeys: clearedKeys);
  });

  /// 连接握手、拉取工具列表并落库；返回结构化测试结果与 stderr 诊断。
  Future<McpTestResult> testServer(
    String id,
    RunCancellation cancellation,
  ) async {
    final entry = await repository.get(id);
    if (entry == null || entry.profile.deleting) {
      throw const OperationFailure('MCP 服务不存在');
    }
    final profile = entry.profile;
    McpClient? client;
    try {
      String? bearer;
      if (profile.transport.isRemoteHttp) {
        if (profile.authMode == McpAuthMode.oauth) {
          bearer = await _oauth.resolveValidAccessToken(profile, repository);
        } else if (profile.requiresBearer) {
          bearer = await repository.readBearer(profile);
        }
      }
      final headers = profile.transport.isRemoteHttp
          ? await repository.readHeaders(profile)
          : const <String, String>{};
      final secrets = profile.command == null
          ? const <String, String>{}
          : await repository.readEnvironmentSecrets(profile);
      cancellation.throwIfCancelled();
      client = await connections.create(
        profile,
        bearer: bearer,
        headers: headers,
        environment: {...?profile.command?.environment, ...secrets},
      );
      final catalog = await client.connectCatalog(cancellation);
      cancellation.throwIfCancelled();
      await repository.saveCatalog(
        profile,
        catalog.tools,
        catalog.protocolVersion,
        capabilities: catalog.capabilities,
        resources: catalog.resources,
        resourceTemplates: catalog.resourceTemplates,
        prompts: catalog.prompts,
      );
      return McpTestResult(
        ok: true,
        serverId: profile.id,
        serverName: profile.name,
        protocolVersion: catalog.protocolVersion,
        tools: catalog.tools,
        resources: catalog.resources,
        resourceTemplates: catalog.resourceTemplates,
        prompts: catalog.prompts,
      );
    } on ToolCancelled {
      rethrow;
    } on Failure catch (failure) {
      final stderr = client is McpStdioClient ? client.stderrTail : null;
      final isAuth =
          failure is McpFailure &&
          (failure.code == 'authentication' ||
              failure.code == 'unauthorized' ||
              failure.code == 'oauthRequired' ||
              failure.userMessage.contains('401') ||
              failure.userMessage.contains('403') ||
              failure.userMessage.contains('凭据') ||
              failure.userMessage.contains('鉴权'));
      final isUbuntu =
          failure is WorkspaceFailure && failure.code == 'environmentMissing';
      return McpTestResult(
        ok: false,
        serverId: profile.id,
        serverName: profile.name,
        errorCode: failure is McpFailure
            ? failure.code
            : failure is WorkspaceFailure
            ? failure.code
            : 'testFailed',
        errorMessage: failure.userMessage,
        stderrTail: stderr,
        needsAuth: isAuth,
        needsUbuntu: isUbuntu,
      );
    } on Object catch (error) {
      final stderr = client is McpStdioClient ? client.stderrTail : null;
      return McpTestResult(
        ok: false,
        serverId: profile.id,
        serverName: profile.name,
        errorCode: 'testFailed',
        errorMessage: '连接测试失败：$error',
        stderrTail: stderr,
      );
    } finally {
      if (client != null) {
        await connections.release(client);
      }
    }
  }

  /// 切换服务全局启用状态和/或当前助手的绑定状态。
  Future<McpServerEntry> setEnabled(
    String id, {
    bool? enabled,
    String? assistantId,
    bool? bindToAssistant,
  }) => _exclusive(() async {
    final existing = await repository.get(id);
    if (existing == null || existing.profile.deleting) {
      throw const OperationFailure('MCP 服务不存在');
    }
    if (enabled != null && enabled != existing.profile.enabled) {
      await repository.save(existing.profile.copyWith(enabled: enabled));
      if (!enabled) {
        await connections.closeServer(id);
      }
    }
    if (assistantId != null && bindToAssistant != null) {
      await _setAssistantBindingLocked(assistantId, id, bindToAssistant);
    }
    return (await repository.get(id))!;
  });

  /// 保存来自安全凭据底板的用户输入，只返回已保存的 key 名称列表。
  Future<List<String>> saveSecrets(String id, McpSecretInputResult input) =>
      _exclusive(() async {
        if (!input.submitted) return const [];
        await repository.updateCredentials(
          id,
          bearer: input.bearer,
          headers: input.headers,
          environmentSecrets: input.envSecrets,
        );
        await connections.closeServer(id);
        return [
          if (input.bearer != null && input.bearer!.trim().isNotEmpty)
            'Authorization (Bearer)',
          ...input.headers.keys,
          ...input.envSecrets.keys,
        ];
      });

  /// 导入标准 `mcpServers` JSON 配置。
  Future<List<McpImportItemResult>> importFromJson(
    String rawJson, {
    String? assistantId,
    bool bindToAssistant = true,
    bool acceptInlineSecrets = true,
  }) => _exclusive(() async {
    final parsed = parseMcpConfigImport(
      rawJson,
      acceptInlineSecrets: acceptInlineSecrets,
    );
    final existing = await repository.list();
    final existingNames = {
      for (final e in existing)
        if (!e.profile.deleting) e.profile.name.toLowerCase(),
    };
    final imported = <McpImportItemResult>[];
    for (final item in parsed) {
      var name = item.profile.name;
      if (existingNames.contains(name.toLowerCase())) {
        var suffix = 2;
        while (existingNames.contains('$name-$suffix'.toLowerCase())) {
          suffix++;
        }
        name = '$name-$suffix';
      }
      existingNames.add(name.toLowerCase());
      final profile = item.profile.copyWith(name: name);
      await repository.save(
        profile,
        bearer: item.inlineBearer,
        headers: item.inlineHeaders.isEmpty ? null : item.inlineHeaders,
        environmentSecrets: item.inlineEnvSecrets.isEmpty
            ? null
            : item.inlineEnvSecrets,
      );
      if (assistantId != null && bindToAssistant) {
        await _setAssistantBindingLocked(assistantId, profile.id, true);
      }
      final saved = (await repository.get(profile.id))!;
      imported.add(
        McpImportItemResult(
          entry: saved,
          missingBearer: item.missingBearer,
          missingHeaderKeys: item.missingHeaderKeys,
          missingEnvSecretKeys: item.missingEnvSecretKeys,
        ),
      );
    }
    return imported;
  });

  /// 停连、清理目录与凭据、解绑助手并删除服务。
  Future<void> deleteServer(String id) => _exclusive(() async {
    final entry = await repository.get(id);
    if (entry == null) return;
    if (!entry.profile.deleting) {
      await repository.save(entry.profile.copyWith(enabled: false));
    }
    await connections.closeServer(id);
    if (entry.profile.transport == McpTransport.stdio &&
        loadWorkspaces != null) {
      try {
        final workspaces = await loadWorkspaces!();
        final release = workspaces.retainEnvironment();
        try {
          await workspaces.filesystem.deleteMcpService(id);
          await repository.delete(id);
        } finally {
          release();
        }
        return;
      } on WorkspaceFailure {
        // 非 Android 或工作区未初始化时仍允许删除配置与凭据。
      }
    }
    await repository.delete(id);
  });

  /// 对支持 OAuth 2.1 的远程 MCP 服务执行交互式授权并保存加密令牌。
  Future<McpServerProfile> authorizeOAuth(
    String id,
    RunCancellation cancellation,
  ) => _exclusive(() async {
    final entry = await repository.get(id);
    if (entry == null || entry.profile.deleting) {
      throw const OperationFailure('MCP 服务不存在');
    }
    if (!entry.profile.transport.isRemoteHttp) {
      throw const OperationFailure('仅远程 HTTP/SSE MCP 服务支持 OAuth 2.1 授权');
    }
    final updated = await _oauth.authorize(
      entry.profile,
      repository,
      cancellation: cancellation,
    );
    await connections.closeServer(id);
    return updated;
  });

  /// 清除指定 MCP 服务已保存的 OAuth 2.1 令牌。
  Future<void> clearOAuth(String id) => _exclusive(() async {
    await connections.closeServer(id);
    await repository.clearOAuthBundle(id);
  });

  /// 面向界面（如聊天输入框 Prompt 选择器）连接指定 MCP 服务并渲染提示词模板。
  Future<McpPromptResult> fetchPrompt(
    String serverId,
    String promptName,
    Map<String, String> arguments,
    RunCancellation cancellation,
  ) async {
    final entry = await repository.get(serverId);
    if (entry == null || entry.profile.deleting || !entry.profile.enabled) {
      throw const OperationFailure('MCP 服务不可用或已禁用');
    }
    final profile = entry.profile;
    McpClient? client;
    try {
      String? bearer;
      if (profile.transport.isRemoteHttp) {
        if (profile.authMode == McpAuthMode.oauth) {
          bearer = await _oauth.resolveValidAccessToken(profile, repository);
        } else if (profile.requiresBearer) {
          bearer = await repository.readBearer(profile);
        }
      }
      final headers = profile.transport.isRemoteHttp
          ? await repository.readHeaders(profile)
          : const <String, String>{};
      final secrets = profile.command == null
          ? const <String, String>{}
          : await repository.readEnvironmentSecrets(profile);
      client = await connections.create(
        profile,
        bearer: bearer,
        headers: headers,
        environment: {...?profile.command?.environment, ...secrets},
      );
      await client.connectCatalog(cancellation);
      return await client.getPrompt(promptName, arguments, cancellation);
    } finally {
      if (client != null) {
        await connections.release(client);
      }
    }
  }

  Future<void> _setAssistantBindingLocked(
    String assistantId,
    String serverId,
    bool bind,
  ) async {
    final assistant = await assistants.getById(assistantId);
    if (assistant == null) return;
    final next = {...assistant.mcpServerIds};
    if (bind) {
      next.add(serverId);
    } else {
      next.remove(serverId);
    }
    if (next.length == assistant.mcpServerIds.length &&
        next.containsAll(assistant.mcpServerIds)) {
      return;
    }
    await assistants.save(assistant.copyWith(mcpServerIds: next));
  }

  bool _destinationChanged(McpServerProfile old, McpServerProfile next) {
    if (old.transport != next.transport) return true;
    if (old.transport.isRemoteHttp) {
      return old.endpoint != next.endpoint;
    }
    final oldCmd = old.command;
    final nextCmd = next.command;
    if (oldCmd == null || nextCmd == null) return true;
    if (oldCmd.executable != nextCmd.executable) return true;
    if (oldCmd.args.length != nextCmd.args.length) return true;
    for (var i = 0; i < oldCmd.args.length; i++) {
      if (oldCmd.args[i] != nextCmd.args[i]) return true;
    }
    if (oldCmd.environment.length != nextCmd.environment.length) return true;
    for (final entry in oldCmd.environment.entries) {
      if (nextCmd.environment[entry.key] != entry.value) return true;
    }
    return false;
  }

  List<String> _redactArgs(List<String> args) {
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
}

@Riverpod(keepAlive: true)
Future<McpManagementService> mcpManagementService(Ref ref) async =>
    McpManagementService(
      repository: await ref.watch(mcpServerRepositoryProvider.future),
      assistants: await ref.watch(assistantRepositoryProvider.future),
      connections: ref.watch(mcpConnectionsProvider),
      loadWorkspaces: () => ref.read(workspaceRepositoryProvider.future),
    );
