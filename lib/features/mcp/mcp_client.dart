import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../../core/error/failure.dart';
import '../../../data/models/mcp_capabilities.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/models/tool_source.dart';
import '../tools/tool.dart';
import 'mcp_sse_client.dart';

class McpLimits {
  static const responseBytes = 8 * 1024 * 1024;
  static const previewBytes = 6 * 1024;
  static const catalogTools = 1000;
  static const catalogPages = 100;
}

enum McpConnectionState { disconnected, connecting, ready, failed, closing }

/// 一次 MCP 连接的共享协议语义：握手、分页目录、定义修订与关闭收口。
/// 帧的收发与事件订阅由各传输实现。
abstract class McpClient {
  McpClient(this.profile);
  static const supportedVersions = [
    '2025-11-25',
    '2025-06-18',
    '2025-03-26',
    '2024-11-05',
  ];
  final McpServerProfile profile;
  McpConnectionState state = McpConnectionState.disconnected;
  String? protocolVersion;
  McpServerCapabilities capabilities = const McpServerCapabilities();
  List<McpResource> discoveredResources = const [];
  List<McpResourceTemplate> discoveredResourceTemplates = const [];
  List<McpPrompt> discoveredPrompts = const [];
  int catalogGeneration = 0;
  int _nextId = 0;
  Future<void>? _closing;

  /// 传输层凭据检查；HTTP/SSE 校验 Bearer 或 OAuth 令牌缺失。
  Future<void> verifyCredentials() async {}

  /// 发送一条无需响应的消息（通知或对服务器请求的应答）。
  Future<void> write(
    Map<String, dynamic> message,
    RunCancellation cancellation,
  );

  /// 发起一次请求并返回结果帧；超时与停止的中止语义由传输实现。
  Future<Map<String, dynamic>> exchange(
    int id,
    String method,
    Map<String, dynamic> params,
    RunCancellation cancellation, {
    Duration? timeout,
  });

  /// listChanged 能力开启后订阅事件；stdio 天然经 stdout 收到通知。
  Future<void> startEvents() async {}

  /// 关闭前取消仍在途的请求；随后由 shutdown 收尾传输资源。
  Future<void> cancelActiveRequests() async {}

  /// 传输收尾：HTTP 删除会话并关闭 Dio，stdio 终止进程并回收管道。
  Future<void> shutdown();

  Future<List<ToolSnapshot>> connect(RunCancellation cancellation) async {
    final catalog = await connectCatalog(cancellation);
    return catalog.tools;
  }

  /// 完整握手并按服务端声明的能力拉取 Tools、Resources、Templates 与 Prompts 目录。
  Future<McpCatalogSnapshot> connectCatalog(
    RunCancellation cancellation,
  ) async {
    profile.validate();
    if (state != McpConnectionState.disconnected) {
      throw const McpFailure('connectionState', 'MCP 连接已结束，请重新检查连接');
    }
    await verifyCredentials();
    state = McpConnectionState.connecting;
    try {
      final preferredVersion = profile.transport == McpTransport.sse
          ? '2024-11-05'
          : supportedVersions.first;
      final result = await request(
        'initialize',
        {
          'protocolVersion': preferredVersion,
          'capabilities': <String, dynamic>{},
          'clientInfo': {'name': 'xiangyue', 'version': '1.0.0'},
        },
        cancellation,
        timeout: Duration(seconds: profile.connectTimeoutSeconds),
      );
      final version = result['protocolVersion'];
      if (version is! String || !supportedVersions.contains(version)) {
        throw const McpFailure('protocolVersion', 'MCP 服务选择了当前不支持的协议版本');
      }
      protocolVersion = version;
      final caps = McpServerCapabilities.fromInitializeCapabilities(
        result['capabilities'],
      );
      if (!caps.hasAnyCapability) {
        throw const McpFailure('toolsUnsupported', 'MCP 服务未声明工具、资源或提示词能力');
      }
      capabilities = caps;
      await write({
        'jsonrpc': '2.0',
        'method': 'notifications/initialized',
      }, cancellation);
      state = McpConnectionState.ready;
      final tools = caps.tools
          ? await listTools(cancellation)
          : const <ToolSnapshot>[];
      final resources = caps.resources
          ? await _listResourcesBestEffort(cancellation)
          : const <McpResource>[];
      final templates = caps.resources
          ? await _listResourceTemplatesBestEffort(cancellation)
          : const <McpResourceTemplate>[];
      final prompts = caps.prompts
          ? await _listPromptsBestEffort(cancellation)
          : const <McpPrompt>[];
      discoveredResources = resources;
      discoveredResourceTemplates = templates;
      discoveredPrompts = prompts;
      if (caps.wantsServerEvents) {
        await startEvents();
      }
      return McpCatalogSnapshot(
        protocolVersion: version,
        capabilities: caps,
        tools: tools,
        resources: resources,
        resourceTemplates: templates,
        prompts: prompts,
      );
    } catch (_) {
      if (state != McpConnectionState.closing) {
        state = McpConnectionState.failed;
      }
      rethrow;
    }
  }

