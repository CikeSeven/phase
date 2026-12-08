import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../core/utils/id.dart';
import '../../core/utils/logger.dart';
import '../datasources/local/app_database.dart';
import '../datasources/local/secure_key_storage.dart';
import '../models/api_protocol.dart';
import '../models/openai_compat.dart';
import '../models/profile_model.dart';
import '../models/provider_gateway.dart';
import '../models/provider_profile.dart';
import 'provider_credential_resolver.dart';
import 'row_mappers.dart';

part 'provider_profile_repository.g.dart';

/// 服务商与模型配置的读写；API Key 只经 [SecureKeyStorage] 存取。
class ProviderProfileRepository {
  ProviderProfileRepository(this._db, this._keyStorage);

  final AppDatabase _db;
  final SecureKeyStorage _keyStorage;
  late final ProviderCredentialResolver credentialResolver =
      ProviderCredentialResolver(_keyStorage);

  Stream<List<ProviderProfile>> watchProfiles() {
    final profiles = _db.providerProfiles;
    final models = _db.models;
    final query =
        _db.select(profiles).join([
          leftOuterJoin(models, models.profileId.equalsExp(profiles.id)),
        ])..orderBy([
          OrderingTerm.asc(profiles.createdAt),
          OrderingTerm.asc(profiles.rowId),
          OrderingTerm.asc(models.rowId),
        ]);
    return query.watch().map((rows) {
      final profilesById = <String, ProviderProfileRow>{};
      final modelsByProfile = <String, List<ProfileModel>>{};
      for (final row in rows) {
        final profile = row.readTable(profiles);
        profilesById[profile.id] = profile;
        if (row.readTableOrNull(models) case final model?) {
          modelsByProfile
              .putIfAbsent(profile.id, () => [])
              .add(profileModelFromRow(model));
        }
      }
      return [
        for (final row in profilesById.values)
          providerProfileFromRow(row, modelsByProfile[row.id] ?? const []),
      ];
    });
  }

  Future<void> saveModelLimits({
    required String profileId,
    required ProfileModel model,
    required int? contextWindow,
    required int? maxOutputTokens,
  }) => saveModelParameters(
    profileId: profileId,
    model: model,
    contextWindow: contextWindow,
    maxOutputTokens: maxOutputTokens,
    temperature: model.temperature,
    topP: model.topP,
    extraBody: model.extraBody,
  );

  /// 保存单个模型的窗口上限与推理/采样透传参数；手输模型会补建未启用条目。
  Future<void> saveModelParameters({
    required String profileId,
    required ProfileModel model,
    required int? contextWindow,
    required int? maxOutputTokens,
    required double? temperature,
    required double? topP,
    required Map<String, dynamic>? extraBody,
  }) => _guard(
    '保存模型参数失败',
    () => _db.transaction(() async {
      final sanitizedExtra = sanitizeExtraBody(extraBody);
      final updated =
          await (_db.update(_db.models)..where(
                (table) =>
                    table.profileId.equals(profileId) &
                    table.modelId.equals(model.id),
              ))
              .write(
                ModelsCompanion(
                  contextWindow: Value(contextWindow),
                  maxOutputTokens: Value(maxOutputTokens),
                  temperature: Value(temperature),
                  topP: Value(topP),
                  extraBodyJson: Value(
                    sanitizedExtra == null ? null : jsonEncode(sanitizedExtra),
                  ),
                ),
              );
      if (updated != 0) return;
      // 当前手输模型可独立保存参数，保持候选模型列表的启用状态。
      final profile = await (_db.select(
        _db.providerProfiles,
      )..where((table) => table.id.equals(profileId))).getSingleOrNull();
      if (profile == null) throw const OperationFailure('服务商配置已删除');
      await _db
          .into(_db.models)
          .insert(
            modelCompanion(
              profileId,
              model.withSettings(
                enabled: false,
                contextWindow: contextWindow,
                clearContextWindow: contextWindow == null,
                maxOutputTokens: maxOutputTokens,
                clearMaxOutputTokens: maxOutputTokens == null,
                temperature: temperature,
                clearTemperature: temperature == null,
                topP: topP,
                clearTopP: topP == null,
                extraBody: sanitizedExtra,
                clearExtraBody: sanitizedExtra == null,
              ),
            ),
          );
    }),
  );

