import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/error/failure.dart';
import '../../../core/utils/logger.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/repositories/mcp_server_repository.dart';
import '../tools/tool.dart';

/// 解析 HTTP 401 `WWW-Authenticate: Bearer ...` 挑战头中的键值参数。
Map<String, String> parseWwwAuthenticateBearer(String? header) {
  if (header == null || header.trim().isEmpty) return const {};
  final match = RegExp(
    r'\bBearer\s+(.*)$',
    caseSensitive: false,
  ).firstMatch(header.trim());
  if (match == null) return const {};
  final paramsRaw = match.group(1) ?? '';
  final result = <String, String>{};
  final paramPattern = RegExp(
    r'([a-zA-Z0-9_-]+)\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^\s,]+))',
  );
  for (final item in paramPattern.allMatches(paramsRaw)) {
    final key = item.group(1)!.toLowerCase();
    final quoted = item.group(2);
    final unquoted = item.group(3);
    final value = quoted != null
        ? quoted.replaceAll(r'\"', '"').replaceAll(r'\\', r'\')
        : (unquoted ?? '');
    result[key] = value;
  }
  return result;
}

/// RFC 9728 受保护资源元数据。
final class McpProtectedResourceMetadata {
  const McpProtectedResourceMetadata({
    required this.resource,
    required this.authorizationServers,
    this.scopesSupported = const [],
  });

  final String resource;
  final List<String> authorizationServers;
  final List<String> scopesSupported;
}

/// RFC 8414 / OIDC 授权服务器元数据。
final class McpAuthorizationServerMetadata {
  const McpAuthorizationServerMetadata({
    required this.issuer,
    required this.authorizationEndpoint,
    required this.tokenEndpoint,
    this.registrationEndpoint,
    this.scopesSupported = const [],
    this.codeChallengeMethodsSupported = const ['S256'],
  });

  final String issuer;
  final String authorizationEndpoint;
  final String tokenEndpoint;
  final String? registrationEndpoint;
  final List<String> scopesSupported;
  final List<String> codeChallengeMethodsSupported;
}

/// 保存在 `SecureKeyStorage` 中的 OAuth 令牌与客户端凭据集合。
final class McpOAuthTokenBundle {
  const McpOAuthTokenBundle({
    required this.accessToken,
    this.refreshToken,
    this.expiresAt,
    required this.tokenEndpoint,
    required this.clientId,
    this.clientSecret,
    this.resource,
    this.scopes = const [],
  });

  final String accessToken;
  final String? refreshToken;
  final DateTime? expiresAt;
  final String tokenEndpoint;
  final String clientId;
  final String? clientSecret;
  final String? resource;
  final List<String> scopes;

  bool isExpired({Duration skew = const Duration(seconds: 60)}) {
    final expiry = expiresAt;
    if (expiry == null) return false;
    return DateTime.now().toUtc().isAfter(expiry.toUtc().subtract(skew));
  }

  Map<String, dynamic> toJson() => {
    'accessToken': accessToken,
    if (refreshToken != null) 'refreshToken': refreshToken,
    if (expiresAt != null) 'expiresAt': expiresAt!.toUtc().toIso8601String(),
    'tokenEndpoint': tokenEndpoint,
    'clientId': clientId,
    if (clientSecret != null) 'clientSecret': clientSecret,
    if (resource != null) 'resource': resource,
    if (scopes.isNotEmpty) 'scopes': scopes,
  };

  static McpOAuthTokenBundle? tryFromJson(Map<String, dynamic>? json) {
    if (json == null) return null;
    final access = json['accessToken'];
    final tokenEndpoint = json['tokenEndpoint'];
    final clientId = json['clientId'];
    if (access is! String ||
        access.isEmpty ||
        tokenEndpoint is! String ||
        tokenEndpoint.isEmpty ||
        clientId is! String ||
        clientId.isEmpty) {
      return null;
    }
    return McpOAuthTokenBundle(
      accessToken: access,
      refreshToken: json['refreshToken'] as String?,
      expiresAt: json['expiresAt'] is String
          ? DateTime.tryParse(json['expiresAt'] as String)
          : null,
      tokenEndpoint: tokenEndpoint,
      clientId: clientId,
      clientSecret: json['clientSecret'] as String?,
      resource: json['resource'] as String?,
      scopes: List<String>.unmodifiable(
        (json['scopes'] as List? ?? const []).cast<String>(),
      ),
    );
  }
}

/// 生成 PKCE S256 校验对（32 字节随机 verifier + SHA-256 base64url 无填充 challenge）。
({String verifier, String challenge}) generatePkcePair([Random? random]) {
  final rng = random ?? Random.secure();
  final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
  final verifier = base64UrlEncode(bytes).replaceAll('=', '');
  final digest = sha256.convert(ascii.encode(verifier));
  final challenge = base64UrlEncode(digest.bytes).replaceAll('=', '');
  return (verifier: verifier, challenge: challenge);
}

String generateOAuthState([Random? random]) {
  final rng = random ?? Random.secure();
  final bytes = List<int>.generate(24, (_) => rng.nextInt(256));
  return base64UrlEncode(bytes).replaceAll('=', '');
}

bool _isLoopbackHost(String host) {
  final lower = host.toLowerCase();
  return lower == 'localhost' || lower == '127.0.0.1' || lower == '::1';
}

bool _isAllowedAuthUrl(Uri? uri, {bool allowLoopbackHttp = false}) {
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
  if (uri.scheme == 'https') return true;
  if (allowLoopbackHttp && uri.scheme == 'http') {
    return _isLoopbackHost(uri.host);
  }
  return false;
}

/// MCP OAuth 2.1 客户端：支持 RFC 9728 / RFC 8414 / OIDC 元数据发现、
/// RFC 7591 动态客户端注册、PKCE S256、RFC 8707 资源指示器、回环回调监听与自动刷新轮换。
class McpOAuthManager {
  McpOAuthManager({Dio? dio, Future<bool> Function(Uri uri)? launchBrowser})
    : _ownsDio = dio == null,
      _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 20),
            ),
          ),
      _launchBrowser =
          launchBrowser ??
          ((uri) => launchUrl(uri, mode: LaunchMode.externalApplication));

  final bool _ownsDio;
  final Dio _dio;
  final Future<bool> Function(Uri uri) _launchBrowser;
  final Map<String, Future<String>> _refreshing = {};

  void close() {
    if (_ownsDio) {
      _dio.close(force: true);
    }
  }

  /// 解析当前可用 Access Token；过期且含 Refresh Token 时自动刷新并轮换落盘。
  Future<String> resolveValidAccessToken(
    McpServerProfile profile,
    McpServerRepository repository,
  ) async {
    final inflight = _refreshing[profile.id];
    if (inflight != null) return inflight;

    final raw = await repository.readOAuthBundle(profile);
    final bundle = McpOAuthTokenBundle.tryFromJson(raw);
    if (bundle == null) {
      throw const McpFailure('oauthRequired', 'MCP 服务尚未完成 OAuth 授权，请前往服务配置页授权');
    }
    if (!bundle.isExpired()) {
      return bundle.accessToken;
    }
    if (bundle.refreshToken == null || bundle.refreshToken!.isEmpty) {
      throw const McpFailure('oauthRequired', 'MCP OAuth 令牌已过期且无刷新凭据，请重新授权');
    }
    final endpointHost = Uri.tryParse(profile.endpoint)?.host ?? '';
    final allowLoopback = _isLoopbackHost(endpointHost);
    if (!_isAllowedAuthUrl(
      Uri.tryParse(bundle.tokenEndpoint),
      allowLoopbackHttp: allowLoopback,
    )) {
      throw const McpFailure('oauthTokenFailed', 'OAuth 令牌端点地址不安全，请重新授权');
    }
    final refreshFuture = () async {
      final refreshed = await _refreshToken(bundle);
      await repository.saveOAuthBundle(profile.id, refreshed.toJson());
      return refreshed.accessToken;
    }();
    _refreshing[profile.id] = refreshFuture;
    try {
      return await refreshFuture;
    } finally {
      if (identical(_refreshing[profile.id], refreshFuture)) {
        _refreshing.remove(profile.id);
      }
    }
  }

  /// 执行完整交互式 OAuth 2.1 + PKCE 授权码流程并保存加密令牌。
  Future<McpServerProfile> authorize(
    McpServerProfile profile,
    McpServerRepository repository, {
    RunCancellation? cancellation,
    Duration callbackTimeout = const Duration(minutes: 5),
  }) async {
    final cancel = cancellation ?? RunCancellation();
    cancel.throwIfCancelled();
    final endpointUri = Uri.tryParse(profile.endpoint);
    if (endpointUri == null ||
        !endpointUri.hasScheme ||
        endpointUri.host.isEmpty) {
      throw const McpFailure('invalidEndpoint', 'MCP 服务地址无效，无法发起 OAuth 授权');
    }

    // 1. 探测 401 WWW-Authenticate 获取可选 resource_metadata 提示与建议 scope。
    String? hintedMetadataUrl;
    String? hintedScope;
    try {
      final probe = await _dio.get<Object?>(
        profile.endpoint,
        options: Options(
          validateStatus: (_) => true,
          followRedirects: false,
          headers: const {'Accept': 'application/json, text/event-stream'},
        ),
      );
      if (probe.statusCode == 401) {
        final wwwAuth = probe.headers.value('www-authenticate');
        final parsed = parseWwwAuthenticateBearer(wwwAuth);
        hintedMetadataUrl = parsed['resource_metadata'];
        hintedScope = parsed['scope'];
      }
    } on Object {
      // 探测失败不阻塞 well-known 元数据发现。
    }
    cancel.throwIfCancelled();

    final allowLoopback = _isLoopbackHost(endpointUri.host);

    // 2. RFC 9728 受保护资源元数据发现。
    final prm = await discoverProtectedResourceMetadata(
      endpointUri,
      metadataUrl: hintedMetadataUrl,
      allowLoopbackHttp: allowLoopback,
    );
    cancel.throwIfCancelled();

    // 3. RFC 8414 / OIDC 授权服务器元数据发现。
    final issuerUri = prm != null && prm.authorizationServers.isNotEmpty
        ? Uri.parse(prm.authorizationServers.first)
        : Uri(
            scheme: endpointUri.scheme,
            host: endpointUri.host,
            port: endpointUri.hasPort ? endpointUri.port : null,
          );
    final asm = await discoverAuthorizationServerMetadata(
      issuerUri,
      allowLoopbackHttp: allowLoopback,
    );
    cancel.throwIfCancelled();

    // 4. 启动本地回环监听 127.0.0.1:0/mcp/oauth/callback。
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirectUri = 'http://127.0.0.1:${server.port}/mcp/oauth/callback';
    try {
      // 5. 解析或动态注册 Client ID（RFC 7591）。
      String clientId = profile.oauthClientId?.trim() ?? '';
      String? clientSecret;
      if (clientId.isEmpty) {
        if (asm.registrationEndpoint == null) {
          throw const McpFailure(
            'oauthClientRequired',
            '授权服务器不支持动态客户端注册，请在服务配置中手动填写 OAuth Client ID',
          );
        }
        final registered = await _registerDynamicClient(
          asm.registrationEndpoint!,
          redirectUri,
        );
        clientId = registered.clientId;
        clientSecret = registered.clientSecret;
      }
      cancel.throwIfCancelled();

      // 6. 生成 PKCE S256 与 CSRF state，拉起系统浏览器完成授权。
      final pkce = generatePkcePair();
      final state = generateOAuthState();
      final resource =
          prm?.resource ??
          Uri(
            scheme: endpointUri.scheme,
            host: endpointUri.host,
            port: endpointUri.hasPort ? endpointUri.port : null,
            path: endpointUri.path,
          ).toString();
      final scopes = <String>[
        if (profile.oauthScopes.isNotEmpty)
          ...profile.oauthScopes
        else if (hintedScope != null && hintedScope.trim().isNotEmpty)
          ...hintedScope.trim().split(RegExp(r'\s+'))
        else if (prm != null && prm.scopesSupported.isNotEmpty)
          ...prm.scopesSupported.take(8),
      ];

      final authBase = Uri.parse(asm.authorizationEndpoint);
      final authUri = authBase.replace(
        queryParameters: {
          ...authBase.queryParameters,
          'response_type': 'code',
          'client_id': clientId,
          'redirect_uri': redirectUri,
          'code_challenge': pkce.challenge,
          'code_challenge_method': 'S256',
          'state': state,
          'resource': resource,
          if (scopes.isNotEmpty) 'scope': scopes.join(' '),
        },
      );

      final callbackCompleter = Completer<String>();
      final sub = server.listen((request) async {
        if (request.uri.path != '/mcp/oauth/callback') {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }
        final params = request.uri.queryParameters;
        final receivedState = params['state'];
        final error = params['error'];
        final code = params['code'];

        if (error != null && error.isNotEmpty) {
          await _respondHtml(
            request.response,
            ok: false,
            message: '授权未完成（$error），请返回相月重试。',
          );
          if (!callbackCompleter.isCompleted) {
            callbackCompleter.completeError(
              McpFailure('oauthDenied', 'OAuth 授权被拒绝或失败：$error'),
            );
          }
          return;
        }
        if (receivedState != state || code == null || code.isEmpty) {
          await _respondHtml(
            request.response,
            ok: false,
            message: '授权回调校验失败（state 不匹配或缺少 code），请返回相月重试。',
          );
          if (!callbackCompleter.isCompleted) {
            callbackCompleter.completeError(
              const McpFailure('oauthStateMismatch', 'OAuth 回调 state 校验失败'),
            );
          }
          return;
        }
        await _respondHtml(
          request.response,
          ok: true,
          message: '授权成功，可关闭此页面并返回相月。',
        );
        if (!callbackCompleter.isCompleted) {
          callbackCompleter.complete(code);
        }
      });

      try {
        final opened = await _launchBrowser(authUri);
        if (!opened) {
          throw const McpFailure('oauthBrowserFailed', '无法打开系统浏览器完成 OAuth 授权');
        }
        final code = await Future.any<String>([
          callbackCompleter.future.timeout(
            callbackTimeout,
            onTimeout: () =>
                throw const McpFailure('oauthTimeout', '等待 OAuth 授权回调超时'),
          ),
          cancel.whenCancelled.then<String>((_) => throw const ToolCancelled()),
        ]);

        // 7. 使用授权码与 PKCE verifier 换取访问令牌。
        final bundle = await _exchangeAuthorizationCode(
          tokenEndpoint: asm.tokenEndpoint,
          code: code,
          redirectUri: redirectUri,
          clientId: clientId,
          clientSecret: clientSecret,
          codeVerifier: pkce.verifier,
          resource: resource,
          scopes: scopes,
        );
        return await repository.saveOAuthBundle(profile.id, bundle.toJson());
      } finally {
        await sub.cancel();
      }
    } finally {
      await server.close(force: true);
    }
  }

  Future<McpProtectedResourceMetadata?> discoverProtectedResourceMetadata(
    Uri endpointUri, {
    String? metadataUrl,
    bool? allowLoopbackHttp,
  }) async {
    final allowLoopback =
        allowLoopbackHttp ?? _isLoopbackHost(endpointUri.host);
    final origin = Uri(
      scheme: endpointUri.scheme,
      host: endpointUri.host,
      port: endpointUri.hasPort ? endpointUri.port : null,
    );
    final candidates = <Uri>[];
    if (metadataUrl != null && metadataUrl.trim().isNotEmpty) {
      final parsed = Uri.tryParse(metadataUrl.trim());
      if (_isAllowedAuthUrl(parsed, allowLoopbackHttp: allowLoopback)) {
        candidates.add(parsed!);
      }
    }
    final cleanPath = endpointUri.path == '/' ? '' : endpointUri.path;
    if (cleanPath.isNotEmpty) {
      candidates.add(
        origin.replace(path: '/.well-known/oauth-protected-resource$cleanPath'),
      );
    }
    candidates.add(
      origin.replace(path: '/.well-known/oauth-protected-resource'),
    );

    for (final candidate in candidates) {
      try {
        final resp = await _dio.get<Object?>(
          candidate.toString(),
          options: Options(
            validateStatus: (_) => true,
            followRedirects: false,
            headers: const {'Accept': 'application/json'},
          ),
        );
        if (resp.statusCode != 200) continue;
        final data = _asJsonMap(resp.data);
        if (data == null) continue;
        final servers = (data['authorization_servers'] as List? ?? const [])
            .whereType<String>()
            .where(
              (s) => _isAllowedAuthUrl(
                Uri.tryParse(s),
                allowLoopbackHttp: allowLoopback,
              ),
            )
            .toList();
        if (servers.isEmpty) continue;
        return McpProtectedResourceMetadata(
          resource: (data['resource'] as String?) ?? endpointUri.toString(),
          authorizationServers: servers,
          scopesSupported: (data['scopes_supported'] as List? ?? const [])
              .whereType<String>()
              .toList(),
        );
      } on Object {
        continue;
      }
    }
    return null;
  }

  Future<McpAuthorizationServerMetadata> discoverAuthorizationServerMetadata(
    Uri issuerUri, {
    bool? allowLoopbackHttp,
  }) async {
    final allowLoopback = allowLoopbackHttp ?? _isLoopbackHost(issuerUri.host);
    final origin = Uri(
      scheme: issuerUri.scheme,
      host: issuerUri.host,
      port: issuerUri.hasPort ? issuerUri.port : null,
    );
    final rawPath = issuerUri.path.endsWith('/')
        ? issuerUri.path.substring(0, issuerUri.path.length - 1)
        : issuerUri.path;
    final candidates = <Uri>[
      if (rawPath.isNotEmpty)
        origin.replace(path: '/.well-known/oauth-authorization-server$rawPath'),
      if (rawPath.isNotEmpty)
        origin.replace(path: '$rawPath/.well-known/openid-configuration'),
      origin.replace(path: '/.well-known/oauth-authorization-server'),
      origin.replace(path: '/.well-known/openid-configuration'),
    ];

    for (final candidate in candidates) {
      try {
        final resp = await _dio.get<Object?>(
          candidate.toString(),
          options: Options(
            validateStatus: (_) => true,
            followRedirects: false,
            headers: const {'Accept': 'application/json'},
          ),
        );
        if (resp.statusCode != 200) continue;
        final data = _asJsonMap(resp.data);
        if (data == null) continue;
        final authEp = data['authorization_endpoint'] as String?;
        final tokenEp = data['token_endpoint'] as String?;
        if (authEp == null ||
            tokenEp == null ||
            !_isAllowedAuthUrl(
              Uri.tryParse(authEp),
              allowLoopbackHttp: allowLoopback,
            ) ||
            !_isAllowedAuthUrl(
              Uri.tryParse(tokenEp),
              allowLoopbackHttp: allowLoopback,
            )) {
          continue;
        }
        final regEp = data['registration_endpoint'] as String?;
        return McpAuthorizationServerMetadata(
          issuer: (data['issuer'] as String?) ?? issuerUri.toString(),
          authorizationEndpoint: authEp,
          tokenEndpoint: tokenEp,
          registrationEndpoint:
              regEp != null &&
                  _isAllowedAuthUrl(
                    Uri.tryParse(regEp),
                    allowLoopbackHttp: allowLoopback,
                  )
              ? regEp
              : null,
          scopesSupported: (data['scopes_supported'] as List? ?? const [])
              .whereType<String>()
              .toList(),
          codeChallengeMethodsSupported:
              (data['code_challenge_methods_supported'] as List? ??
                      const ['S256'])
                  .whereType<String>()
                  .toList(),
        );
      } on Object {
        continue;
      }
    }
    throw const McpFailure(
      'oauthDiscoveryFailed',
      '无法发现 MCP OAuth 授权服务器元数据（RFC 8414 / OIDC）',
    );
  }

  Future<({String clientId, String? clientSecret})> _registerDynamicClient(
    String registrationEndpoint,
    String redirectUri,
  ) async {
    try {
      final resp = await _dio.post<Object?>(
        registrationEndpoint,
        data: {
          'client_name': 'Phase',
          'redirect_uris': [redirectUri],
          'grant_types': ['authorization_code', 'refresh_token'],
          'response_types': ['code'],
          'token_endpoint_auth_method': 'none',
        },
        options: Options(
          validateStatus: (_) => true,
          followRedirects: false,
          contentType: Headers.jsonContentType,
          headers: const {'Accept': 'application/json'},
        ),
      );
      if (resp.statusCode != 200 && resp.statusCode != 201) {
        throw McpFailure(
          'oauthRegistrationFailed',
          'OAuth 动态客户端注册失败（HTTP ${resp.statusCode}）',
        );
      }
      final data = _asJsonMap(resp.data);
      final clientId = data?['client_id'];
      if (clientId is! String || clientId.isEmpty) {
        throw const McpFailure(
          'oauthRegistrationFailed',
          'OAuth 动态注册未返回有效 client_id',
        );
      }
      return (
        clientId: clientId,
        clientSecret: data?['client_secret'] as String?,
      );
    } on McpFailure {
      rethrow;
    } on Object catch (error) {
      AppLogger.error('MCP OAuth 动态注册失败 (${error.runtimeType})');
      throw const McpFailure('oauthRegistrationFailed', 'OAuth 动态客户端注册请求失败');
    }
  }

  Future<McpOAuthTokenBundle> _exchangeAuthorizationCode({
    required String tokenEndpoint,
    required String code,
    required String redirectUri,
    required String clientId,
    String? clientSecret,
    required String codeVerifier,
    required String resource,
    required List<String> scopes,
  }) async {
    final form = <String, String>{
      'grant_type': 'authorization_code',
      'code': code,
      'redirect_uri': redirectUri,
      'client_id': clientId,
      'code_verifier': codeVerifier,
      'resource': resource,
      if (clientSecret != null && clientSecret.isNotEmpty)
        'client_secret': clientSecret,
    };
    return _postTokenRequest(
      tokenEndpoint: tokenEndpoint,
      form: form,
      clientId: clientId,
      clientSecret: clientSecret,
      resource: resource,
      fallbackScopes: scopes,
    );
  }

  Future<McpOAuthTokenBundle> _refreshToken(McpOAuthTokenBundle current) async {
    final form = <String, String>{
      'grant_type': 'refresh_token',
      'refresh_token': current.refreshToken!,
      'client_id': current.clientId,
      if (current.clientSecret != null && current.clientSecret!.isNotEmpty)
        'client_secret': current.clientSecret!,
      if (current.resource != null && current.resource!.isNotEmpty)
        'resource': current.resource!,
    };
    return _postTokenRequest(
      tokenEndpoint: current.tokenEndpoint,
      form: form,
      clientId: current.clientId,
      clientSecret: current.clientSecret,
      resource: current.resource,
      fallbackRefreshToken: current.refreshToken,
      fallbackScopes: current.scopes,
    );
  }

  Future<McpOAuthTokenBundle> _postTokenRequest({
    required String tokenEndpoint,
    required Map<String, String> form,
    required String clientId,
    String? clientSecret,
    String? resource,
    String? fallbackRefreshToken,
    required List<String> fallbackScopes,
  }) async {
    try {
      final resp = await _dio.post<Object?>(
        tokenEndpoint,
        data: form,
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          validateStatus: (_) => true,
          followRedirects: false,
          headers: const {'Accept': 'application/json'},
        ),
      );
      if (resp.statusCode != 200) {
        throw McpFailure(
          'oauthTokenFailed',
          'OAuth 令牌换取失败（HTTP ${resp.statusCode}），请重新授权',
        );
      }
      final data = _asJsonMap(resp.data);
      final accessToken = data?['access_token'];
      if (accessToken is! String || accessToken.isEmpty) {
        throw const McpFailure('oauthTokenFailed', 'OAuth 令牌响应缺少 access_token');
      }
      final expiresIn = (data?['expires_in'] as num?)?.toInt();
      final expiresAt = expiresIn != null && expiresIn > 0
          ? DateTime.now().toUtc().add(Duration(seconds: expiresIn))
          : null;
      final scopeStr = data?['scope'] as String?;
      final scopes = scopeStr != null && scopeStr.trim().isNotEmpty
          ? scopeStr.trim().split(RegExp(r'\s+'))
          : fallbackScopes;
      return McpOAuthTokenBundle(
        accessToken: accessToken,
        refreshToken:
            (data?['refresh_token'] as String?) ?? fallbackRefreshToken,
        expiresAt: expiresAt,
        tokenEndpoint: tokenEndpoint,
        clientId: clientId,
        clientSecret: clientSecret,
        resource: resource,
        scopes: scopes,
      );
    } on McpFailure {
      rethrow;
    } on Object catch (error) {
      AppLogger.error('MCP OAuth 令牌请求失败 (${error.runtimeType})');
      throw const McpFailure('oauthTokenFailed', 'OAuth 令牌请求失败，请检查网络并重试');
    }
  }

  Map<String, dynamic>? _asJsonMap(Object? raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) return decoded;
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  Future<void> _respondHtml(
    HttpResponse response, {
    required bool ok,
    required String message,
  }) async {
    final safeMsg = const HtmlEscape().convert(message);
    response.statusCode = HttpStatus.ok;
    response.headers.contentType = ContentType.html;
    response.write(
      '''<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>相月 MCP 授权</title>
<style>body{font-family:-apple-system,sans-serif;background:#F6F1E7;color:#1F2328;display:flex;align-items:center;justify-content:center;min-height:100vh;margin:0;padding:24px;box-sizing:border-box}
.card{background:#FFFCF6;border:1px solid #E3DACB;border-radius:14px;padding:24px;max-width:420px;width:100%;text-align:center}
h1{font-size:18px;margin:0 0 8px;color:${ok ? '#2F5A2E' : '#9C4F1E'}}p{font-size:14px;line-height:1.6;color:#5E5A52;margin:0}</style>
</head><body><div class="card"><h1>${ok ? '授权已完成' : '授权未完成'}</h1><p>$safeMsg</p></div></body></html>''',
    );
    await response.close();
  }
}