  Future<List<McpResource>> _listResourcesBestEffort(
    RunCancellation cancellation,
  ) async {
    try {
      return await listResources(cancellation);
    } on McpFailure catch (failure) {
      if (failure.code == 'rpcError') return const [];
      rethrow;
    }
  }

  Future<List<McpResourceTemplate>> _listResourceTemplatesBestEffort(
    RunCancellation cancellation,
  ) async {
    try {
      return await listResourceTemplates(cancellation);
    } on McpFailure catch (failure) {
      if (failure.code == 'rpcError') return const [];
      rethrow;
    }
  }

  Future<List<McpPrompt>> _listPromptsBestEffort(
    RunCancellation cancellation,
  ) async {
    try {
      return await listPrompts(cancellation);
    } on McpFailure catch (failure) {
      if (failure.code == 'rpcError') return const [];
      rethrow;
    }
  }

  Future<List<McpResource>> listResources(RunCancellation cancellation) async {
    final items = <McpResource>[];
    final cursors = <String>{};
    String? cursor;
    var bytes = 0;
    for (var page = 0; page < McpLimits.catalogPages; page++) {
      final result = await request('resources/list', {
        'cursor': ?cursor,
      }, cancellation);
      bytes += utf8.encode(jsonEncode(result)).length;
      if (bytes > McpLimits.responseBytes || result['resources'] is! List) {
        throw const McpFailure('catalogLimit', 'MCP 资源目录过大或格式无效');
      }
      for (final raw in result['resources'] as List) {
        if (raw is! Map<String, dynamic>) continue;
        final resource = McpResource.fromJson(raw);
        if (resource.uri.isNotEmpty) items.add(resource);
        if (items.length > McpLimits.catalogTools) {
          throw const McpFailure('catalogLimit', 'MCP 资源数量超过上限');
        }
      }
      if (result['nextCursor'] != null && result['nextCursor'] is! String) {
        throw const McpFailure('invalidPagination', 'MCP 资源目录分页游标无效');
      }
      cursor = result['nextCursor'] as String?;
      if (cursor == null) return List.unmodifiable(items);
      if (!cursors.add(cursor)) {
        throw const McpFailure('invalidPagination', 'MCP 资源目录分页游标重复');
      }
    }
    throw const McpFailure('catalogLimit', 'MCP 资源目录分页超过上限');
  }

  Future<List<McpResourceTemplate>> listResourceTemplates(
    RunCancellation cancellation,
  ) async {
    final items = <McpResourceTemplate>[];
    final cursors = <String>{};
    String? cursor;
    var bytes = 0;
    for (var page = 0; page < McpLimits.catalogPages; page++) {
      final result = await request('resources/templates/list', {
        'cursor': ?cursor,
      }, cancellation);
      bytes += utf8.encode(jsonEncode(result)).length;
      if (bytes > McpLimits.responseBytes ||
          result['resourceTemplates'] is! List) {
        throw const McpFailure('catalogLimit', 'MCP 资源模板目录过大或格式无效');
      }
      for (final raw in result['resourceTemplates'] as List) {
        if (raw is! Map<String, dynamic>) continue;
        final template = McpResourceTemplate.fromJson(raw);
        if (template.uriTemplate.isNotEmpty) items.add(template);
        if (items.length > McpLimits.catalogTools) {
          throw const McpFailure('catalogLimit', 'MCP 资源模板数量超过上限');
        }
      }
      if (result['nextCursor'] != null && result['nextCursor'] is! String) {
        throw const McpFailure('invalidPagination', 'MCP 资源模板分页游标无效');
      }
      cursor = result['nextCursor'] as String?;
      if (cursor == null) return List.unmodifiable(items);
      if (!cursors.add(cursor)) {
        throw const McpFailure('invalidPagination', 'MCP 资源模板分页游标重复');
      }
    }
    throw const McpFailure('catalogLimit', 'MCP 资源模板分页超过上限');
  }

