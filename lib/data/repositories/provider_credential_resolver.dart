import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../datasources/local/secure_key_storage.dart';
import '../models/provider_gateway.dart';
import '../models/provider_profile.dart';

part 'provider_credential_resolver.g.dart';

/// 统一解析服务商的运行期凭据（单/多 API Key 选钥与轮询、自定义加密请求头、加密代理凭据）。
///
/// 轮询游标仅存于内存并在同步块内推进，避免并发请求拿到同一把 Key，
/// 也避免每次发请求都写数据库触发无关 UI 刷新。
class ProviderCredentialResolver {
  ProviderCredentialResolver(this._keys);

  final SecureKeyStorage _keys;
  final Map<String, int> _roundRobinCursor = {};

  /// 解析当前请求应使用的完整运行期凭据。
  ///
  /// - `profile.requiresKey == false` 时不读取任何 API Key 槽位；
  /// - 密钥池为空时完全兼容旧单 Key 路径 `read(profile.id)`；
  /// - 传入 [excludeApiKeyIds] 用于故障切换时跳过刚失败的密钥槽位。
  Future<ProviderRuntimeCredentials> resolve(
    ProviderProfile profile, {
    Set<String> excludeApiKeyIds = const {},
    bool advanceRotation = true,
  }) async {
    final gateway = profile.gatewayConfig;
    final (:apiKey, :apiKeyId) = profile.requiresKey
        ? await _resolveApiKey(
            profile,
            excludeApiKeyIds: excludeApiKeyIds,
            advanceRotation: advanceRotation,
          )
        : (apiKey: '', apiKeyId: null);

    final customHeaders = await _resolveHeaders(gateway.customHeaders);
    final proxy = await _resolveProxy(gateway.proxy);

    return ProviderRuntimeCredentials(
      apiKey: apiKey,
      apiKeyId: apiKeyId,
      customHeaders: customHeaders,
      proxy: proxy,
    );
  }

  /// 是否还有未在 [excludeApiKeyIds] 中出现过的启用密钥。
  bool hasFallbackKey(ProviderProfile profile, Set<String> excludeApiKeyIds) {
    if (!profile.requiresKey) return false;
    final enabled = profile.gatewayConfig.enabledApiKeys;
    if (enabled.length <= 1) return false;
    return enabled.any((key) => !excludeApiKeyIds.contains(key.id));
  }

  Future<({String apiKey, String? apiKeyId})> _resolveApiKey(
    ProviderProfile profile, {
    required Set<String> excludeApiKeyIds,
    required bool advanceRotation,
  }) async {
    final gateway = profile.gatewayConfig;
    final enabled = gateway.enabledApiKeys;
    if (enabled.isEmpty) {
      final legacy = await _keys.read(profile.id) ?? '';
      return (apiKey: legacy, apiKeyId: null);
    }

    final ordered = _orderedCandidates(
      profile.id,
      enabled,
      mode: gateway.apiKeyRotationMode,
      activeKeyId: gateway.activeApiKeyId,
      excludeApiKeyIds: excludeApiKeyIds,
      advanceRotation: advanceRotation,
    );

    for (final candidate in ordered) {
      final secret = (await _keys.readProfileKeyEntry(
        profile.id,
        candidate.id,
      ))?.trim();
      if (secret != null && secret.isNotEmpty) {
        return (apiKey: secret, apiKeyId: candidate.id);
      }
    }

    // 密钥池均为空时兜底回退旧单 Key（未排除的情况下）。
    if (excludeApiKeyIds.isEmpty) {
      final legacy = (await _keys.read(profile.id))?.trim() ?? '';
      return (apiKey: legacy, apiKeyId: null);
    }
    return (apiKey: '', apiKeyId: null);
  }

  List<ProviderApiKeyMeta> _orderedCandidates(
    String profileId,
    List<ProviderApiKeyMeta> enabled, {
    required ApiKeyRotationMode mode,
    required String? activeKeyId,
    required Set<String> excludeApiKeyIds,
    required bool advanceRotation,
  }) {
    if (enabled.isEmpty) return const [];

    if (mode == ApiKeyRotationMode.roundRobin) {
      final start = (_roundRobinCursor[profileId] ?? 0) % enabled.length;
      final rotated = <ProviderApiKeyMeta>[];
      int? chosenIndex;
      for (var offset = 0; offset < enabled.length; offset++) {
        final idx = (start + offset) % enabled.length;
        final item = enabled[idx];
        if (excludeApiKeyIds.contains(item.id)) continue;
        chosenIndex ??= idx;
        rotated.add(item);
      }
      if (advanceRotation && chosenIndex != null) {
        _roundRobinCursor[profileId] = (chosenIndex + 1) % enabled.length;
      }
      return rotated;
    }

    // 手动模式：激活 Key 排第一，其余启用 Key 按顺序作为故障切换备选。
    final ordered = <ProviderApiKeyMeta>[];
    if (activeKeyId != null) {
      for (final item in enabled) {
        if (item.id == activeKeyId && !excludeApiKeyIds.contains(item.id)) {
          ordered.add(item);
          break;
        }
      }
    }
    for (final item in enabled) {
      if (excludeApiKeyIds.contains(item.id)) continue;
      if (ordered.any((e) => e.id == item.id)) continue;
      ordered.add(item);
    }
    return ordered;
  }

  Future<Map<String, String>> _resolveHeaders(
    List<ProviderHeaderMeta> headers,
  ) async {
    if (headers.isEmpty) return const {};
    final resolved = <String, String>{};
    final lowerToCanonical = <String, String>{};
    for (final meta in headers) {
      final value = await _keys.readProviderHeader(meta.secretRef);
      if (value == null) continue;
      final lower = meta.name.toLowerCase();
      final previous = lowerToCanonical[lower];
      if (previous != null) resolved.remove(previous);
      lowerToCanonical[lower] = meta.name;
      resolved[meta.name] = value;
    }
    return Map.unmodifiable(resolved);
  }

  Future<ResolvedProxyConfig> _resolveProxy(ProviderProxyConfig config) async {
    if (!config.isCustomProxy || !config.isValid) {
      return ResolvedProxyConfig(mode: config.mode);
    }
    final credentials = config.credentialsRef == null
        ? null
        : await _keys.readProxyCredentials(config.credentialsRef!);
    return ResolvedProxyConfig(
      mode: config.mode,
      host: config.host!.trim(),
      port: config.port,
      credentials: credentials,
    );
  }
}

@Riverpod(keepAlive: true)
ProviderCredentialResolver providerCredentialResolver(Ref ref) {
  return ProviderCredentialResolver(ref.watch(secureKeyStorageProvider));
}
