import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../../core/error/failure.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../tools/tool.dart';
import 'mcp_client.dart';

/// 完整解析后的 SSE 事件帧，包含 `event`、`id`、`data` 与可选 `retryMs`。
final class McpSseEvent {
  const McpSseEvent({
    required this.event,
    required this.data,
    this.id,
    this.retryMs,
  });

  final String event;
  final String data;
  final String? id;
  final int? retryMs;
}

/// 严格按 W3C Server-Sent Events 规范增量解码 SSE 流并施加 8 MiB 边界保护。
Stream<McpSseEvent> parseMcpSseEvents(
  Stream<List<int>> stream, {
  required bool totalBound,
}) async* {
  var eventBytes = 0;
  var totalBytes = 0;
  Stream<List<int>> bounded() async* {
    await for (final chunk in stream) {
      eventBytes += chunk.length;
      totalBytes += chunk.length;
      if (eventBytes > McpLimits.responseBytes ||
          (totalBound && totalBytes > McpLimits.responseBytes)) {
        throw const McpFailure('responseLimit', 'MCP 响应事件超过 8 MiB 上限');
      }
      yield chunk;
    }
  }

  final lines = utf8.decoder.bind(bounded()).transform(const LineSplitter());
  var eventName = 'message';
  String? eventId;
  int? retryMs;
  final data = <String>[];

  await for (final line in lines) {
    if (line.isEmpty) {
      if (data.isNotEmpty) {
        yield McpSseEvent(
          event: eventName,
          data: data.join('\n'),
          id: eventId,
          retryMs: retryMs,
        );
        data.clear();
      }
      eventName = 'message';
      eventId = null;
      retryMs = null;
      eventBytes = 0;
      continue;
    }
    if (line.startsWith(':')) continue;
    final colon = line.indexOf(':');
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    switch (field) {
      case 'event':
        if (value.isNotEmpty) eventName = value;
      case 'data':
        data.add(value);
      case 'id':
        if (!value.contains('\u0000')) eventId = value;
      case 'retry':
        final parsed = int.tryParse(value);
        if (parsed != null && parsed >= 0) retryMs = parsed;
      default:
        break;
    }
  }
  if (data.isNotEmpty) {
    yield McpSseEvent(
      event: eventName,
      data: data.join('\n'),
      id: eventId,
      retryMs: retryMs,
    );
  }
}

