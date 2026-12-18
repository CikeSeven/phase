import '../../data/models/provider_gateway.dart';
import '../../data/models/provider_profile.dart';
import '../../data/repositories/provider_profile_repository.dart';
import 'provider_api_keys_sheet.dart';
import 'provider_headers_sheet.dart';
import 'provider_proxy_dialog.dart';

/// 管理服务商编辑页的高级连接草稿与待落盘密文槽位：
/// - 在未保存状态下支持测试连接（草稿优先覆盖已保存密文）；
/// - 持久化时按「先写新槽位 → 保存配置 → 清理旧槽位」顺序执行，避免孤儿密文或断电丢凭证。
class ProviderGatewayDraft {
  ProviderGatewayConfig config = const ProviderGatewayConfig();
  final Map<String, String> pendingApiKeySecrets = {};
  final Set<String> removedApiKeyIds = {};
  final Map<String, String> pendingHeaderSecrets = {};
  final Set<String> removedHeaderRefs = {};
  ProxyCredentials? pendingProxyCredentials;
  final Set<String> removedProxyCredRefs = {};

  void load(ProviderGatewayConfig loaded) {
    config = loaded;
    pendingApiKeySecrets.clear();
    removedApiKeyIds.clear();
    pendingHeaderSecrets.clear();
    removedHeaderRefs.clear();
    pendingProxyCredentials = null;
    removedProxyCredRefs.clear();
  }

  void applyApiKeys(ProviderApiKeysDraftResult result) {
    config = config.copyWith(
      apiKeys: result.apiKeys,
      activeApiKeyId: result.activeApiKeyId,
      clearActiveApiKeyId: result.activeApiKeyId == null,
      apiKeyRotationMode: result.rotationMode,
    );
    pendingApiKeySecrets
      ..clear()
      ..addAll(result.pendingSecrets);
    removedApiKeyIds.addAll(result.removedKeyIds);
    removedApiKeyIds.removeWhere((id) => result.apiKeys.any((k) => k.id == id));
  }

  void applyHeaders(ProviderHeadersDraftResult result) {
    config = config.copyWith(customHeaders: result.headers);
    pendingHeaderSecrets
      ..clear()
      ..addAll(result.pendingSecrets);
    removedHeaderRefs.addAll(result.removedSecretRefs);
    removedHeaderRefs.removeWhere(
      (refId) => result.headers.any((h) => h.secretRef == refId),
    );
  }

  void applyProxy(ProviderProxyDraftResult result) {
    config = config.copyWith(proxy: result.config);
    pendingProxyCredentials = result.pendingCredentials;
    if (result.removedCredentialsRef case final oldRef?
        when oldRef != result.config.credentialsRef) {
      removedProxyCredRefs.add(oldRef);
    }
  }

  void setAnthropicCacheRetention(AnthropicCacheRetention retention) {
    config = config.copyWith(anthropicCacheRetention: retention);
  }

  void setNativeSearch(ProviderNativeSearchConfig nativeSearch) {
    config = config.copyWith(nativeSearch: nativeSearch);
  }

  void setTimeouts(ProviderTimeoutConfig timeouts) {
    config = config.copyWith(timeouts: timeouts);
  }

  /// 组装测试连接所需的运行时凭据（已保存密文 + 当前未保存表单草稿）。
  Future<ProviderRuntimeCredentials> buildTestCredentials({
    required ProviderProfile profile,
    required bool isEditing,
    required String enteredLegacyKey,
    required String? savedLegacyKey,
    required ProviderProfileRepository? cachedRepository,
    required Future<ProviderProfileRepository> Function() loadRepository,
  }) async {
    final gateway = profile.gatewayConfig;
    final needsSavedGatewaySecrets =
        isEditing &&
        (gateway.enabledApiKeys.isNotEmpty ||
            gateway.customHeaders.any(
              (h) => !pendingHeaderSecrets.containsKey(h.secretRef),
            ) ||
            (gateway.proxy.credentialsRef != null &&
                pendingProxyCredentials == null));

    ProviderRuntimeCredentials base = const ProviderRuntimeCredentials();
    if (needsSavedGatewaySecrets) {
      final repo = cachedRepository ?? await loadRepository();
      base = await repo.credentialResolver.resolve(
        profile,
        advanceRotation: false,
      );
    }

    var apiKey = base.apiKey;
    String? apiKeyId = base.apiKeyId;
    if (profile.requiresKey) {
      final enabledPool = gateway.enabledApiKeys;
      if (enabledPool.isEmpty) {
        apiKey = enteredLegacyKey.isEmpty
            ? (savedLegacyKey ?? '')
            : enteredLegacyKey;
        apiKeyId = null;
      } else {
        final preferredId = gateway.activeApiKeyId ?? enabledPool.first.id;
        final pending = pendingApiKeySecrets[preferredId]?.trim();
        if (pending != null && pending.isNotEmpty) {
          apiKey = pending;
          apiKeyId = preferredId;
        } else if (apiKey.isEmpty) {
          for (final item in enabledPool) {
            final draftSecret = pendingApiKeySecrets[item.id]?.trim();
            if (draftSecret != null && draftSecret.isNotEmpty) {
              apiKey = draftSecret;
              apiKeyId = item.id;
              break;
            }
          }
        }
      }
    } else {
      apiKey = '';
      apiKeyId = null;
    }

    final mergedHeaders = Map<String, String>.of(base.customHeaders);
    for (final header in gateway.customHeaders) {
      final pending = pendingHeaderSecrets[header.secretRef];
      if (pending != null) {
        mergedHeaders.removeWhere(
          (k, _) => k.toLowerCase() == header.name.toLowerCase(),
        );
        mergedHeaders[header.name] = pending;
      }
    }

    final proxyConfig = gateway.proxy;
    final resolvedProxy = proxyConfig.isCustomProxy && proxyConfig.isValid
        ? ResolvedProxyConfig(
            mode: proxyConfig.mode,
            host: proxyConfig.host!.trim(),
            port: proxyConfig.port,
            credentials: pendingProxyCredentials ?? base.proxy.credentials,
          )
        : ResolvedProxyConfig(mode: proxyConfig.mode);

    return ProviderRuntimeCredentials(
      apiKey: apiKey,
      apiKeyId: apiKeyId,
      customHeaders: mergedHeaders,
      proxy: resolvedProxy,
    );
  }

