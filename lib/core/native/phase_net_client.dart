import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../data/models/api_protocol.dart';
import '../../data/models/chat_chunk.dart';
import '../../data/models/message_part.dart';
import '../../data/models/provider_gateway.dart';
import '../../data/models/token_usage.dart';
import '../error/provider_error.dart';
import '../utils/logger.dart';
import 'api/net_api.dart' as frb_net;

/// Marker cause attached to a [ProviderError] when the transport failed before receiving
/// any byte from upstream, allowing [ModelTurnRunner] to execute a single 500ms silent fast-retry.
final class ZeroByteConnectCause {
  const ZeroByteConnectCause(this.detail);
  final String detail;

  @override
  String toString() => 'ZeroByteConnectCause($detail)';
}

/// Buffered HTTP response returned by [PhaseNetClient.sendRequest].
final class PhaseHttpResponse {
  const PhaseHttpResponse({
    required this.statusCode,
    required this.headers,
    required this.body,
  });

  final int statusCode;
  final Map<String, List<String>> headers;
  final Uint8List body;

  String bodyAsUtf8() => utf8.decode(body, allowMalformed: true);
}

/// Unified Dart facade over the Rust `phase-net` engine:
/// - Process-wide HTTP/2 connection pool (LRU 16) with ALPN `h2` + `http/1.1`
/// - Happy Eyeballs + 3-way TCP dial hedging (`T=0 / 1.5s / 3.5s`)
/// - Unified HTTP / HTTPS CONNECT / SOCKS5 proxy + `Zeroizing` credentials
/// - Direct Rust `net -> SSE -> 4-protocol decoder -> 16ms coalesced TurnFrameBatch`
abstract final class PhaseNetClient {
  static int _nextStreamId = 1;

  static int allocateStreamId() => _nextStreamId++;

  static void onNetworkChanged() => frb_net.netOnNetworkChanged();

  static void setSystemProxy({
    String? host,
    int? port,
    List<String> exclusions = const [],
  }) {
    frb_net.netSetSystemProxy(host: host, port: port, exclusions: exclusions);
  }

  static frb_net.FfiPoolStats poolStats() => frb_net.netPoolStats();

  static bool cancelStream(int streamId) =>
      frb_net.netCancelStream(streamId: BigInt.from(streamId));

