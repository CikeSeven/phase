import 'dart:convert';

export 'gateway_validation.dart';
export 'native_search_config.dart';
export 'provider_timeout_config.dart';
import 'native_search_config.dart';
import 'provider_timeout_config.dart';

/// Anthropic Messages 显式 Prompt Caching 保留策略。
enum AnthropicCacheRetention {
  /// 默认 5 分钟短期缓存（`{"type": "ephemeral"}`）。
  short,

  /// 1 小时扩展缓存（`{"type": "ephemeral", "ttl": "1h"}`）。
  long,

  /// 关闭显式缓存，不下发 `cache_control`（兼容不支持该字段的网关）。
  none;

  static AnthropicCacheRetention fromName(String? name) {
    return AnthropicCacheRetention.values.asNameMap()[name] ??
        AnthropicCacheRetention.short;
  }
}

/// 仅控制 Phase 自动注入的路由信息，不更改服务端缓存时长。
enum PromptCacheRouting {
  auto,
  bodyKey,
  sessionHeader,
  opencodeSessionHeader,
  omit,
}

/// 多 API Key 模式下的选钥策略。
enum ApiKeyRotationMode {
  /// 显式选中一把主 Key；重试遇到鉴权/限流/配额错误时仍可按需故障切换。
  manual,

  /// 每次请求按启用列表顺序轮询切换。
  roundRobin;

  static ApiKeyRotationMode fromName(String? name) {
    return ApiKeyRotationMode.values.asNameMap()[name] ??
        ApiKeyRotationMode.manual;
  }
}

/// 服务商连接的代理模式。
enum ProxyMode {
  /// 跟随系统网络配置（默认，与既有直连/系统代理行为一致）。
  system,

  /// 强制直连，绕过系统代理。
  direct,

  /// HTTP / HTTPS 代理。
  http,

  /// SOCKS5 代理（含远端域名解析）。
  socks5;

  static ProxyMode fromName(String? name) {
    return ProxyMode.values.asNameMap()[name] ?? ProxyMode.system;
  }
}

/// 代理认证凭据（仅驻留内存与 SecureKeyStorage，绝不进普通模型或日志）。
class ProxyCredentials {
  const ProxyCredentials({required this.username, required this.password});

  final String username;
  final String password;

  bool get isEmpty => username.isEmpty && password.isEmpty;

  Map<String, dynamic> toJson() => {'u': username, 'p': password};

  static ProxyCredentials? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final u = raw['u'];
    final p = raw['p'];
    if (u is! String || p is! String) return null;
    if (u.isEmpty && p.isEmpty) return null;
    return ProxyCredentials(username: u, password: p);
  }
}

/// 从用户粘贴的完整代理地址解析出的字段（含可选凭据）。
class ParsedProxyUrl {
  const ParsedProxyUrl({
    required this.mode,
    required this.host,
    required this.port,
    this.username,
    this.password,
  });

  final ProxyMode mode;
  final String host;
  final int port;
  final String? username;
  final String? password;
}

/// 服务商级非敏感代理配置；用户名与密码仅持 [credentialsRef]。
class ProviderProxyConfig {
  const ProviderProxyConfig({
    this.mode = ProxyMode.system,
    this.host,
    this.port,
    this.credentialsRef,
  });

  final ProxyMode mode;
  final String? host;
  final int? port;

  /// SecureKeyStorage 中的代理认证槽位引用；null 表示无认证。
  final String? credentialsRef;

  bool get isCustomProxy => mode == ProxyMode.http || mode == ProxyMode.socks5;
  bool get isDefault =>
      mode == ProxyMode.system &&
      (host == null || host!.isEmpty) &&
      port == null &&
      credentialsRef == null;

  bool get isValid {
    if (!isCustomProxy) return true;
    final trimmedHost = host?.trim() ?? '';
    return trimmedHost.isNotEmpty &&
        !trimmedHost.contains(RegExp(r'\s')) &&
        port != null &&
        port! >= 1 &&
        port! <= 65535;
  }

  String summaryLabel() {
    return switch (mode) {
      ProxyMode.system => '跟随系统',
      ProxyMode.direct => '直连',
      ProxyMode.http => _endpointLabel('HTTP'),
      ProxyMode.socks5 => _endpointLabel('SOCKS5'),
    };
  }

