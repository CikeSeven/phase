import '../../../core/error/failure.dart';
import '../../../data/models/agent_run.dart';
import '../../../data/models/mcp_capabilities.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/mcp_server_repository.dart';
import '../tools/tool.dart';
import 'mcp_client.dart';
import 'mcp_connections.dart';
import 'mcp_oauth.dart';
import 'mcp_tool.dart';

/// 一次运行的 MCP 连接与工具池；支持同轮热重载（保留未变更服务的活连接）。
class McpRunRuntime {
  McpRunRuntime({
    required this.run,
    required this.repository,
    required this.assistants,
    required this.connections,
    McpOAuthManager? oauth,
    List<McpServerEntry>? initialEntries,
  }) : _ownsOAuth = oauth == null,
       _oauth = oauth ?? McpOAuthManager(),
       _entries = initialEntries ?? _entriesFromRun(run);

  final McpConnections connections;
  final AgentRun run;
  final McpServerRepository repository;
  final AssistantRepository assistants;
  final bool _ownsOAuth;
  final McpOAuthManager _oauth;
  final Map<String, McpClient> _clients = {};
  final Map<String, Future<McpClient>> _connecting = {};
  List<McpServerEntry> _entries;
  bool _closed = false;

  static List<McpServerEntry> _entriesFromRun(AgentRun run) {
    final byServer = <String, List<ToolSnapshot>>{};
    for (final snapshot in run.configuration.toolSnapshots) {
      if (snapshot.source.kind == ToolSourceKind.mcp) {
        (byServer[snapshot.source.id] ??= []).add(snapshot);
      }
    }
    return [
      for (final profile in run.configuration.mcpServers)
        McpServerEntry(
          profile: profile,
          tools: byServer[profile.id] ?? const [],
        ),
    ];
  }

  List<McpServerEntry> get activeEntries => List.unmodifiable(_entries);

  int get totalToolCount =>
      _entries.fold(0, (sum, entry) => sum + entry.tools.length);

  bool get hasAnyResources => _entries.any(
    (entry) =>
        entry.capabilities.resources ||
        entry.resources.isNotEmpty ||
        entry.resourceTemplates.isNotEmpty,
  );

  bool get hasAnyPrompts => _entries.any(
    (entry) => entry.capabilities.prompts || entry.prompts.isNotEmpty,
  );

  McpServerEntry? resolveServer(String serverQuery) {
    final needle = serverQuery.trim().toLowerCase();
    if (needle.isEmpty) return null;
    for (final entry in _entries) {
      if (entry.profile.id.toLowerCase() == needle ||
          entry.profile.name.toLowerCase() == needle) {
        return entry;
      }
    }
    return null;
  }

  /// 运行中途热重载：关闭已移除/停用/配置变化的服务连接，保留未变化服务的活连接。
  Future<void> reload(List<McpServerEntry> nextEntries) async {
    if (_closed) return;
    final nextById = {for (final entry in nextEntries) entry.profile.id: entry};
    final toClose = <String>[];
    for (final entry in _clients.entries) {
      final updated = nextById[entry.key];
      if (updated == null ||
          !updated.profile.enabled ||
          updated.profile.deleting ||
          updated.profile.definitionRevision !=
              entry.value.profile.definitionRevision) {
        toClose.add(entry.key);
      }
    }
    for (final id in toClose) {
      final client = _clients.remove(id);
      if (client != null) await connections.release(client);
    }
    _entries = List.unmodifiable(nextEntries);
  }

  /// 直连模式下的全部 MCP 工具（自动防跨服务重名碰撞）。
  List<Tool> tools() {
    final usedNames = <String>{};
    final result = <Tool>[];
    for (final entry in _entries) {
      for (final rawSnapshot in entry.tools) {
        var snapshot = rawSnapshot;
        if (!usedNames.add(snapshot.name)) {
          final fallback = mcpToolName(
            entry.profile.id,
            snapshot.source.originalName,
          );
          usedNames.add(fallback);
          snapshot = ToolSnapshot(
            name: fallback,
            description: snapshot.description,
            inputSchema: snapshot.inputSchema,
            source: snapshot.source,
          );
        }
        result.add(
          McpTool(
            definition: snapshot,
            serverName: entry.profile.name,
            transport: entry.profile.transport,
            supportsImages: run.configuration.supportsImages,
            invoke: (arguments, cancellation, context) => _invokeSnapshot(
              entry.profile,
              snapshot,
              arguments,
              cancellation,
              context,
            ),
          ),
        );
      }
    }
    return result;
  }

  /// 按服务名/ID 与原始工具名定位工具，供代理模式 `mcp_call` 使用。
  (McpServerEntry, ToolSnapshot)? resolveTool(
    String serverQuery,
    String originalToolName,
  ) {
    final serverNeedle = serverQuery.trim().toLowerCase();
    final toolNeedle = originalToolName.trim();
    for (final entry in _entries) {
      if (entry.profile.id.toLowerCase() != serverNeedle &&
          entry.profile.name.toLowerCase() != serverNeedle) {
        continue;
      }
      for (final tool in entry.tools) {
        if (tool.source.originalName == toolNeedle || tool.name == toolNeedle) {
          return (entry, tool);
        }
      }
    }
    return null;
  }

