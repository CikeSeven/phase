import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../core/utils/id.dart';
import '../datasources/local/app_database.dart';
import '../datasources/local/secure_key_storage.dart';
import '../models/mcp_capabilities.dart';
import '../models/mcp_server_profile.dart';
import '../models/tool_source.dart';

part 'mcp_server_repository.g.dart';

class McpServerRepository {
  McpServerRepository(this._db, this._keys);
  final AppDatabase _db;
  final SecureKeyStorage _keys;

  McpServerEntry _entry(McpServerRow row) {
    final rawCaps = jsonDecode(row.capabilitiesJson);
    final rawResources = jsonDecode(row.resourcesJson);
    final rawTemplates = jsonDecode(row.resourceTemplatesJson);
    final rawPrompts = jsonDecode(row.promptsJson);
    return McpServerEntry(
      profile: McpServerProfile.fromJson(
        jsonDecode(row.profileJson) as Map<String, dynamic>,
      ),
      tools: List.unmodifiable([
        for (final tool in jsonDecode(row.toolsJson) as List)
          ToolSnapshot.fromJson(tool as Map<String, dynamic>),
      ]),
      protocolVersion: row.protocolVersion,
      capabilities: rawCaps is Map<String, dynamic>
          ? McpServerCapabilities.fromJson(rawCaps)
          : const McpServerCapabilities(),
      resources: List.unmodifiable([
        if (rawResources is List)
          for (final item in rawResources)
            if (item is Map<String, dynamic>) McpResource.fromJson(item),
      ]),
      resourceTemplates: List.unmodifiable([
        if (rawTemplates is List)
          for (final item in rawTemplates)
            if (item is Map<String, dynamic>)
              McpResourceTemplate.fromJson(item),
      ]),
      prompts: List.unmodifiable([
        if (rawPrompts is List)
          for (final item in rawPrompts)
            if (item is Map<String, dynamic>) McpPrompt.fromJson(item),
      ]),
    );
  }

  Future<List<McpServerEntry>> list() => _guard(
    () async => (await (_db.select(
      _db.mcpServers,
    )..orderBy([(t) => OrderingTerm.asc(t.id)])).get()).map(_entry).toList(),
  );

  Stream<List<McpServerEntry>> watch() async* {
    try {
      yield* (_db.select(_db.mcpServers)
            ..orderBy([(t) => OrderingTerm.asc(t.id)]))
          .watch()
          .map((rows) => rows.map(_entry).toList());
    } on Object catch (error) {
      throw StorageFailure('读取 MCP 配置失败', cause: error);
    }
  }