  String _endpointLabel(String scheme) {
    if (!isValid) return '$scheme · 未完成配置';
    final endpoint = '$scheme · ${host!.trim()}:$port';
    return credentialsRef != null ? '$endpoint · 已设认证' : endpoint;
  }

  ProviderProxyConfig copyWith({
    ProxyMode? mode,
    String? host,
    bool clearHost = false,
    int? port,
    bool clearPort = false,
    String? credentialsRef,
    bool clearCredentialsRef = false,
  }) => ProviderProxyConfig(
    mode: mode ?? this.mode,
    host: clearHost ? null : host ?? this.host,
    port: clearPort ? null : port ?? this.port,
    credentialsRef: clearCredentialsRef
        ? null
        : credentialsRef ?? this.credentialsRef,
  );

  Map<String, dynamic> toJson() => {
    'mode': mode.name,
    if (host != null && host!.trim().isNotEmpty) 'host': host!.trim(),
    if (port != null) 'port': port,
    if (credentialsRef != null) 'credentialsRef': credentialsRef,
  };

  factory ProviderProxyConfig.fromJson(Map<String, dynamic> json) {
    final portRaw = json['port'];
    return ProviderProxyConfig(
      mode: ProxyMode.fromName(json['mode'] as String?),
      host: json['host'] is String ? (json['host'] as String).trim() : null,
      port: portRaw is int && portRaw >= 1 && portRaw <= 65535 ? portRaw : null,
      credentialsRef:
          json['credentialsRef'] is String &&
              (json['credentialsRef'] as String).isNotEmpty
          ? json['credentialsRef'] as String
          : null,
    );
  }

  /// 解析用户粘贴的代理 URL（支持 `http://` / `https://` / `socks5://` / `socks5h://` / `socks://`）。
  static ParsedProxyUrl? parseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) return null;
    final scheme = uri.scheme.toLowerCase();
    final ProxyMode mode;
    final int defaultPort;
    if (scheme == 'http' || scheme == 'https') {
      mode = ProxyMode.http;
      defaultPort = scheme == 'https' ? 443 : 8080;
    } else if (scheme == 'socks5' || scheme == 'socks5h' || scheme == 'socks') {
      mode = ProxyMode.socks5;
      defaultPort = 1080;
    } else {
      return null;
    }
    final port = uri.hasPort ? uri.port : defaultPort;
    if (port < 1 || port > 65535) return null;
    String? username;
    String? password;
    if (uri.userInfo.isNotEmpty) {
      final sep = uri.userInfo.indexOf(':');
      if (sep >= 0) {
        username = Uri.decodeComponent(uri.userInfo.substring(0, sep));
        password = Uri.decodeComponent(uri.userInfo.substring(sep + 1));
      } else {
        username = Uri.decodeComponent(uri.userInfo);
        password = '';
      }
    }
    return ParsedProxyUrl(
      mode: mode,
      host: uri.host,
      port: port,
      username: username,
      password: password,
    );
  }
}

/// 密钥池中的单条非敏感元数据；真实密钥仅存在 SecureKeyStorage。
class ProviderApiKeyMeta {
  const ProviderApiKeyMeta({
    required this.id,
    this.label = '',
    this.enabled = true,
    this.hint,
  });

  final String id;
  final String label;
  final bool enabled;

  /// 极短脱敏尾部提示（如 `…9a2f`），绝不保存完整或前半段密钥。
  final String? hint;

  /// 生成仅暴露末 4 位的脱敏提示；短密钥一律全掩码。
  static String maskHint(String rawKey) {
    final trimmed = rawKey.trim();
    if (trimmed.length < 8) return '••••';
    return '…${trimmed.substring(trimmed.length - 4)}';
  }

  ProviderApiKeyMeta copyWith({String? label, bool? enabled, String? hint}) =>
      ProviderApiKeyMeta(
        id: id,
        label: label ?? this.label,
        enabled: enabled ?? this.enabled,
        hint: hint ?? this.hint,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    if (label.isNotEmpty) 'label': label,
    'enabled': enabled,
    if (hint != null && hint!.isNotEmpty) 'hint': hint,
  };

  factory ProviderApiKeyMeta.fromJson(Map<String, dynamic> json) =>
      ProviderApiKeyMeta(
        id: json['id'] as String,
        label: json['label'] is String ? json['label'] as String : '',
        enabled: json['enabled'] as bool? ?? true,
        hint: json['hint'] is String ? json['hint'] as String : null,
      );
}