  /// Streams typed [ChatChunk] events directly from the Rust `phase-net` SSE + protocol pipeline.
  static Stream<ChatChunk> streamChat({
    required ApiProtocol protocol,
    required Uri uri,
    required Map<String, dynamic> payload,
    required Map<String, String> headers,
    ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
    Duration connectTimeout = const Duration(
      seconds: ProviderTimeoutConfig.defaultConnectTimeoutSeconds,
    ),
    Duration firstByteTimeout = const Duration(
      seconds: ProviderTimeoutConfig.defaultFirstByteTimeoutSeconds,
    ),
    Duration chunkIdleTimeout = const Duration(
      seconds: ProviderTimeoutConfig.defaultChunkIdleTimeoutSeconds,
    ),
    Duration coalesceWindow = const Duration(milliseconds: 16),
    Duration? hedge1Delay,
    Duration? hedge2Delay,
  }) {
    final streamId = allocateStreamId();
    final controller = StreamController<ChatChunk>();
    StreamSubscription<frb_net.FfiTurnFrameBatch>? sub;
    var cancelled = false;

    controller.onListen = () {
      if (cancelled) return;
      AppLogger.debug('--> POST ${_safeUri(uri)} [phase-net]');
      final bodyBytes = utf8.encode(jsonEncode(payload));
      final mergedHeaders = <frb_net.FfiHeaderEntry>[
        if (!headers.keys.any((k) => k.toLowerCase() == 'content-type'))
          const frb_net.FfiHeaderEntry(
            name: 'Content-Type',
            value: 'application/json',
          ),
        for (final entry in headers.entries)
          frb_net.FfiHeaderEntry(name: entry.key, value: entry.value),
      ];
      final ffiReq = frb_net.FfiHttpRequest(
        method: 'POST',
        url: uri.toString(),
        headers: mergedHeaders,
        body: Uint8List.fromList(bodyBytes),
        proxy: _toFfiProxy(proxy),
        connectTimeoutMs: BigInt.from(connectTimeout.inMilliseconds),
        firstByteTimeoutMs: BigInt.from(firstByteTimeout.inMilliseconds),
        chunkIdleTimeoutMs: BigInt.from(chunkIdleTimeout.inMilliseconds),
        hedge1Ms: hedge1Delay == null
            ? null
            : BigInt.from(hedge1Delay.inMilliseconds),
        hedge2Ms: hedge2Delay == null
            ? null
            : BigInt.from(hedge2Delay.inMilliseconds),
      );

      sub = frb_net
          .netStreamChat(
            streamId: BigInt.from(streamId),
            protocol: _toFfiProtocol(protocol),
            request: ffiReq,
            coalesceMs: BigInt.from(coalesceWindow.inMilliseconds),
          )
          .listen(
            (batch) {
              if (cancelled || controller.isClosed) return;
              for (final ev in batch.events) {
                final chunk = _toChatChunk(ev);
                if (chunk != null && !controller.isClosed) {
                  controller.add(chunk);
                }
              }
              if (batch.transportError case final err?) {
                if (!controller.isClosed) {
                  AppLogger.warning(
                    'xxx POST ${_safeUri(uri)}: ${formatErrorLogSummary(err)}',
                  );
                  controller.addError(_toProviderError(err));
                  unawaited(controller.close());
                }
              } else if (batch.isTerminal && !controller.isClosed) {
                unawaited(controller.close());
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              if (cancelled || controller.isClosed) return;
              controller.addError(
                ProviderError(
                  ProviderErrorCategory.network,
                  '流式传输异常',
                  cause: error,
                ),
                stackTrace,
              );
              unawaited(controller.close());
            },
            onDone: () {
              if (!controller.isClosed) unawaited(controller.close());
            },
            cancelOnError: true,
          );
    };

    controller.onPause = () => sub?.pause();
    controller.onResume = () => sub?.resume();
    controller.onCancel = () async {
      cancelled = true;
      cancelStream(streamId);
      await sub?.cancel();
    };

    return controller.stream;
  }

  /// Performs a buffered HTTP request over the global Rust HTTP/2 hedged connection pool.
  static Future<PhaseHttpResponse> sendRequest({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    Uint8List? body,
    ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
    Duration connectTimeout = const Duration(
      seconds: ProviderTimeoutConfig.defaultConnectTimeoutSeconds,
    ),
    Duration firstByteTimeout = const Duration(
      seconds: ProviderTimeoutConfig.defaultFirstByteTimeoutSeconds,
    ),
    Duration chunkIdleTimeout = const Duration(
      seconds: ProviderTimeoutConfig.defaultChunkIdleTimeoutSeconds,
    ),
    Duration? hedge1Delay,
    Duration? hedge2Delay,
    Future<void>? cancelFuture,
  }) async {
    final streamId = allocateStreamId();
    var completed = false;
    if (cancelFuture != null) {
      unawaited(
        cancelFuture.then((_) {
          if (!completed) cancelStream(streamId);
        }),
      );
    }

    AppLogger.debug('--> $method ${_safeUri(uri)} [phase-net]');
    final ffiReq = frb_net.FfiHttpRequest(
      method: method,
      url: uri.toString(),
      headers: [
        for (final e in headers.entries)
          frb_net.FfiHeaderEntry(name: e.key, value: e.value),
      ],
      body: body ?? Uint8List(0),
      proxy: _toFfiProxy(proxy),
      connectTimeoutMs: BigInt.from(connectTimeout.inMilliseconds),
      firstByteTimeoutMs: BigInt.from(firstByteTimeout.inMilliseconds),
      chunkIdleTimeoutMs: BigInt.from(chunkIdleTimeout.inMilliseconds),
      hedge1Ms: hedge1Delay == null
          ? null
          : BigInt.from(hedge1Delay.inMilliseconds),
      hedge2Ms: hedge2Delay == null
          ? null
          : BigInt.from(hedge2Delay.inMilliseconds),
    );

    try {
      final result = await frb_net.netHttpRequest(
        streamId: BigInt.from(streamId),
        request: ffiReq,
      );
      completed = true;
      if (result.error case final err?) {
        AppLogger.warning(
          'xxx $method ${_safeUri(uri)}: ${formatErrorLogSummary(err)}',
        );
        throw _toProviderError(err);
      }
      final resp = result.response!;
      AppLogger.debug('<-- ${resp.status} ${_safeUri(uri)} [phase-net]');
      final headerMap = <String, List<String>>{};
      for (final h in resp.headers) {
        headerMap.putIfAbsent(h.name.toLowerCase(), () => []).add(h.value);
      }
      return PhaseHttpResponse(
        statusCode: resp.status,
        headers: headerMap,
        body: resp.body,
      );
    } finally {
      completed = true;
    }
  }

  /// Convenience GET JSON call throwing mapped [ProviderError] on non-2xx or invalid JSON.
  static Future<Map<String, dynamic>?> getJson(
    Uri uri, {
    required Map<String, String> headers,
    ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
    Duration connectTimeout = const Duration(
      seconds: ProviderTimeoutConfig.defaultConnectTimeoutSeconds,
    ),
    Duration firstByteTimeout = const Duration(
      seconds: ProviderTimeoutConfig.defaultFirstByteTimeoutSeconds,
    ),
    Duration chunkIdleTimeout = const Duration(
      seconds: ProviderTimeoutConfig.defaultChunkIdleTimeoutSeconds,
    ),
  }) async {
    final resp = await sendRequest(
      method: 'GET',
      uri: uri,
      headers: headers,
      proxy: proxy,
      connectTimeout: connectTimeout,
      firstByteTimeout: firstByteTimeout,
      chunkIdleTimeout: chunkIdleTimeout,
    );
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw _mapStatusError(resp);
    }
    final text = resp.bodyAsUtf8().trim();
    if (text.isEmpty) return null;
    try {
      final decoded = jsonDecode(text);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  /// Offline helper for cross-language Golden Fixture parity verification.
  static List<ChatChunk> decodeSseBytes(ApiProtocol protocol, List<int> bytes) {
    final batch = frb_net.netDecodeSseBytes(
      protocol: _toFfiProtocol(protocol),
      bytes: bytes,
    );
    if (batch.transportError case final err?) {
      throw _toProviderError(err);
    }
    return [for (final ev in batch.events) ?_toChatChunk(ev)];
  }

  static ProviderError _mapStatusError(PhaseHttpResponse resp) {
    final status = resp.statusCode;
    final category = switch (status) {
      401 || 403 => ProviderErrorCategory.auth,
      408 => ProviderErrorCategory.timeout,
      413 => ProviderErrorCategory.contextLimit,
      429 => ProviderErrorCategory.rateLimit,
      >= 400 && < 500 => ProviderErrorCategory.invalidRequest,
      _ => ProviderErrorCategory.providerError,
    };
    final bodyText = resp.bodyAsUtf8().trim();
    String msg = 'HTTP $status';
    if (bodyText.isNotEmpty) {
      try {
        final decoded = jsonDecode(bodyText);
        if (decoded is Map) {
          final err = decoded['error'];
          if (err is Map && err['message'] is String) {
            msg = (err['message'] as String).trim();
          } else if (decoded['message'] is String) {
            msg = (decoded['message'] as String).trim();
          }
        }
      } on FormatException {
        msg = bodyText;
      }
    }
    return ProviderError(
      category,
      msg,
      retryable: category == ProviderErrorCategory.providerError
          ? status >= 500
          : null,
    );
  }

  static String _safeUri(Uri uri) => Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path,
  ).toString();

  /// Emits only non-sensitive local TLS/certificate diagnostics alongside the error category;
  /// upstream response bodies and arbitrary error strings remain excluded from logs.
  static String formatErrorLogSummary(frb_net.FfiNetError err) {
    final msg = err.message;
    if (err.category == frb_net.FfiNetErrorCategory.network &&
        (msg.startsWith('证书验证失败') ||
            msg.startsWith('TLS 握手失败') ||
            msg.startsWith('安全连接在握手阶段中断'))) {
      return '${err.category.name} ($msg)';
    }
    return err.category.name;
  }

  static frb_net.FfiApiProtocol _toFfiProtocol(
    ApiProtocol protocol,
  ) => switch (protocol) {
    ApiProtocol.openaiCompletions => frb_net.FfiApiProtocol.openaiCompletions,
    ApiProtocol.openaiResponses => frb_net.FfiApiProtocol.openaiResponses,
    ApiProtocol.anthropicMessages => frb_net.FfiApiProtocol.anthropicMessages,
    ApiProtocol.googleGenerativeAi => frb_net.FfiApiProtocol.googleGenerativeAi,
  };

  static frb_net.FfiProxyConfig _toFfiProxy(ResolvedProxyConfig proxy) {
    final creds = proxy.credentials;
    return frb_net.FfiProxyConfig(
      mode: switch (proxy.mode) {
        ProxyMode.system => frb_net.FfiProxyMode.system,
        ProxyMode.direct => frb_net.FfiProxyMode.direct,
        ProxyMode.http => frb_net.FfiProxyMode.http,
        ProxyMode.socks5 => frb_net.FfiProxyMode.socks5,
      },
      host: proxy.host,
      port: proxy.port,
      username: creds != null && !creds.isEmpty ? creds.username : null,
      password: creds != null && !creds.isEmpty ? creds.password : null,
    );
  }

  static ProviderError _toProviderError(frb_net.FfiNetError err) {
    final category = switch (err.category) {
      frb_net.FfiNetErrorCategory.network => ProviderErrorCategory.network,
      frb_net.FfiNetErrorCategory.timeout => ProviderErrorCategory.timeout,
      frb_net.FfiNetErrorCategory.auth => ProviderErrorCategory.auth,
      frb_net.FfiNetErrorCategory.rateLimit => ProviderErrorCategory.rateLimit,
      frb_net.FfiNetErrorCategory.quota => ProviderErrorCategory.quota,
      frb_net.FfiNetErrorCategory.invalidRequest =>
        ProviderErrorCategory.invalidRequest,
      frb_net.FfiNetErrorCategory.contextLimit =>
        ProviderErrorCategory.contextLimit,
      frb_net.FfiNetErrorCategory.providerError =>
        ProviderErrorCategory.providerError,
      frb_net.FfiNetErrorCategory.cancelled => ProviderErrorCategory.cancelled,
      frb_net.FfiNetErrorCategory.config => ProviderErrorCategory.config,
      frb_net.FfiNetErrorCategory.incompleteResponse =>
        ProviderErrorCategory.incompleteResponse,
      frb_net.FfiNetErrorCategory.emptyResponse =>
        ProviderErrorCategory.emptyResponse,
    };
    return ProviderError(
      category,
      err.message,
      cause: err.zeroByteConnect ? ZeroByteConnectCause(err.message) : null,
      retryable: err.retryable,
      retryAfter: err.retryAfterMs == null
          ? null
          : Duration(milliseconds: err.retryAfterMs!.toInt()),
    );
  }

  static ChatChunk? _toChatChunk(frb_net.FfiProtoEvent ev) {
    Map<String, dynamic>? decodeProviderData(String? raw) {
      if (raw == null || raw.isEmpty) return null;
      try {
        final decoded = jsonDecode(raw);
        return decoded is Map<String, dynamic> ? decoded : null;
      } on FormatException {
        return null;
      }
    }

    return switch (ev.kind) {
      frb_net.FfiProtoEventKind.partStart => PartStart(
        partId: ev.partId,
        kind: switch (ev.partKind) {
          frb_net.FfiPartKind.text => PartKind.text,
          frb_net.FfiPartKind.reasoning => PartKind.reasoning,
          frb_net.FfiPartKind.toolCall => PartKind.toolCall,
          frb_net.FfiPartKind.provider => PartKind.provider,
        },
      ),
      frb_net.FfiProtoEventKind.textDelta => TextDelta(
        partId: ev.partId,
        text: ev.text,
      ),
      frb_net.FfiProtoEventKind.reasoningDelta => ReasoningDelta(
        partId: ev.partId,
        text: ev.text,
      ),
      frb_net.FfiProtoEventKind.toolCallDelta => ToolCallDelta(
        partId: ev.partId,
        callId: ev.callId,
        toolName: ev.toolName,
        argumentsFragment: ev.argumentsFragment,
        providerData: decodeProviderData(ev.providerDataJson),
      ),
      frb_net.FfiProtoEventKind.providerDelta => ProviderDelta(
        partId: ev.partId,
        protocol: ev.text,
        data: decodeProviderData(ev.providerDataJson) ?? const {},
      ),
      frb_net.FfiProtoEventKind.partEnd => PartEnd(
        partId: ev.partId,
        part: switch (ev.partKind) {
          frb_net.FfiPartKind.text => TextPart(
            partId: ev.partId,
            text: ev.text,
            providerData: decodeProviderData(ev.providerDataJson),
          ),
          frb_net.FfiPartKind.reasoning => ReasoningPart(
            partId: ev.partId,
            publicText: ev.text,
            providerData: decodeProviderData(ev.providerDataJson),
          ),
          frb_net.FfiPartKind.toolCall => ToolCallPart(
            toolCallId: ev.callId ?? ev.partId,
            providerData: decodeProviderData(ev.providerDataJson),
          ),
          frb_net.FfiPartKind.provider => ProviderPart(
            partId: ev.partId,
            protocol: ev.text,
            modelId: '',
            data: decodeProviderData(ev.providerDataJson) ?? const {},
          ),
        },
      ),
      frb_net.FfiProtoEventKind.usage =>
        ev.usage == null ? null : UsageChunk(usage: _toTokenUsage(ev.usage!)),
      frb_net.FfiProtoEventKind.responseEnd => ResponseEnd(
        hasVisibleContent: ev.hasVisibleContent,
        complete: ev.complete,
        truncated: ev.truncated,
        cacheComparison: decodeProviderData(ev.providerDataJson),
      ),
      frb_net.FfiProtoEventKind.responseError =>
        ev.error == null
            ? null
            : ResponseError(error: _toProviderError(ev.error!)),
      frb_net.FfiProtoEventKind.responseModel => ResponseModel(ev.text),
    };
  }

  static TokenUsage _toTokenUsage(frb_net.FfiTokenUsage u) {
    const orderedFields = [
      UsageField.promptTokens,
      UsageField.uncachedInputTokens,
      UsageField.cacheReadTokens,
      UsageField.cacheWriteTokens,
      UsageField.outputTokens,
      UsageField.reasoningTokens,
      UsageField.totalTokens,
    ];
    final sources = <UsageField, UsageSource>{};
    final invalid = <UsageField>{};
    for (var i = 0; i < orderedFields.length; i++) {
      final bit = 1 << i;
      final field = orderedFields[i];
      if ((u.reportedMask & bit) != 0) {
        sources[field] = UsageSource.reported;
      } else if ((u.derivedMask & bit) != 0) {
        sources[field] = UsageSource.derived;
      }
      if ((u.invalidMask & bit) != 0) {
        invalid.add(field);
      }
    }
    return TokenUsage(
      promptTokens: u.promptTokens?.toInt(),
      uncachedInputTokens: u.uncachedInputTokens?.toInt(),
      cacheReadTokens: u.cacheReadTokens?.toInt(),
      cacheWriteTokens: u.cacheWriteTokens?.toInt(),
      cacheWrite1hTokens: u.cacheWrite1HTokens?.toInt(),
      cacheWrite30mTokens: u.cacheWrite30MTokens?.toInt(),
      cacheWrite12hTokens: u.cacheWrite12HTokens?.toInt(),
      outputTokens: u.outputTokens?.toInt(),
      reasoningTokens: u.reasoningTokens?.toInt(),
      totalTokens: u.totalTokens?.toInt(),
      sources: Map.unmodifiable(sources),
      invalidFields: Set.unmodifiable(invalid),
    );
  }
}