  Future<List<McpResourceContent>> readResource(
    String uri,
    RunCancellation cancellation,
  ) async {
    final result = await request('resources/read', {'uri': uri}, cancellation);
    final contents = result['contents'];
    if (contents is! List) {
      throw const McpFailure('invalidResult', 'MCP 返回了无效的资源内容');
    }
    return List.unmodifiable([
      for (final raw in contents)
        if (raw is Map<String, dynamic>) McpResourceContent.fromJson(raw),
    ]);
  }

  Future<List<McpPrompt>> listPrompts(RunCancellation cancellation) async {
    final items = <McpPrompt>[];
    final cursors = <String>{};
    String? cursor;
    var bytes = 0;
    for (var page = 0; page < McpLimits.catalogPages; page++) {
      final result = await request('prompts/list', {
        'cursor': ?cursor,
      }, cancellation);
      bytes += utf8.encode(jsonEncode(result)).length;
      if (bytes > McpLimits.responseBytes || result['prompts'] is! List) {
        throw const McpFailure('catalogLimit', 'MCP 提示词目录过大或格式无效');
      }
      for (final raw in result['prompts'] as List) {
        if (raw is! Map<String, dynamic>) continue;
        final prompt = McpPrompt.fromJson(raw);
        if (prompt.name.isNotEmpty) items.add(prompt);
        if (items.length > McpLimits.catalogTools) {
          throw const McpFailure('catalogLimit', 'MCP 提示词数量超过上限');
        }
      }
      if (result['nextCursor'] != null && result['nextCursor'] is! String) {
        throw const McpFailure('invalidPagination', 'MCP 提示词分页游标无效');
      }
      cursor = result['nextCursor'] as String?;
      if (cursor == null) return List.unmodifiable(items);
      if (!cursors.add(cursor)) {
        throw const McpFailure('invalidPagination', 'MCP 提示词分页游标重复');
      }
    }
    throw const McpFailure('catalogLimit', 'MCP 提示词分页超过上限');
  }

  Future<McpPromptResult> getPrompt(
    String name,
    Map<String, String> arguments,
    RunCancellation cancellation,
  ) async {
    final result = await request('prompts/get', {
      'name': name,
      if (arguments.isNotEmpty) 'arguments': arguments,
    }, cancellation);
    final messagesRaw = result['messages'];
    if (messagesRaw is! List) {
      throw const McpFailure('invalidResult', 'MCP 返回了无效的提示词结果');
    }
    return McpPromptResult(
      description: result['description'] is String
          ? result['description'] as String
          : null,
      messages: List.unmodifiable([
        for (final raw in messagesRaw)
          if (raw is Map<String, dynamic>)
            McpPromptMessage.fromProtocolJson(raw),
      ]),
    );
  }