/// 单条自定义加密请求头元数据；头值密文仅存在 SecureKeyStorage。
class ProviderHeaderMeta {
  const ProviderHeaderMeta({
    required this.id,
    required this.name,
    required this.secretRef,
  });

  final String id;
  final String name;
  final String secretRef;

  ProviderHeaderMeta copyWith({String? name, String? secretRef}) =>
      ProviderHeaderMeta(
        id: id,
        name: name ?? this.name,
        secretRef: secretRef ?? this.secretRef,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'secretRef': secretRef,
  };

  factory ProviderHeaderMeta.fromJson(Map<String, dynamic> json) =>
      ProviderHeaderMeta(
        id: json['id'] as String,
        name: json['name'] as String,
        secretRef: json['secretRef'] as String,
      );
}

/// 服务商级网关增强配置（全部为非敏感元数据与安全存储引用）。
class ProviderGatewayConfig {
  const ProviderGatewayConfig({
    this.promptCacheRouting = PromptCacheRouting.auto,
    this.anthropicCacheRetention = AnthropicCacheRetention.short,
    this.proxy = const ProviderProxyConfig(),
    this.customHeaders = const [],
    this.apiKeys = const [],
    this.activeApiKeyId,
    this.apiKeyRotationMode = ApiKeyRotationMode.manual,
    this.nativeSearch = const ProviderNativeSearchConfig(),
    this.timeouts = const ProviderTimeoutConfig(),
  });

  final PromptCacheRouting promptCacheRouting;
  final AnthropicCacheRetention anthropicCacheRetention;
  final ProviderProxyConfig proxy;
  final List<ProviderHeaderMeta> customHeaders;
  final List<ProviderApiKeyMeta> apiKeys;
  final String? activeApiKeyId;
  final ApiKeyRotationMode apiKeyRotationMode;
  final ProviderNativeSearchConfig nativeSearch;
  final ProviderTimeoutConfig timeouts;

  bool get isDefault =>
      promptCacheRouting == PromptCacheRouting.auto &&
      anthropicCacheRetention == AnthropicCacheRetention.short &&
      proxy.isDefault &&
      customHeaders.isEmpty &&
      apiKeys.isEmpty &&
      activeApiKeyId == null &&
      apiKeyRotationMode == ApiKeyRotationMode.manual &&
      nativeSearch.isDefault &&
      timeouts.isDefault;

  List<ProviderApiKeyMeta> get enabledApiKeys => [
    for (final key in apiKeys)
      if (key.enabled) key,
  ];

  ProviderGatewayConfig copyWith({
    PromptCacheRouting? promptCacheRouting,
    AnthropicCacheRetention? anthropicCacheRetention,
    ProviderProxyConfig? proxy,
    List<ProviderHeaderMeta>? customHeaders,
    List<ProviderApiKeyMeta>? apiKeys,
    String? activeApiKeyId,
    bool clearActiveApiKeyId = false,
    ApiKeyRotationMode? apiKeyRotationMode,
    ProviderNativeSearchConfig? nativeSearch,
    ProviderTimeoutConfig? timeouts,
  }) => ProviderGatewayConfig(
    promptCacheRouting: promptCacheRouting ?? this.promptCacheRouting,
    anthropicCacheRetention:
        anthropicCacheRetention ?? this.anthropicCacheRetention,
    proxy: proxy ?? this.proxy,
    customHeaders: customHeaders ?? this.customHeaders,
    apiKeys: apiKeys ?? this.apiKeys,
    activeApiKeyId: clearActiveApiKeyId
        ? null
        : activeApiKeyId ?? this.activeApiKeyId,
    apiKeyRotationMode: apiKeyRotationMode ?? this.apiKeyRotationMode,
    nativeSearch: nativeSearch ?? this.nativeSearch,
    timeouts: timeouts ?? this.timeouts,
  );

  Map<String, dynamic> toJson() => {
    if (promptCacheRouting != PromptCacheRouting.auto)
      'promptCacheRouting': promptCacheRouting.name,
    'anthropicCacheRetention': anthropicCacheRetention.name,
    if (!proxy.isDefault) 'proxy': proxy.toJson(),
    if (customHeaders.isNotEmpty)
      'customHeaders': [for (final h in customHeaders) h.toJson()],
    if (apiKeys.isNotEmpty) 'apiKeys': [for (final k in apiKeys) k.toJson()],
    if (activeApiKeyId != null) 'activeApiKeyId': activeApiKeyId,
    if (apiKeyRotationMode != ApiKeyRotationMode.manual)
      'apiKeyRotationMode': apiKeyRotationMode.name,
    if (!nativeSearch.isDefault) 'nativeSearch': nativeSearch.toJson(),
    if (!timeouts.isDefault) 'timeouts': timeouts.toJson(),
  };