  Future<McpServerEntry?> get(String id) => _guard(() async {
    final row = await (_db.select(
      _db.mcpServers,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : _entry(row);
  });

  /// 按 ID 或不区分大小写的服务名称查找 MCP 服务。
  Future<McpServerEntry?> findByNameOrId(String query) async {
    final needle = query.trim();
    if (needle.isEmpty) return null;
    final direct = await get(needle);
    if (direct != null) return direct;
    final lower = needle.toLowerCase();
    for (final entry in await list()) {
      if (entry.profile.name.toLowerCase() == lower) return entry;
    }
    return null;
  }

  Future<McpServerProfile> save(
    McpServerProfile draft, {
    String? bearer,
    Map<String, String>? headers,
    Map<String, String>? environmentSecrets,
  }) => _guard(() async {
    draft.validate();
    final previous = await get(draft.id);
    if (previous?.profile.deleting == true) {
      throw const OperationFailure('请先完成此 MCP 服务的删除');
    }
    final old = previous?.profile;
    final changed =
        old == null ||
        old.transport != draft.transport ||
        old.endpoint != draft.endpoint ||
        old.authMode != draft.authMode ||
        old.requiresBearer != draft.requiresBearer ||
        old.oauthClientId != draft.oauthClientId ||
        old.oauthScopes.join('\u0000') != draft.oauthScopes.join('\u0000') ||
        old.connectTimeoutSeconds != draft.connectTimeoutSeconds ||
        old.callTimeoutSeconds != draft.callTimeoutSeconds ||
        old.command?.executable != draft.command?.executable ||
        old.command?.args.join('\u0000') !=
            draft.command?.args.join('\u0000') ||
        old.command?.cwd != draft.command?.cwd ||
        old.command?.environment.toString() !=
            draft.command?.environment.toString() ||
        old.command?.environmentSecretRefs.keys.toString() !=
            draft.command?.environmentSecretRefs.keys.toString() ||
        (bearer?.trim().isNotEmpty ?? false) ||
        headers != null ||
        environmentSecrets != null;
    // 空凭据保留旧值；免凭据模式不读取或删除它。
    var reference = old?.credentialRef;
    final references = {...?old?.credentialRefs};
    final newReferences = <String>[];
    final headerRefs = {...?old?.headerRefs};
    _validateHeaders(headers);
    _validateEnvironmentSecrets(environmentSecrets, draft.command);
    try {
      if (bearer != null && bearer.trim().isNotEmpty) {
        if (bearer.contains('\r') || bearer.contains('\n')) {
          throw const OperationFailure('Bearer 凭据不能包含换行');
        }
        reference = generateId();
        newReferences.add(reference);
        await _keys.writeMcp(reference, bearer.trim());
        references.add(reference);
      }
      if (headers != null) {
        headerRefs.clear();
        for (final entry in headers.entries) {
          final reference = generateId();
          newReferences.add(reference);
          await _keys.writeMcp(reference, entry.value);
          references.add(reference);
          headerRefs[entry.key] = reference;
        }
      }
      var command = draft.command;
      if (environmentSecrets != null) {
        final secretRefs = <String, String>{};
        for (final entry in environmentSecrets.entries) {
          final secretRef = generateId();
          newReferences.add(secretRef);
          await _keys.writeMcp(secretRef, entry.value);
          references.add(secretRef);
          secretRefs[entry.key] = secretRef;
        }
        command = command?.withSecretRefs(secretRefs);
      }
      final profile = draft.copyWith(
        command: command,
        dropCommand: draft.transport != McpTransport.stdio,
        credentialRef: reference,
        oauthCredentialRef: draft.oauthCredentialRef ?? old?.oauthCredentialRef,
        credentialRefs: List.unmodifiable(references),
        headerRefs: Map.unmodifiable(headerRefs),
        definitionRevision: changed ? generateId() : old.definitionRevision,
        updatedAt: DateTime.now(),
      );
      await _db
          .into(_db.mcpServers)
          .insertOnConflictUpdate(
            McpServersCompanion(
              id: Value(profile.id),
              profileJson: Value(jsonEncode(profile.toJson())),
              toolsJson: Value(
                jsonEncode(
                  changed
                      ? []
                      : previous!.tools.map((t) => t.toJson()).toList(),
                ),
              ),
              protocolVersion: Value(
                changed ? null : previous!.protocolVersion,
              ),
              resourcesJson: Value(
                jsonEncode(
                  changed
                      ? []
                      : previous!.resources.map((r) => r.toJson()).toList(),
                ),
              ),
              resourceTemplatesJson: Value(
                jsonEncode(
                  changed
                      ? []
                      : previous!.resourceTemplates
                            .map((t) => t.toJson())
                            .toList(),
                ),
              ),
              promptsJson: Value(
                jsonEncode(
                  changed
                      ? []
                      : previous!.prompts.map((p) => p.toJson()).toList(),
                ),
              ),
              capabilitiesJson: Value(
                jsonEncode(
                  changed
                      ? const McpServerCapabilities().toJson()
                      : previous!.capabilities.toJson(),
                ),
              ),
            ),
          );
      return profile;
    } catch (_) {
      for (final reference in newReferences) {
        await _keys.deleteMcp(reference);
      }
      rethrow;
    }
  });

  Future<void> saveCatalog(
    McpServerProfile profile,
    List<ToolSnapshot> tools,
    String version, {
    McpServerCapabilities? capabilities,
    List<McpResource> resources = const [],
    List<McpResourceTemplate> resourceTemplates = const [],
    List<McpPrompt> prompts = const [],
  }) => _guard(
    () => _db.transaction(() async {
      final current = await get(profile.id);
      if (current == null ||
          current.profile.deleting ||
          current.profile.definitionRevision != profile.definitionRevision) {
        throw const OperationFailure('MCP 配置已变化，请重新检查连接');
      }
      final effectiveCaps =
          capabilities ??
          McpServerCapabilities(
            tools: tools.isNotEmpty,
            resources: resources.isNotEmpty || resourceTemplates.isNotEmpty,
            prompts: prompts.isNotEmpty,
          );
      await (_db.update(
        _db.mcpServers,
      )..where((t) => t.id.equals(profile.id))).write(
        McpServersCompanion(
          toolsJson: Value(jsonEncode(tools.map((t) => t.toJson()).toList())),
          protocolVersion: Value(version),
          resourcesJson: Value(
            jsonEncode(resources.map((r) => r.toJson()).toList()),
          ),
          resourceTemplatesJson: Value(
            jsonEncode(resourceTemplates.map((t) => t.toJson()).toList()),
          ),
          promptsJson: Value(
            jsonEncode(prompts.map((p) => p.toJson()).toList()),
          ),
          capabilitiesJson: Value(jsonEncode(effectiveCaps.toJson())),
        ),
      );
    }),
  );

  /// 读取 OAuth 令牌与注册状态（仅经安全存储读写，不暴露明文到数据库）。
  Future<Map<String, dynamic>?> readOAuthBundle(
    McpServerProfile profile,
  ) async {
    final ref = profile.oauthCredentialRef;
    if (ref == null || ref.isEmpty) return null;
    final raw = await _keys.readMcp(ref);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  /// 持久化 OAuth 令牌集合到安全存储并登记到 `credentialRefs` 以便统一清理。
  Future<McpServerProfile> saveOAuthBundle(
    String serverId,
    Map<String, dynamic> bundle,
  ) => _guard(() async {
    final entry = await get(serverId);
    if (entry == null || entry.profile.deleting) {
      throw const OperationFailure('MCP 服务不存在');
    }
    final old = entry.profile;
    final ref = old.oauthCredentialRef ?? generateId();
    await _keys.writeMcp(ref, jsonEncode(bundle));
    final refs = {...old.credentialRefs, ref};
    final updated = old.copyWith(
      oauthCredentialRef: ref,
      credentialRefs: List.unmodifiable(refs),
      updatedAt: DateTime.now(),
    );
    await (_db.update(
      _db.mcpServers,
    )..where((t) => t.id.equals(serverId))).write(
      McpServersCompanion(profileJson: Value(jsonEncode(updated.toJson()))),
    );
    return updated;
  });

  /// 清除已保存的 OAuth 授权令牌。
  Future<McpServerProfile> clearOAuthBundle(String serverId) =>
      _guard(() async {
        final entry = await get(serverId);
        if (entry == null) throw const OperationFailure('MCP 服务不存在');
        final old = entry.profile;
        final ref = old.oauthCredentialRef;
        if (ref != null && ref.isNotEmpty) {
          await _keys.deleteMcp(ref);
        }
        final refs = [...old.credentialRefs]..remove(ref);
        final updated = old.copyWith(
          clearOAuthCredentialRef: true,
          credentialRefs: List.unmodifiable(refs),
          updatedAt: DateTime.now(),
        );
        await (_db.update(
          _db.mcpServers,
        )..where((t) => t.id.equals(serverId))).write(
          McpServersCompanion(profileJson: Value(jsonEncode(updated.toJson()))),
        );
        return updated;
      });

  Future<Map<String, String>> readHeaders(McpServerProfile profile) async {
    final result = <String, String>{};
    for (final entry in profile.headerRefs.entries) {
      final value = await _keys.readMcp(entry.value);
      if (value == null) {
        throw const McpFailure('authentication', 'MCP 自定义请求头凭据缺失，请编辑服务配置');
      }
      result[entry.key] = value;
    }
    return result;
  }

  void _validateHeaders(Map<String, String>? headers) {
    if (headers == null) return;
    const reserved = {
      'authorization',
      'host',
      'connection',
      'content-length',
      'content-type',
      'accept',
      'mcp-session-id',
      'mcp-protocol-version',
      'transfer-encoding',
    };
    final names = <String>{};
    for (final entry in headers.entries) {
      if (headers.length > 16 ||
          !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(entry.key) ||
          reserved.contains(entry.key.toLowerCase()) ||
          !names.add(entry.key.toLowerCase()) ||
          entry.value.contains('\r') ||
          entry.value.contains('\n') ||
          entry.value.length > 8192) {
        throw const OperationFailure('自定义请求头无效：最多 16 项，不能覆盖鉴权或协议头，值不能包含换行');
      }
    }
  }

  Future<String?> readBearer(McpServerProfile profile) =>
      profile.requiresBearer && profile.credentialRef != null
      ? _keys.readMcp(profile.credentialRef!)
      : Future.value(null);

  /// 解析 stdio 服务的敏感环境变量；缺失按鉴权类错误处理，不静默降级。
  Future<Map<String, String>> readEnvironmentSecrets(
    McpServerProfile profile,
  ) async {
    final result = <String, String>{};
    for (final entry
        in profile.command?.environmentSecretRefs.entries ??
            const <MapEntry<String, String>>[]) {
      final value = await _keys.readMcp(entry.value);
      if (value == null) {
        throw const McpFailure('authentication', 'MCP 环境变量凭据缺失，请编辑服务配置');
      }
      result[entry.key] = value;
    }
    return result;
  }

  void _validateEnvironmentSecrets(
    Map<String, String>? secrets,
    McpStdioCommand? command,
  ) {
    if (secrets == null) return;
    for (final entry in secrets.entries) {
      if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(entry.key) ||
          entry.value.contains('\u0000') ||
          entry.value.length > 32768) {
        throw const OperationFailure('敏感环境变量的名称或值无效');
      }
      if (command?.environment.containsKey(entry.key) ?? false) {
        throw const OperationFailure('同名环境变量不能同时明文保存与加密保存');
      }
    }
  }

  /// 增量更新单个 MCP 服务的加密凭据（仅写入安全存储，不改动端点/命令字段）。
  Future<McpServerProfile> updateCredentials(
    String id, {
    String? bearer,
    Map<String, String> headers = const {},
    Map<String, String> environmentSecrets = const {},
  }) => _guard(() async {
    final previous = await get(id);
    if (previous == null || previous.profile.deleting) {
      throw const OperationFailure('MCP 服务不存在');
    }
    final old = previous.profile;
    var reference = old.credentialRef;
    var requiresBearer = old.requiresBearer;
    final references = {...old.credentialRefs};
    final newReferences = <String>[];
    final headerRefs = {...old.headerRefs};
    final mergedHeaders = headers.isNotEmpty
        ? {for (final key in headerRefs.keys) key: 'placeholder', ...headers}
        : null;
    if (mergedHeaders != null) _validateHeaders(mergedHeaders);
    final mergedEnvSecrets = environmentSecrets.isNotEmpty
        ? environmentSecrets
        : null;
    _validateEnvironmentSecrets(mergedEnvSecrets, old.command);
    try {
      if (bearer != null && bearer.trim().isNotEmpty) {
        if (bearer.contains('\r') || bearer.contains('\n')) {
          throw const OperationFailure('Bearer 凭据不能包含换行');
        }
        reference = generateId();
        newReferences.add(reference);
        await _keys.writeMcp(reference, bearer.trim());
        references.add(reference);
        requiresBearer = true;
      }
      for (final entry in headers.entries) {
        final refId = generateId();
        newReferences.add(refId);
        await _keys.writeMcp(refId, entry.value);
        references.add(refId);
        headerRefs[entry.key] = refId;
      }
      var command = old.command;
      if (command != null && environmentSecrets.isNotEmpty) {
        final secretRefs = {...command.environmentSecretRefs};
        final plainEnv = {...command.environment};
        for (final entry in environmentSecrets.entries) {
          plainEnv.remove(entry.key);
          final refId = generateId();
          newReferences.add(refId);
          await _keys.writeMcp(refId, entry.value);
          references.add(refId);
          secretRefs[entry.key] = refId;
        }
        command = command.copyWith(
          environment: Map.unmodifiable(plainEnv),
          environmentSecretRefs: Map.unmodifiable(secretRefs),
        );
      }
      final profile = old.copyWith(
        command: command,
        requiresBearer: requiresBearer,
        credentialRef: reference,
        credentialRefs: List.unmodifiable(references),
        headerRefs: Map.unmodifiable(headerRefs),
        updatedAt: DateTime.now(),
      );
      await (_db.update(_db.mcpServers)..where((t) => t.id.equals(id))).write(
        McpServersCompanion(profileJson: Value(jsonEncode(profile.toJson()))),
      );
      return profile;
    } catch (_) {
      for (final refId in newReferences) {
        await _keys.deleteMcp(refId);
      }
      rethrow;
    }
  });

  /// 目的地变更时清空已保存的加密凭据，避免旧密钥被发往新地址或命令。
  Future<List<String>> clearAllCredentials(String id) => _guard(() async {
    final previous = await get(id);
    if (previous == null) return const [];
    final old = previous.profile;
    final clearedKeys = <String>[
      if (old.credentialRef != null) 'Authorization (Bearer)',
      if (old.oauthCredentialRef != null) 'OAuth 2.1 Token',
      ...old.headerRefs.keys,
      ...?old.command?.environmentSecretRefs.keys,
    ];
    if (clearedKeys.isEmpty && old.credentialRefs.isEmpty) return const [];
    for (final reference in old.credentialRefs) {
      await _keys.deleteMcp(reference);
    }
    final clearedProfile = old.copyWith(
      clearCredentialRef: true,
      clearOAuthCredentialRef: true,
      credentialRefs: const [],
      headerRefs: const {},
      command: old.command?.withSecretRefs(const {}),
      updatedAt: DateTime.now(),
    );
    await (_db.update(_db.mcpServers)..where((t) => t.id.equals(id))).write(
      McpServersCompanion(
        profileJson: Value(jsonEncode(clearedProfile.toJson())),
      ),
    );
    return clearedKeys;
  });

  /// 先持久化禁用，凭据删除失败仍保留可重试条目；并清理所有助手的引用。
  Future<void> delete(String id) => _guard(() async {
    final entry = await get(id);
    if (entry == null) return;
    await (_db.update(_db.mcpServers)..where((t) => t.id.equals(id))).write(
      McpServersCompanion(
        profileJson: Value(
          jsonEncode(
            entry.profile.copyWith(enabled: false, deleting: true).toJson(),
          ),
        ),
      ),
    );
    for (final reference in entry.profile.credentialRefs) {
      await _keys.deleteMcp(reference);
    }
    await _db.transaction(() async {
      await (_db.delete(_db.mcpServers)..where((t) => t.id.equals(id))).go();
      for (final row in await _db.select(_db.assistants).get()) {
        final ids = (jsonDecode(row.mcpServerIdsJson) as List).cast<String>();
        if (!ids.remove(id)) continue;
        await (_db.update(
          _db.assistants,
        )..where((t) => t.id.equals(row.id))).write(
          AssistantsCompanion(mcpServerIdsJson: Value(jsonEncode(ids))),
        );
      }
    });
  });

  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on Failure {
      rethrow;
    } on Object catch (error) {
      throw StorageFailure('读写 MCP 配置失败', cause: error);
    }
  }
}

@Riverpod(keepAlive: true)
Future<McpServerRepository> mcpServerRepository(Ref ref) async =>
    McpServerRepository(
      await ref.watch(appDatabaseProvider.future),
      ref.watch(secureKeyStorageProvider),
    );

@riverpod
Stream<List<McpServerEntry>> mcpServers(Ref ref) async* {
  final repository = await ref.watch(mcpServerRepositoryProvider.future);
  yield* repository.watch();
}
