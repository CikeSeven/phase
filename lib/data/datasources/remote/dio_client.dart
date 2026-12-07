import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import '../../../core/utils/logger.dart';

/// 创建统一配置的 dio 实例：面向前后台切换的连接池自愈 + 超时 + 脱敏日志。
Dio createAppDio({String? baseUrl}) {
  final dio = Dio(
    BaseOptions(
      baseUrl: baseUrl ?? '',
      connectTimeout: const Duration(seconds: 30),
      sendTimeout: const Duration(seconds: 60),
      receiveTimeout: const Duration(seconds: 180),
    ),
  );
  dio.httpClientAdapter = _createResilientHttpAdapter();
  dio.interceptors.add(_SocketRecoveryInterceptor(dio));
  dio.interceptors.add(AppLogInterceptor());
  return dio;
}

IOHttpClientAdapter _createResilientHttpAdapter() => IOHttpClientAdapter(
  createHttpClient: () => HttpClient()
    ..connectionTimeout = const Duration(seconds: 30)
    // 较短空闲回收，减少切后台或系统短暂断网后复用半开僵尸连接的概率。
    ..idleTimeout = const Duration(seconds: 10),
);

/// 传输层超时或断连后强制重建底层 HttpClient 连接池，避免后续重试继续命中已失效的
/// keep-alive 套接字；若调用方注入了自定义适配器（如单测桩）则保持不动。
class _SocketRecoveryInterceptor extends Interceptor {
  _SocketRecoveryInterceptor(this._dio);

  final Dio _dio;

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    if (_shouldResetPool(err.type)) {
      final current = _dio.httpClientAdapter;
      if (current is IOHttpClientAdapter) {
        current.close(force: true);
        _dio.httpClientAdapter = _createResilientHttpAdapter();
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
/// 脱敏纪律：只记录方法与 URL，绝不打印 header（含 Authorization）与 body，
/// 避免 API Key / 对话内容进日志。
class AppLogInterceptor extends Interceptor {
  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    AppLogger.debug('--> ${options.method} ${options.uri}');
    handler.next(options);
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    AppLogger.debug(
      '<-- ${response.statusCode} ${response.requestOptions.uri}',
    );
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    AppLogger.warning(
      'xxx ${err.requestOptions.method} ${err.requestOptions.uri}: ${err.type}',
    );
    handler.next(err);
  }
}