  /// 代理模式 `mcp_call` 的执行入口：按需懒连接、复用结果转换与附件机制。
  Future<ToolOutcome> invokeByServerAndTool(
    String serverQuery,
    String originalToolName,
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation,
  ) async {
    final resolved = resolveTool(serverQuery, originalToolName);
    if (resolved == null) {
      throw McpFailure(
        'toolNotFound',
        '未在已启用 MCP 服务中找到「$serverQuery / $originalToolName」，请先用 mcp_search 确认名称',
      );
    }
    final (entry, snapshot) = resolved;
    final mcpTool = McpTool(
      definition: snapshot,
      serverName: entry.profile.name,
      transport: entry.profile.transport,
      supportsImages: run.configuration.supportsImages,
      invoke: (args, cancel, ctx) =>
          _invokeSnapshot(entry.profile, snapshot, args, cancel, ctx),
    );
    return mcpTool.execute(arguments, context, cancellation);
  }

  /// 读取指定 MCP 服务的资源内容（`resources/read`）。
  Future<List<McpResourceContent>> readResource(
    String serverQuery,
    String uri,
    RunCancellation cancellation,
    ToolContext context,
  ) async {
    final entry = resolveServer(serverQuery);
    if (entry == null) {
      throw McpFailure('serverNotFound', '未找到已启用的 MCP 服务「$serverQuery」');
    }
    final client = await _ensureConnectedClient(
      entry.profile,
      cancellation,
      context,
    );
    return client.readResource(uri, cancellation);
  }

  /// 渲染指定 MCP 服务的提示词模板（`prompts/get`）。
  Future<McpPromptResult> getPrompt(
    String serverQuery,
    String promptName,
    Map<String, String> arguments,
    RunCancellation cancellation,
    ToolContext context,
  ) async {
    final entry = resolveServer(serverQuery);
    if (entry == null) {
      throw McpFailure('serverNotFound', '未找到已启用的 MCP 服务「$serverQuery」');
    }
    final client = await _ensureConnectedClient(
      entry.profile,
      cancellation,
      context,
    );
    return client.getPrompt(promptName, arguments, cancellation);
  }

  Future<McpClient> _ensureConnectedClient(
    McpServerProfile fallbackProfile,
    RunCancellation cancellation,
    ToolContext context,
  ) async {
    final serverId = fallbackProfile.id;
    var client = _clients[serverId];
    if (client != null && client.state != McpConnectionState.ready) {
      _clients.remove(serverId);
      await connections.release(client);
      client = null;
    }
    if (client != null) return client;

    final inflight = _connecting[serverId];
    if (inflight != null) {
      final shared = await inflight;
      cancellation.throwIfCancelled();
      if (_closed) throw const ToolCancelled();
      return shared;
    }

    final future = _connectNewClient(fallbackProfile, cancellation, context);
    _connecting[serverId] = future;
    try {
      return await future;
    } finally {
      if (identical(_connecting[serverId], future)) {
        _connecting.remove(serverId);
      }
    }
  }

  Future<McpClient> _connectNewClient(
    McpServerProfile fallbackProfile,
    RunCancellation cancellation,
    ToolContext context,
  ) async {
    final latestEntry = await repository.get(fallbackProfile.id);
    if (latestEntry == null ||
        !latestEntry.profile.enabled ||
        latestEntry.profile.deleting) {
      throw const McpFailure('sourceDisabled', 'MCP 服务已禁用或删除，本次调用未派发');
    }
    final profile = latestEntry.profile;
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
    final environment = {...?profile.command?.environment, ...secrets};
    cancellation.throwIfCancelled();
    if (_closed) throw const ToolCancelled();
    await context.checkPermission?.call();
    final client = await connections.create(
      profile,
      bearer: bearer,
      headers: headers,
      environment: environment,
    );
    if (_closed || cancellation.isCancelled) {
      await connections.release(client);
      throw const ToolCancelled();
    }
    _clients[profile.id] = client;
    try {
      await client.connectCatalog(cancellation);
    } catch (_) {
      if (identical(_clients[profile.id], client)) {
        _clients.remove(profile.id);
      }
      await connections.release(client);
      rethrow;
    }
    return client;
  }

  Future<Map<String, dynamic>> _invokeSnapshot(
    McpServerProfile fallbackProfile,
    ToolSnapshot snapshot,
    Map<String, dynamic> arguments,
    RunCancellation cancellation,
    ToolContext context,
  ) async {
    await checkAvailable(snapshot);
    final client = await _ensureConnectedClient(
      fallbackProfile,
      cancellation,
      context,
    );
    return client.callTool(
      snapshot,
      arguments,
      cancellation,
      beforeDispatch: () async {
        await checkAvailable(snapshot);
        final policy = await currentPolicy(snapshot);
        if (policy == ToolPolicy.deny ||
            (!context.confirmed && policy == ToolPolicy.ask)) {
          throw const McpFailure('policyChanged', '工具权限已收紧，本次调用未派发');
        }
        await context.checkPermission?.call();
      },
    );
  }

  Future<void> checkAvailable(ToolSnapshot snapshot) async {
    if (_closed) throw const ToolCancelled();
    final entry = await repository.get(snapshot.source.id);
    if (entry == null || !entry.profile.enabled || entry.profile.deleting) {
      throw const McpFailure('sourceDisabled', 'MCP 服务已禁用或删除，本次调用未派发');
    }
  }

  Future<ToolPolicy> currentPolicy(ToolSnapshot snapshot) async {
    final id = run.assistantId;
    if (id == null) {
      return ToolPolicy.deny;
    }
    try {
      final assistant = await assistants.getById(id);
      return assistant?.mcpServerIds.contains(snapshot.source.id) == true
          ? ToolPolicy.allow
          : ToolPolicy.deny;
    } on StorageFailure {
      rethrow;
    } on Object catch (error) {
      throw StorageFailure('读取助手扩展范围失败', cause: error);
    }
  }

  Future<void> close() async {
    _closed = true;
    await Future.wait(_clients.values.map(connections.release));
    _clients.clear();
    _connecting.clear();
    if (_ownsOAuth) {
      _oauth.close();
    }
  }
}