  Future<List<ToolSnapshot>> listTools(RunCancellation cancellation) async {
    final tools = <ToolSnapshot>[];
    final names = <String>{};
    final cursors = <String>{};
    String? cursor;
    var bytes = 0;
    for (var page = 0; page < McpLimits.catalogPages; page++) {
      final result = await request('tools/list', {
        'cursor': ?cursor,
      }, cancellation);
      bytes += utf8.encode(jsonEncode(result)).length;
      if (bytes > McpLimits.responseBytes || result['tools'] is! List) {
        throw const McpFailure('catalogLimit', 'MCP 工具目录过大或格式无效');
      }
      for (final raw in result['tools'] as List) {
        if (raw is! Map<String, dynamic>) {
          throw const McpFailure('invalidDefinition', 'MCP 返回了无效的工具定义');
        }
        final tool = mcpToolSnapshot(profile, raw);
        if (!names.add(tool.name)) {
          throw const McpFailure('nameCollision', 'MCP 工具名称重复，无法安全注册');
        }
        tools.add(tool);
        if (tools.length > McpLimits.catalogTools) {
          throw const McpFailure('catalogLimit', 'MCP 工具数量超过上限');
        }
      }
      if (result['nextCursor'] != null && result['nextCursor'] is! String) {
        throw const McpFailure('invalidPagination', 'MCP 工具目录的分页游标无效');
      }
      cursor = result['nextCursor'] as String?;
      if (cursor == null) return List.unmodifiable(tools);
      if (!cursors.add(cursor)) {
        throw const McpFailure('invalidPagination', 'MCP 工具目录的分页游标重复');
      }
    }
    throw const McpFailure('catalogLimit', 'MCP 工具目录分页超过上限');
  }

  Future<Map<String, dynamic>> callTool(
    ToolSnapshot snapshot,
    Map<String, dynamic> arguments,
    RunCancellation cancellation, {
    required Future<void> Function() beforeDispatch,
    void Function()? onDispatched,
  }) async {
    await beforeDispatch();
    cancellation.throwIfCancelled();
    onDispatched?.call();
    return request('tools/call', {
      'name': snapshot.source.originalName,
      'arguments': arguments,
    }, cancellation);
  }

  /// 单次请求-响应：分配自增 id 并校验结果帧；传输负责帧的往返。
  Future<Map<String, dynamic>> request(
    String method,
    Map<String, dynamic> params,
    RunCancellation cancellation, {
    Duration? timeout,
  }) async {
    if (state == McpConnectionState.failed ||
        state == McpConnectionState.closing ||
        (state == McpConnectionState.disconnected && method != 'initialize')) {
      throw const McpFailure('disconnected', 'MCP 连接已断开，本次调用没有完整响应');
    }
    final id = ++_nextId;
    final frame = await exchange(
      id,
      method,
      params,
      cancellation,
      timeout: timeout,
    );
    return validateResult(frame, id);
  }

  /// 结果帧只接受与请求匹配的成功响应；保留远端 JSON-RPC 错误码与脱敏说明便于排查。
  Map<String, dynamic> validateResult(Map<String, dynamic> frame, int id) {
    if (frame['id'] != id) {
      throw const McpFailure('responseId', 'MCP 响应标识与请求不一致');
    }
    if (frame.containsKey('error')) {
      final err = frame['error'];
      if (err is Map) {
        final code = err['code'];
        final rawMsg = err['message'];
        final msg = rawMsg is String
            ? rawMsg.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), ' ').trim()
            : '';
        final clipped = msg.length > 240 ? '${msg.substring(0, 240)}…' : msg;
        if (clipped.isNotEmpty) {
          throw McpFailure(
            'rpcError',
            code != null
                ? 'MCP 服务拒绝了本次请求（$code：$clipped）'
                : 'MCP 服务拒绝了本次请求：$clipped',
          );
        }
      }
      throw const McpFailure('rpcError', 'MCP 服务拒绝了本次请求');
    }
    final result = frame['result'];
    if (result is! Map<String, dynamic>) {
      throw const McpFailure('invalidResult', 'MCP 返回了无效的结果');
    }
    return result;
  }

  /// 严格按 jsonrpc 2.0 解码一条消息文本。
  Map<String, dynamic> parseFrame(String data) {
    final value = jsonDecode(data);
    if (value is! Map<String, dynamic> || value['jsonrpc'] != '2.0') {
      throw const McpFailure('invalidResponse', 'MCP 返回了无效的 JSON-RPC 消息');
    }
    return value;
  }

  /// 超时或停止时按协议发送取消通知；失败不改变请求自身的失败语义。
  Future<void> notifyCancelled(int id, String reason) async {
    try {
      await write({
        'jsonrpc': '2.0',
        'method': 'notifications/cancelled',
        'params': {'requestId': id, 'reason': reason},
      }, RunCancellation());
    } on Object {
      /* 通知失败不改变请求自身的失败语义 */
    }
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    state = McpConnectionState.closing;
    await cancelActiveRequests();
    await shutdown();
    state = McpConnectionState.disconnected;
  }
}

