import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../../core/error/provider_error.dart';
import '../../../core/native/phase_net_client.dart';
import '../../models/provider_gateway.dart';

/// Dio [HttpClientAdapter] backed directly by the Rust `phase-net` global HTTP/2 hedged
/// connection pool (supporting system/direct/HTTP/HTTPS CONNECT/SOCKS5 proxies natively).
final class PhaseRustHttpClientAdapter implements HttpClientAdapter {
  PhaseRustHttpClientAdapter({
    this.proxy = const ResolvedProxyConfig.system(),
    this.defaultConnectTimeout = const Duration(
      seconds: ProviderTimeoutConfig.defaultConnectTimeoutSeconds,
    ),
    this.defaultFirstByteTimeout = const Duration(
      seconds: ProviderTimeoutConfig.defaultFirstByteTimeoutSeconds,
    ),
    this.defaultChunkIdleTimeout = const Duration(
      seconds: ProviderTimeoutConfig.defaultChunkIdleTimeoutSeconds,
    ),
  });

  final ResolvedProxyConfig proxy;
  final Duration defaultConnectTimeout;
  final Duration defaultFirstByteTimeout;
  final Duration defaultChunkIdleTimeout;
  bool _closed = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (_closed) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.cancel,
        message: 'HttpClientAdapter is closed',
      );
    }

    final bodyBytes = BytesBuilder(copy: false);
    if (requestStream != null) {
      await for (final chunk in requestStream) {
        bodyBytes.add(chunk);
      }
    }

    final headers = <String, String>{};
    options.headers.forEach((key, value) {
      if (value == null) return;
      if (value is List) {
        if (value.isNotEmpty) headers[key] = value.join(', ');
      } else {
        headers[key] = value.toString();
      }
    });

    final effectiveFirstByte =
        options.receiveTimeout ?? defaultFirstByteTimeout;
    final effectiveChunkIdle =
        options.receiveTimeout != null &&
            options.receiveTimeout != defaultFirstByteTimeout
        ? options.receiveTimeout!
        : defaultChunkIdleTimeout;
    try {
      final resp = await PhaseNetClient.sendRequest(
        method: options.method,
        uri: options.uri,
        headers: headers,
        body: bodyBytes.takeBytes(),
        proxy: proxy,
        connectTimeout: options.connectTimeout ?? defaultConnectTimeout,
        firstByteTimeout: effectiveFirstByte,
        chunkIdleTimeout: effectiveChunkIdle,
        cancelFuture: cancelFuture,
      );
      return ResponseBody.fromBytes(
        resp.body,
        resp.statusCode,
        headers: resp.headers,
      );
    } on ProviderError catch (err) {
      throw _toDioException(options, err);
    }
  }

  DioException _toDioException(RequestOptions options, ProviderError err) {
    final type = switch (err.category) {
      ProviderErrorCategory.cancelled => DioExceptionType.cancel,
      ProviderErrorCategory.timeout => DioExceptionType.connectionTimeout,
      ProviderErrorCategory.network =>
        err.message.contains('证书')
            ? DioExceptionType.badCertificate
            : DioExceptionType.connectionError,
      _ => DioExceptionType.connectionError,
    };
    return DioException(
      requestOptions: options,
      type: type,
      error: err,
      message: err.message,
    );
  }

  @override
  void close({bool force = false}) {
    _closed = true;
  }
}

/// Constructs a Rust-backed [HttpClientAdapter] sharing the process-wide HTTP/2 hedged pool.
HttpClientAdapter createProxyHttpAdapter({
  ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
  Duration connectionTimeout = const Duration(
    seconds: ProviderTimeoutConfig.defaultConnectTimeoutSeconds,
  ),
  Duration firstByteTimeout = const Duration(
    seconds: ProviderTimeoutConfig.defaultFirstByteTimeoutSeconds,
  ),
  Duration chunkIdleTimeout = const Duration(
    seconds: ProviderTimeoutConfig.defaultChunkIdleTimeoutSeconds,
  ),
}) {
  return PhaseRustHttpClientAdapter(
    proxy: proxy,
    defaultConnectTimeout: connectionTimeout,
    defaultFirstByteTimeout: firstByteTimeout,
    defaultChunkIdleTimeout: chunkIdleTimeout,
  );
}