  Future<List<ProviderProfile>> listProfiles() async {
    return _guard('读取服务商配置失败', () async {
      final rows = await (_db.select(
        _db.providerProfiles,
      )..orderBy([(t) => OrderingTerm.asc(t.createdAt)])).get();
      final modelsByProfile = await _modelsByProfile();
      return [
        for (final row in rows)
          providerProfileFromRow(row, modelsByProfile[row.id] ?? const []),
      ];
    });
  }

  Future<ProviderProfile?> getProfile(String id) {
    return _guard('读取服务商配置失败', () async {
      final row = await (_db.select(
        _db.providerProfiles,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (row == null) return null;
      return providerProfileFromRow(row, await _modelsOf(id));
    });
  }

  /// 保存配置与模型列表；模型行按 profile 重建，能力设置以本次提交为准。
  Future<ProviderProfile> saveProfile(ProviderProfile profile) {
    return _guard('保存服务商配置失败', () async {
      final normalized = profile.copyWith(
        defaultModel: profile.defaultModel?.isEmpty == true
            ? null
            : profile.defaultModel,
      );
      await _db.transaction(() async {
        await _db
            .into(_db.providerProfiles)
            .insertOnConflictUpdate(
              ProviderProfilesCompanion(
                id: Value(normalized.id),
                name: Value(normalized.name),
                protocol: Value(normalized.protocol.name),
                baseUrl: Value(normalized.baseUrl),
                requiresKey: Value(normalized.requiresKey),
                presetId: Value(normalized.presetId),
                defaultModel: Value(normalized.defaultModel),
                compatJson: Value(
                  normalized.compatOverrides == null
                      ? null
                      : _compatJson(normalized.compatOverrides!),
                ),
                gatewayConfigJson: Value(
                  normalized.gatewayConfig.encodeOrNull(),
                ),
                createdAt: Value(normalized.createdAt),
              ),
            );
        await (_db.delete(
          _db.models,
        )..where((t) => t.profileId.equals(normalized.id))).go();
        for (final model in normalized.models) {
          await _db
              .into(_db.models)
              .insert(modelCompanion(normalized.id, model));
        }
      });
      return normalized;
    });
  }

  /// 新建配置（id 由调用方或此处生成）。
  Future<ProviderProfile> createProfile({
    required String name,
    required String baseUrl,
    ApiProtocol protocol = ApiProtocol.openaiCompletions,
    bool requiresKey = true,
    String presetId = 'custom',
    List<ProfileModel> models = const [],
    String? defaultModel,
    OpenAiCompat? compatOverrides,
    ProviderGatewayConfig gatewayConfig = const ProviderGatewayConfig(),
  }) {
    return saveProfile(
      ProviderProfile(
        id: generateId(),
        name: name,
        protocol: protocol,
        baseUrl: baseUrl,
        requiresKey: requiresKey,
        presetId: presetId,
        models: models,
        defaultModel: defaultModel,
        compatOverrides: compatOverrides,
        gatewayConfig: gatewayConfig,
        createdAt: DateTime.now(),
      ),
    );
  }

  /// 删除配置并清除对应 API Key、多 Key 槽位、加密请求头与代理凭据；
  /// 先清理依赖表内引用的密文槽位再删行，确保重试时不会遗留孤儿凭据。
  Future<void> deleteProfile(String id) {
    return _guard('删除服务商配置失败', () async {
      final existing = await getProfile(id);
      if (existing != null) {
        final gateway = existing.gatewayConfig;
        for (final key in gateway.apiKeys) {
          await _keyStorage.deleteProfileKeyEntry(id, key.id);
        }
        for (final header in gateway.customHeaders) {
          await _keyStorage.deleteProviderHeader(header.secretRef);
        }
        if (gateway.proxy.credentialsRef case final ref?) {
          await _keyStorage.deleteProxyCredentials(ref);
        }
      }
      await (_db.delete(
        _db.providerProfiles,
      )..where((t) => t.id.equals(id))).go();
      await _keyStorage.delete(id);
    });
  }

  Future<String?> readApiKey(String profileId) => _keyStorage.read(profileId);

  Future<void> writeApiKey(String profileId, String apiKey) =>
      _keyStorage.write(profileId, apiKey);

  Future<String?> readApiKeyEntry(String profileId, String keyId) =>
      _keyStorage.readProfileKeyEntry(profileId, keyId);

  Future<void> writeApiKeyEntry(
    String profileId,
    String keyId,
    String apiKey,
  ) => _keyStorage.writeProfileKeyEntry(profileId, keyId, apiKey);

  Future<void> deleteApiKeyEntry(String profileId, String keyId) =>
      _keyStorage.deleteProfileKeyEntry(profileId, keyId);

  Future<String?> readHeaderSecret(String secretRef) =>
      _keyStorage.readProviderHeader(secretRef);

  Future<void> writeHeaderSecret(String secretRef, String value) =>
      _keyStorage.writeProviderHeader(secretRef, value);

  Future<void> deleteHeaderSecret(String secretRef) =>
      _keyStorage.deleteProviderHeader(secretRef);

  Future<ProxyCredentials?> readProxyCredentials(String credentialsRef) =>
      _keyStorage.readProxyCredentials(credentialsRef);

  Future<void> writeProxyCredentials(
    String credentialsRef,
    ProxyCredentials credentials,
  ) => _keyStorage.writeProxyCredentials(credentialsRef, credentials);

  Future<void> deleteProxyCredentials(String credentialsRef) =>
      _keyStorage.deleteProxyCredentials(credentialsRef);

  /// 把服务商返回的模型按 id 合并进已有列表：显式能力设置优先，新模型取默认值。
  List<ProfileModel> mergeModels(
    List<ProfileModel> existing,
    List<ProfileModel> fetched,
  ) {
    final byId = {for (final model in existing) model.id: model};
    final merged = <ProfileModel>[];
    for (final model in fetched) {
      final previous = byId.remove(model.id);
      merged.add(
        previous == null
            ? model
            : previous.withSettings(
                // 已有能力设置优先，名称与上限取本次拉取到的信息。
                displayName: model.displayName,
                contextWindow: model.contextWindow ?? previous.contextWindow,
                maxOutputTokens:
                    model.maxOutputTokens ?? previous.maxOutputTokens,
              ),
      );
    }
    // 服务商未返回但用户手动添加的模型保留在原位之后。
    return [...merged, ...byId.values];
  }

  Future<Map<String, List<ProfileModel>>> _modelsByProfile() async {
    final rows = await _db.select(_db.models).get();
    final result = <String, List<ProfileModel>>{};
    for (final row in rows) {
      result.putIfAbsent(row.profileId, () => []).add(profileModelFromRow(row));
    }
    return result;
  }

  Future<List<ProfileModel>> _modelsOf(String profileId) async {
    final rows = await (_db.select(
      _db.models,
    )..where((t) => t.profileId.equals(profileId))).get();
    return rows.map(profileModelFromRow).toList();
  }

  String _compatJson(OpenAiCompat compat) => jsonEncode(compat.toJson());

  Future<T> _guard<T>(String message, Future<T> Function() action) async {
    try {
      return await action();
    } on Failure {
      rethrow;
    } on Exception catch (e, st) {
      AppLogger.error('$message (${e.runtimeType})', null, st);
      throw UnknownFailure(message, cause: e);
    }
  }
}

@Riverpod(keepAlive: true)
Future<ProviderProfileRepository> providerProfileRepository(Ref ref) async {
  final database = await ref.watch(appDatabaseProvider.future);
  return ProviderProfileRepository(
    database,
    ref.watch(secureKeyStorageProvider),
  );
}

/// 服务商配置列表流（界面用）。
@Riverpod(dependencies: [providerProfileRepository])
Stream<List<ProviderProfile>> providerProfiles(Ref ref) async* {
  final repository = await ref.watch(providerProfileRepositoryProvider.future);
  yield* repository.watchProfiles();
}