/// 远程 Streamable HTTP。每个运行独立持有会话，不重放请求、不跟随重定向。
class McpHttpClient extends McpClient {
  McpHttpClient(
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
  final Set<CancelToken> _requests = {};
  String? _sessionId;
  String? _lastEventId;
  Future<void>? _eventStream;

  Map<String, String> _headersFor({bool includeLastEventId = false}) => {
    ..._customHeaders,
    'Accept': 'application/json, text/event-stream',
    'Content-Type': 'application/json',
    if (profile.requiresBearer || profile.authMode == McpAuthMode.oauth)
      'Authorization': ?_authorization,
    'Mcp-Session-Id': ?_sessionId,
    'MCP-Protocol-Version': ?protocolVersion,
    if (includeLastEventId && _lastEventId != null)
      'Last-Event-ID': _lastEventId!,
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

  @override
  Future<void> write(
    Map<String, dynamic> message,
    RunCancellation cancellation,
  ) => _exchange(
    'POST',
    message,
    cancellation,
    timeout: const Duration(seconds: 2),
  );

  @override
  Future<Map<String, dynamic>> exchange(
    int id,
    String method,
    Map<String, dynamic> params,
    RunCancellation cancellation, {
    Duration? timeout,
  }) async => (await _exchange(
    'POST',
    {'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params},
    cancellation,
    expectedId: id,
    timeout: timeout,
  ))!;

  Future<Map<String, dynamic>?> _exchange(
    String method,
    Map<String, dynamic>? payload,
    RunCancellation cancellation, {
    int? expectedId,
    Duration? timeout,
    bool events = false,
  }) async {
    cancellation.throwIfCancelled();
    final token = CancelToken();
    _requests.add(token);
    final aborted = Completer<Map<String, dynamic>?>();
    var active = true;
    void abort(Object error) {
      if (!active || aborted.isCompleted) return;
      aborted.completeError(error);
      token.cancel();
    }

    cancellation.whenCancelled.then((_) {
      if (!active) return;
      if (expectedId != null && payload?['method'] != 'initialize') {
        notifyCancelled(expectedId, 'Cancelled').ignore();
      }
      abort(const ToolCancelled());
    }).ignore();
    final timer = events
        ? null
        : Timer(timeout ?? Duration(seconds: profile.callTimeoutSeconds), () {
            if (expectedId != null && payload?['method'] != 'initialize') {
              notifyCancelled(expectedId, 'Timeout').ignore();
            }
            abort(const McpFailure('timeout', 'MCP 请求超时'));
          });
    try {
      return await Future.any([
        _readExchange(method, payload, token, expectedId, events),
        aborted.future,
      ]);
    } on ToolCancelled {
      rethrow;
    } on McpFailure {
      rethrow;
    } on DioException catch (error) {
      if (cancellation.isCancelled) throw const ToolCancelled();
      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout) {
        throw const McpFailure('timeout', 'MCP 请求超时');
      }
      throw const McpFailure('connectionLost', 'MCP 连接中断，未收到完整响应');
    } on Object {
      throw const McpFailure('invalidResponse', 'MCP 响应格式无效');
    } finally {
      active = false;
      timer?.cancel();
      token.cancel();
      _requests.remove(token);
    }
  }

  Future<Map<String, dynamic>?> _readExchange(
    String method,
    Map<String, dynamic>? payload,
    CancelToken token,
    int? expectedId,
    bool events,
  ) async {
    final response = await _dio.request<ResponseBody>(
      profile.endpoint,
      data: payload == null ? null : jsonEncode(payload),
      cancelToken: token,
      options: Options(
        method: method,
        headers: _headersFor(includeLastEventId: events),
        responseType: ResponseType.stream,
        followRedirects: false,
        validateStatus: (_) => true,
        sendTimeout: Duration(seconds: profile.connectTimeoutSeconds),
      ),
    );
    final status = response.statusCode ?? 0;
    if (events && status == 405) return null;
    if (method == 'DELETE' && [200, 202, 204, 404, 405].contains(status)) {
      return null;
    }
    if (status == 404 && _sessionId != null) {
      _sessionId = null;
      throw const McpFailure('sessionExpired', 'MCP 会话已过期，请重试');
    }
    if (status == 401 || status == 403) {
      if (profile.authMode == McpAuthMode.oauth) {
        throw const McpFailure('oauthRequired', 'MCP OAuth 授权已失效，请在设置中重新授权');
      }
      throw const McpFailure('authentication', 'MCP 鉴权失败，请检查服务凭据');
    }
    if (status < 200 || status >= 300) {
      throw McpFailure('http$status', 'MCP 服务返回 HTTP $status');
    }
    if (payload?['method'] == 'initialize') {
      final session = response.headers.value('mcp-session-id');
      if (session != null &&
          (session.isEmpty || !RegExp(r'^[\x21-\x7E]+$').hasMatch(session))) {
        throw const McpFailure('invalidSession', 'MCP 返回了无效的会话标识');
      }
      _sessionId = session;
    }
    if (expectedId == null && !events) {
      if (status != 202 && status != 204) {
        throw const McpFailure('invalidAcknowledgement', 'MCP 通知未被正确接受');
      }
      return null;
    }
    final body = response.data;
    if (body == null) throw const McpFailure('emptyResponse', 'MCP 响应为空');
    final contentType = response.headers
        .value('content-type')
        ?.split(';')
        .first
        .trim();
    if (contentType == 'text/event-stream') {
      await for (final event in parseMcpSseEvents(
        body.stream,
        totalBound: !events,
      )) {
        if (event.id != null) _lastEventId = event.id;
        if (event.event != 'message') continue;
        final frame = parseFrame(event.data);
        final result = await _handleFrame(frame, expectedId);
        if (result != null) return result;
      }
    } else if (!events && contentType == 'application/json') {
      final bytes = <int>[];
      await for (final chunk in body.stream) {
        if (bytes.length + chunk.length > McpLimits.responseBytes) {
          throw const McpFailure('responseLimit', 'MCP 响应超过 8 MiB 上限，读取已停止');
        }
        bytes.addAll(chunk);
      }
      final result = await _handleFrame(
        parseFrame(utf8.decode(bytes)),
        expectedId,
      );
      if (result != null) return result;
    } else {
      throw const McpFailure('contentType', 'MCP 返回了不支持的响应类型');
    }
    throw const McpFailure('responseLost', 'MCP 响应流提前结束');
  }

  Future<Map<String, dynamic>?> _handleFrame(
    Map<String, dynamic> frame,
    int? expectedId,
  ) async {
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
      return null;
    }
    // 响应帧原样交给基类校验；传输只负责帧的边界与归属。
    if (expectedId == null || frame['id'] != expectedId) {
      throw const McpFailure('responseId', 'MCP 响应标识与请求不一致');
    }
    return frame;
  }

  @override
  Future<void> startEvents() async {
    _eventStream = _listenEvents();
  }

  Future<void> _listenEvents() async {
    try {
      await _exchange('GET', null, RunCancellation(), events: true);
    } on Object {
      if (state != McpConnectionState.closing) {
        state = McpConnectionState.failed;
        for (final request in _requests.toList()) {
          request.cancel();
        }
      }
    }
  }

  @override
  Future<void> cancelActiveRequests() async {
    for (final request in _requests.toList()) {
      request.cancel();
    }
  }

  @override
  Future<void> shutdown() async {
    if (_sessionId != null) {
      try {
        await _exchange(
          'DELETE',
          null,
          RunCancellation(),
          timeout: const Duration(seconds: 1),
        );
      } on Object {
        /* 关闭失败不改变已经保存的业务结果。 */
      }
    }
    _dio.close(force: true);
    await _eventStream;
    _sessionId = null;
    _lastEventId = null;
  }
}