  /// 持久化服务商配置与所有关联加密槽位，返回更新后的已保存旧版单 Key。
  Future<String?> saveProfileAndSecrets({
    required ProviderProfileRepository repository,
    required ProviderProfile profile,
    required String legacyApiKey,
    required String? savedLegacyKey,
  }) async {
    final keyEntriesToWrite = Map<String, String>.of(pendingApiKeySecrets);
    final headersToWrite = Map<String, String>.of(pendingHeaderSecrets);
    final proxyCredRef = profile.gatewayConfig.proxy.credentialsRef;
    final proxyCredsToWrite = proxyCredRef != null
        ? pendingProxyCredentials
        : null;

    for (final entry in keyEntriesToWrite.entries) {
      if (profile.gatewayConfig.apiKeys.any((k) => k.id == entry.key)) {
        await repository.writeApiKeyEntry(profile.id, entry.key, entry.value);
      }
    }
    for (final entry in headersToWrite.entries) {
      if (profile.gatewayConfig.customHeaders.any(
        (h) => h.secretRef == entry.key,
      )) {
        await repository.writeHeaderSecret(entry.key, entry.value);
      }
    }
    if (proxyCredRef != null && proxyCredsToWrite != null) {
      await repository.writeProxyCredentials(proxyCredRef, proxyCredsToWrite);
    }

    await repository.saveProfile(profile);
    var nextSavedLegacyKey = savedLegacyKey;
    if (profile.requiresKey &&
        legacyApiKey.isNotEmpty &&
        legacyApiKey != savedLegacyKey) {
      await repository.writeApiKey(profile.id, legacyApiKey);
      nextSavedLegacyKey = legacyApiKey;
    }

    for (final entry in keyEntriesToWrite.entries) {
      if (pendingApiKeySecrets[entry.key] == entry.value) {
        pendingApiKeySecrets.remove(entry.key);
      }
    }
    for (final entry in headersToWrite.entries) {
      if (pendingHeaderSecrets[entry.key] == entry.value) {
        pendingHeaderSecrets.remove(entry.key);
      }
    }
    if (proxyCredsToWrite != null &&
        identical(pendingProxyCredentials, proxyCredsToWrite)) {
      pendingProxyCredentials = null;
    }

    final activeKeyIds = {for (final k in config.apiKeys) k.id};
    final keysToDelete = removedApiKeyIds
        .where((id) => !activeKeyIds.contains(id))
        .toList();
    for (final keyId in keysToDelete) {
      await repository.deleteApiKeyEntry(profile.id, keyId);
      removedApiKeyIds.remove(keyId);
    }

    final activeHeaderRefs = {
      for (final h in config.customHeaders) h.secretRef,
    };
    final headersToDelete = removedHeaderRefs
        .where((refId) => !activeHeaderRefs.contains(refId))
        .toList();
    for (final refId in headersToDelete) {
      await repository.deleteHeaderSecret(refId);
      removedHeaderRefs.remove(refId);
    }

    final activeProxyRef = config.proxy.credentialsRef;
    final proxyRefsToDelete = removedProxyCredRefs
        .where((refId) => refId != activeProxyRef)
        .toList();
    for (final refId in proxyRefsToDelete) {
      await repository.deleteProxyCredentials(refId);
      removedProxyCredRefs.remove(refId);
    }

    return nextSavedLegacyKey;
  }
}
