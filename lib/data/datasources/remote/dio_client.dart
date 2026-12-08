import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import '../../../core/utils/logger.dart';
import '../../models/provider_gateway.dart';
import 'proxy_http_adapter.dart';

/// 创建统一配置的 dio 实例：代理支持 + 面向前后台切换的连接池自愈 + 超时 + 脱敏日志。
Dio createAppDio({
  String? baseUrl,
  ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
}) {
  final dio = Dio(
    BaseOptions(
      baseUrl: baseUrl ?? '',
      connectTimeout: const Duration(seconds: 30),
      sendTimeout: const Duration(seconds: 60),
      receiveTimeout: const Duration(seconds: 180),
    ),
  );
  dio.httpClientAdapter = createProxyHttpAdapter(proxy: proxy);
  final proxyCreds = proxy.credentials;
  if (proxy.mode == ProxyMode.http &&
      proxy.isCustomProxy &&
      proxyCreds != null &&
      !proxyCreds.isEmpty &&
      !canEmbedHttpProxyCredentials(proxyCreds)) {
    final token = base64Encode(
      utf8.encode('${proxyCreds.username}:${proxyCreds.password}'),
    );
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.uri.scheme.toLowerCase() == 'http') {
            options.headers[HttpHeaders.proxyAuthorizationHeader] =
                'Basic $token';
          }
          handler.next(options);
        },
      ),
    );
  }
  dio.interceptors.add(_SocketRecoveryInterceptor(dio, proxy));
  dio.interceptors.add(AppLogInterceptor());
  return dio;
}

/// 传输层超时或断连后强制重建底层 HttpClient 连接池，避免后续重试继续命中已失效的
/// keep-alive 套接字；重置时保留同一代理配置，若调用方注入了自定义适配器则保持不动。
class _SocketRecoveryInterceptor extends Interceptor {
  _SocketRecoveryInterceptor(this._dio, this._proxy);

  final Dio _dio;
  final ResolvedProxyConfig _proxy;

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    if (_shouldResetPool(err.type)) {
      final current = _dio.httpClientAdapter;
      if (current is IOHttpClientAdapter) {
        current.close(force: true);
        _dio.httpClientAdapter = createProxyHttpAdapter(proxy: _proxy);
        AppLogger.warning('传输异常（${err.type.name}），已重置 HTTP 连接池');
      }
    }
    handler.next(err);
  }

  bool _shouldResetPool(DioExceptionType type) => switch (type) {
    DioExceptionType.connectionTimeout ||
    DioExceptionType.sendTimeout ||
    DioExceptionType.receiveTimeout ||
    DioExceptionType.connectionError ||
    DioExceptionType.unknown => true,
    _ => false,
  };
}

/// 请求日志拦截器。
///
/// 脱敏纪律：只记录方法与不含鉴权信息的 URL（剥离 userInfo、query 与 fragment），
/// 绝不打印 header（含 Authorization / 自定义加密头）与 body。
class AppLogInterceptor extends Interceptor {
  String _safeUri(Uri uri) => Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path,
  ).toString();

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    AppLogger.debug('--> ${options.method} ${_safeUri(options.uri)}');
    handler.next(options);
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    AppLogger.debug(
      '<-- ${response.statusCode} ${_safeUri(response.requestOptions.uri)}',
    );
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    AppLogger.warning(
      'xxx ${err.requestOptions.method} ${_safeUri(err.requestOptions.uri)}: ${err.type}',
    );
    handler.next(err);
  }
}