  factory ProviderGatewayConfig.fromJson(Map<String, dynamic> json) {
    final rawProxy = json['proxy'];
    final rawHeaders = json['customHeaders'];
    final rawKeys = json['apiKeys'];
    final rawNativeSearch = json['nativeSearch'];
    final rawTimeouts = json['timeouts'];
    return ProviderGatewayConfig(
      promptCacheRouting:
          PromptCacheRouting.values.asNameMap()[json['promptCacheRouting']] ??
          PromptCacheRouting.auto,
      anthropicCacheRetention: AnthropicCacheRetention.fromName(
        json['anthropicCacheRetention'] as String?,
      ),
      proxy: rawProxy is Map<String, dynamic>
          ? ProviderProxyConfig.fromJson(rawProxy)
          : const ProviderProxyConfig(),
      customHeaders: rawHeaders is List
          ? [
              for (final item in rawHeaders)
                if (item is Map<String, dynamic> &&
                    item['id'] is String &&
                    item['name'] is String &&
                    item['secretRef'] is String)
                  ProviderHeaderMeta.fromJson(item),
            ]
          : const [],
      apiKeys: rawKeys is List
          ? [
              for (final item in rawKeys)
                if (item is Map<String, dynamic> && item['id'] is String)
                  ProviderApiKeyMeta.fromJson(item),
            ]
          : const [],
      activeApiKeyId: json['activeApiKeyId'] is String
          ? json['activeApiKeyId'] as String
          : null,
      apiKeyRotationMode: ApiKeyRotationMode.fromName(
        json['apiKeyRotationMode'] as String?,
      ),
      nativeSearch: rawNativeSearch is Map<String, dynamic>
          ? ProviderNativeSearchConfig.fromJson(rawNativeSearch)
          : const ProviderNativeSearchConfig(),
      timeouts: rawTimeouts is Map<String, dynamic>
          ? ProviderTimeoutConfig.fromJson(rawTimeouts)
          : const ProviderTimeoutConfig(),
    );
  }

  static ProviderGatewayConfig decode(String? rawJson) {
    if (rawJson == null || rawJson.isEmpty) {
      return const ProviderGatewayConfig();
    }
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is Map<String, dynamic>) {
        return ProviderGatewayConfig.fromJson(decoded);
      }
    } on FormatException {
      // 损坏的扩展字段回退默认值，不阻断服务商读取。
    }
    return const ProviderGatewayConfig();
  }

  String? encodeOrNull() => isDefault ? null : jsonEncode(toJson());
}

/// 仅驻留内存的运行期代理连接参数（含解密后的代理凭据）。
class ResolvedProxyConfig {
  const ResolvedProxyConfig({
    this.mode = ProxyMode.system,
    this.host,
    this.port,
    this.credentials,
  });

  const ResolvedProxyConfig.system() : this();

  final ProxyMode mode;
  final String? host;
  final int? port;
  final ProxyCredentials? credentials;

  bool get isCustomProxy =>
      (mode == ProxyMode.http || mode == ProxyMode.socks5) &&
      (host?.trim().isNotEmpty ?? false) &&
      port != null &&
      port! >= 1 &&
      port! <= 65535;
}

/// 仅驻留内存的单次请求运行期凭据包（不进持久化与日志）。
class ProviderRuntimeCredentials {
  const ProviderRuntimeCredentials({
    this.apiKey = '',
    this.apiKeyId,
    this.customHeaders = const {},
    this.proxy = const ResolvedProxyConfig.system(),
  });

  final String apiKey;
  final String? apiKeyId;
  final Map<String, String> customHeaders;
  final ResolvedProxyConfig proxy;

  /// 用于错误消息脱敏的全部敏感值集合。
  List<String> get redactionSecrets => [
    if (apiKey.trim().isNotEmpty) apiKey,
    for (final value in customHeaders.values)
      if (value.trim().length >= 4) value,
    if ((proxy.credentials?.password.trim().length ?? 0) >= 4)
      proxy.credentials!.password,
  ];
}