/// 旧版 MCP HTTP+SSE（`2024-11-05`）传输客户端。
///
/// 建立持久 `GET` SSE 通道等待 `event: endpoint` 下发 POST 投递地址（强校验同源防 SSRF），
/// 随后通过 `POST` 发送 JSON-RPC 请求并在 SSE 流上按 `id` 关联异步响应帧。
class McpLegacySseClient extends McpClient {
  McpLegacySseClient(
    super.profile, {
    required String? bearer,
    Map<String, String> headers = const {},
    Dio? dio,
  }) : _customHeaders = Map.unmodifiable(headers),
       _authorization = bearer == null || bearer.isEmpty
           ? null
           : 'Bearer $bearer',
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: Duration(seconds: profile.connectTimeoutSeconds),
             ),
           );

  final String? _authorization;
  final Map<String, String> _customHeaders;
  final Dio _dio;

  final Map<int, Completer<Map<String, dynamic>>> _pending = {};
  final Set<CancelToken> _activePosts = {};
  CancelToken? _sseCancelToken;
  Future<void>? _sseLoop;
  Completer<Uri>? _endpointReady;
  Uri? _messageEndpoint;

  Map<String, String> _baseHeaders({required bool jsonPost}) => {
    ..._customHeaders,
    if (jsonPost) ...{
      'Accept': 'application/json, text/event-stream',
      'Content-Type': 'application/json',
    } else
      'Accept': 'text/event-stream',
    if (_authorization != null &&
        (profile.requiresBearer || profile.authMode == McpAuthMode.oauth))
      'Authorization': _authorization,
  };

  @override
  Future<void> verifyCredentials() async {
    if (profile.requiresBearer && _authorization == null) {
      throw const McpFailure('authentication', 'MCP 服务缺少 Bearer 凭据，请编辑服务配置');
    }
    if (profile.authMode == McpAuthMode.oauth && _authorization == null) {
      throw const McpFailure('oauthRequired', 'MCP 服务尚未完成 OAuth 授权');
    }
  }

  /// 校验 `event: endpoint` 下发的 POST 地址与初始 SSE 端点严格同源，防止 SSRF 重定向。
  Uri resolveAndValidateMessageEndpoint(String rawEndpoint) {
    final base = Uri.parse(profile.endpoint);
    final resolved = base.resolve(rawEndpoint.trim());
    final sameScheme = resolved.scheme == base.scheme;
    final sameHost = resolved.host.toLowerCase() == base.host.toLowerCase();
    final samePort = resolved.port == base.port;
    if (!sameScheme || !sameHost || !samePort || resolved.userInfo.isNotEmpty) {
      throw const McpFailure(
        'invalidEndpoint',
        'MCP SSE 服务返回的投递地址与服务主地址不同源，已拒绝连接',
      );
    }
    return resolved;
  }

  Future<Uri> _ensureSseConnected(RunCancellation cancellation) async {
    final ready = _messageEndpoint;
    if (ready != null) return ready;

    if (_endpointReady == null) {
      _endpointReady = Completer<Uri>();
      _sseCancelToken = CancelToken();
      _sseLoop = _runSseLoop(_sseCancelToken!);
    }

    try {
      return await Future.any<Uri>([
        _endpointReady!.future.timeout(
          Duration(seconds: profile.connectTimeoutSeconds),
          onTimeout: () =>
              throw const McpFailure('timeout', '等待 MCP SSE 服务下发 endpoint 超时'),
        ),
        cancellation.whenCancelled.then<Uri>(
          (_) => throw const ToolCancelled(),
        ),
      ]);
    } catch (_) {
      if (_messageEndpoint == null) {
        _sseCancelToken?.cancel('sse_connect_aborted');
        _sseCancelToken = null;
        _endpointReady = null;
        _sseLoop = null;
      }
      rethrow;
    }
  }

  Future<void> _runSseLoop(CancelToken cancelToken) async {
    try {
      final response = await _dio.request<ResponseBody>(
        profile.endpoint,
        cancelToken: cancelToken,
        options: Options(
          method: 'GET',
          headers: _baseHeaders(jsonPost: false),
          responseType: ResponseType.stream,
          followRedirects: false,
          validateStatus: (_) => true,
        ),
      );
      final status = response.statusCode ?? 0;
      if (status == 401 || status == 403) {
        final code = profile.authMode == McpAuthMode.oauth
            ? 'oauthRequired'
            : 'authentication';
        throw McpFailure(
          code,
          profile.authMode == McpAuthMode.oauth
              ? 'MCP OAuth 授权失效或需要重新登录（HTTP $status）'
              : 'MCP 鉴权失败，请检查服务凭据（HTTP $status）',
        );
      }
      if (status < 200 || status >= 300) {
        throw McpFailure('http$status', 'MCP SSE 服务返回 HTTP $status');
      }
      final body = response.data;
      if (body == null) {
        throw const McpFailure('emptyResponse', 'MCP SSE 响应流为空');
      }
      await for (final event in parseMcpSseEvents(
        body.stream,
        totalBound: false,
      )) {
        if (event.event == 'endpoint') {
          final endpoint = resolveAndValidateMessageEndpoint(event.data);
          _messageEndpoint = endpoint;
          if (_endpointReady != null && !_endpointReady!.isCompleted) {
            _endpointReady!.complete(endpoint);
          }
          continue;
        }
        if (event.event == 'message') {
          final frame = parseFrame(event.data);
          await _handleIncomingFrame(frame);
        }
      }
      if (!cancelToken.isCancelled && state != McpConnectionState.closing) {
        _failAllPending(const McpFailure('connectionLost', 'MCP SSE 长连接已提前关闭'));
      }
    } on McpFailure catch (failure) {
      _failAllPending(failure);
    } on DioException catch (error) {
      if (cancelToken.isCancelled || state == McpConnectionState.closing) {
        return;
      }
      final failure =
          error.type == DioExceptionType.connectionTimeout ||
              error.type == DioExceptionType.receiveTimeout
          ? const McpFailure('timeout', 'MCP SSE 连接超时')
          : const McpFailure('connectionLost', 'MCP SSE 连接中断');
      _failAllPending(failure);
    } on Object {
      if (state != McpConnectionState.closing) {
        _failAllPending(const McpFailure('invalidResponse', 'MCP SSE 事件流解析失败'));
      }
    }
  }

  Future<void> _handleIncomingFrame(Map<String, dynamic> frame) async {
    if (frame['method'] case final String method) {
      if (frame.containsKey('id')) {
        await write({
          'jsonrpc': '2.0',
          'id': frame['id'],
          if (method == 'ping')
            'result': <String, dynamic>{}
          else
            'error': {'code': -32601, 'message': 'Method not supported'},
        }, RunCancellation());
      } else if (method == 'notifications/tools/list_changed' ||
          method == 'notifications/resources/list_changed' ||
          method == 'notifications/prompts/list_changed') {
        catalogGeneration++;
      }
      return;
    }
    final id = frame['id'];
    if (id is int) {
      final completer = _pending.remove(id);
      if (completer != null && !completer.isCompleted) {
        completer.complete(frame);
      }
    }
  }

  void _failAllPending(Object error) {
    if (state != McpConnectionState.closing) {
      state = McpConnectionState.failed;
    }
    if (_endpointReady != null && !_endpointReady!.isCompleted) {
      _endpointReady!.completeError(error);
    }
    for (final completer in _pending.values.toList()) {
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
    }
    _pending.clear();
  }

  @override
  Future<void> write(
    Map<String, dynamic> message,
    RunCancellation cancellation,
  ) async {
    final endpoint = await _ensureSseConnected(cancellation);
    await _postMessage(
      endpoint,
      message,
      cancellation,
      timeout: const Duration(seconds: 5),
    );
  }

  @override
  Future<Map<String, dynamic>> exchange(
    int id,
    String method,
    Map<String, dynamic> params,
    RunCancellation cancellation, {
    Duration? timeout,
  }) async {
    final endpoint = await _ensureSseConnected(cancellation);
    final completer = Completer<Map<String, dynamic>>();
    // Prevent unhandled async errors if timeout/cancellation completes the
    // completer while _postMessage is still awaiting or throwing.
    completer.future.ignore();
    _pending[id] = completer;

    final effectiveTimeout =
        timeout ?? Duration(seconds: profile.callTimeoutSeconds);
    final timer = Timer(effectiveTimeout, () {
      if (!completer.isCompleted) {
        if (method != 'initialize') {
          notifyCancelled(id, 'Timeout').ignore();
        }
        completer.completeError(const McpFailure('timeout', 'MCP 请求超时'));
      }
    });
    unawaited(
      cancellation.whenCancelled.then((_) {
        if (!completer.isCompleted) {
          if (method != 'initialize') {
            notifyCancelled(id, 'Cancelled').ignore();
          }
          completer.completeError(const ToolCancelled());
        }
      }),
    );

    try {
      final inlineResponse = await _postMessage(
        endpoint,
        {'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params},
        cancellation,
        timeout: effectiveTimeout,
      );
      if (inlineResponse != null && !completer.isCompleted) {
        completer.complete(inlineResponse);
      }
      return await completer.future;
    } finally {
      timer.cancel();
      _pending.remove(id);
    }
  }

  Future<Map<String, dynamic>?> _postMessage(
    Uri endpoint,
    Map<String, dynamic> payload,
    RunCancellation cancellation, {
    required Duration timeout,
  }) async {
    cancellation.throwIfCancelled();
    final token = CancelToken();
    _activePosts.add(token);
    unawaited(cancellation.whenCancelled.then((_) => token.cancel()));
    try {
      final response = await _dio.request<Object?>(
        endpoint.toString(),
        data: jsonEncode(payload),
        cancelToken: token,
        options: Options(
          method: 'POST',
          headers: _baseHeaders(jsonPost: true),
          responseType: ResponseType.plain,
          followRedirects: false,
          validateStatus: (_) => true,
          sendTimeout: timeout,
          receiveTimeout: timeout,
        ),
      );
      final status = response.statusCode ?? 0;
      if (status == 401 || status == 403) {
        throw const McpFailure('authentication', 'MCP 鉴权失败，请检查服务凭据');
      }
      if (status < 200 || status >= 300) {
        throw McpFailure('http$status', 'MCP POST 投递返回 HTTP $status');
      }
      if (status == 202 || status == 204) return null;
      final text = response.data is String
          ? (response.data as String).trim()
          : '';
      if (text.isEmpty) return null;
      final contentType = response.headers
          .value('content-type')
          ?.split(';')
          .first
          .trim();
      if (contentType == 'application/json') {
        return parseFrame(text);
      }
      return null;
    } on McpFailure {
      rethrow;
    } on DioException catch (error) {
      if (cancellation.isCancelled) throw const ToolCancelled();
      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.sendTimeout ||
          error.type == DioExceptionType.receiveTimeout) {
        throw const McpFailure('timeout', 'MCP 请求超时');
      }
      throw const McpFailure('connectionLost', 'MCP 请求连接中断');
    } finally {
      _activePosts.remove(token);
    }
  }

  @override
  Future<void> cancelActiveRequests() async {
    for (final token in _activePosts.toList()) {
      token.cancel();
    }
    _sseCancelToken?.cancel();
    _failAllPending(const McpFailure('disconnected', 'MCP SSE 连接已关闭'));
  }

  @override
  Future<void> shutdown() async {
    _sseCancelToken?.cancel();
    _dio.close(force: true);
    try {
      await _sseLoop?.timeout(const Duration(seconds: 2));
    } on Object {
      // 关闭期间 SSE 监听循环可能以取消或超时异常收尾，此处按预期忽略。
    }
    _messageEndpoint = null;
    _endpointReady = null;
  }
}
