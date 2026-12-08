import 'dart:io';

import 'package:dio/io.dart';

import '../../models/provider_gateway.dart';
import 'socks5_connector.dart';

/// 判断 HTTP 代理凭据是否可安全内联到 Dart `HttpClient.findProxy` 的
/// `PROXY user:pass@host:port` 格式。
///
/// Dart SDK 的 `_ProxyConfiguration` 按 `;` 切分策略、按首个 `:` 拆分用户名密码并
/// 对两边 `trim()`；同时 SDK 的 `addProxyCredentials` 存在 Basic 凭据 `used` 标记
/// 未置位导致 407 死循环重试的缺陷，因此常规凭据统一走 `findProxy` 内联，含特殊字符
/// 时走显式 `CONNECT` 隧道与明文头兜底。
bool canEmbedHttpProxyCredentials(ProxyCredentials creds) {
  final user = creds.username;
  final pass = creds.password;
  if (user.isEmpty || pass.isEmpty) return false;
  if (user.contains(':') || user.contains(';') || pass.contains(';')) {
    return false;
  }
  if (user.contains('\r') ||
      user.contains('\n') ||
      pass.contains('\r') ||
      pass.contains('\n')) {
    return false;
  }
  if (user.trim() != user || pass.trim() != pass) return false;
  return true;
}

/// 构造带代理配置的 [IOHttpClientAdapter]，用于 LLM 与媒体请求客户端。
///
/// 支持系统默认、强制直连、HTTP/HTTPS 代理（含 Basic 认证）及
/// 纯 Dart RFC 1928/1929 SOCKS5 代理（含远端域名解析与 HTTPS TLS 升级）。
IOHttpClientAdapter createProxyHttpAdapter({
  ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
  Duration connectionTimeout = const Duration(seconds: 30),
  Duration idleTimeout = const Duration(seconds: 10),
  SecurityContext? securityContext,
}) {
  return IOHttpClientAdapter(
    createHttpClient: () {
      final client = HttpClient(context: securityContext)
        ..connectionTimeout = connectionTimeout
        // 较短空闲回收，减少切后台或系统短暂断网后复用半开僵尸连接的概率。
        ..idleTimeout = idleTimeout;
      return configureHttpClientProxy(
        client,
        proxy,
        connectionTimeout: connectionTimeout,
        securityContext: securityContext,
      );
    },
  );
}

/// 将 [ResolvedProxyConfig] 应用到既有 [HttpClient]。
HttpClient configureHttpClientProxy(
  HttpClient client,
  ResolvedProxyConfig proxy, {
  Duration connectionTimeout = const Duration(seconds: 30),
  SecurityContext? securityContext,
}) {
  switch (proxy.mode) {
    case ProxyMode.system:
      return client;
    case ProxyMode.direct:
      client.findProxy = (_) => 'DIRECT';
      return client;
    case ProxyMode.http:
      if (!proxy.isCustomProxy) return client;
      final formattedHost = formatAuthorityHost(proxy.host!);
      final port = proxy.port!;
      final creds = proxy.credentials;
      if (creds == null || creds.isEmpty) {
        client.findProxy = (_) => 'PROXY $formattedHost:$port';
        return client;
      }
      if (canEmbedHttpProxyCredentials(creds)) {
        client.findProxy = (_) =>
            'PROXY ${creds.username}:${creds.password}@$formattedHost:$port';
        return client;
      }
      // 特殊字符（如 `;` 或空密码）避免调用存在 407 死循环的 addProxyCredentials：
      // HTTPS 走显式 CONNECT 隧道，明文 HTTP 由 Dio 拦截器附加 Proxy-Authorization。
      final bareHost = stripHostBrackets(proxy.host!.trim());
      client.findProxy = (uri) => uri.scheme.toLowerCase() == 'https'
          ? 'DIRECT'
          : 'PROXY $formattedHost:$port';
      client.connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) {
        if (uri.scheme.toLowerCase() == 'https') {
          return connectViaHttpTunnel(
            uri,
            proxy,
            timeout: connectionTimeout,
            securityContext: securityContext,
          );
        }
        return Socket.startConnect(proxyHost ?? bareHost, proxyPort ?? port);
      };
      return client;
    case ProxyMode.socks5:
      if (!proxy.isCustomProxy) return client;
      // 固定为 DIRECT 避免系统 HTTP 代理改写目标地址，所有连接走 SOCKS5 connectionFactory。
      client.findProxy = (_) => 'DIRECT';
      client.connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) {
        return connectViaSocks5(
          uri,
          proxy,
          timeout: connectionTimeout,
          securityContext: securityContext,
        );
      };
      return client;
  }
}
