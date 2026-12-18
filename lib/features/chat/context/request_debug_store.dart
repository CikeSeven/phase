import 'dart:collection';
import 'dart:convert';
import 'dart:ui' show AppLifecycleState;

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../data/models/token_usage.dart';
import '../../../providers/request_dispatch_observer.dart';
import '../../../providers/request_plan.dart';
import '../active_conversation.dart';
import 'context_budget_governance.dart';
import 'request_debug_snapshot.dart';

part 'request_debug_store.g.dart';

/// 请求调试存储状态（严格分离默认元数据与显式开启的内存正文调试）。
class RequestDebugStoreState {
  const RequestDebugStoreState({
    this.bodyCaptureEnabled = false,
    this.metadataByConversation = const {},
    this.payloadsByConversation = const {},
    this.globalPayloadBytes = 0,
  });

  /// 默认关闭：绝不在内存保存请求正文；仅开启后的新请求才按上限缓存脱敏正文。
  final bool bodyCaptureEnabled;
  final Map<String, List<DispatchedRequestMetadataView>> metadataByConversation;
  final Map<String, List<RedactedRequestPayloadRecord>> payloadsByConversation;
  final int globalPayloadBytes;

  List<DispatchedRequestMetadataView> metadataFor(String conversationId) =>
      metadataByConversation[conversationId] ?? const [];

  List<RedactedRequestPayloadRecord> payloadsFor(String conversationId) =>
      payloadsByConversation[conversationId] ?? const [];
}

/// 纯内存请求调试与正文生命周期管理器。
///
/// 硬性不变量：
/// 1. `bodyCaptureEnabled` 默认 `false`，关闭状态下零正文驻内存；
/// 2. 开启后仅对后续发出的请求生效，单会话上限 5 条且全局上限 2 MiB（超限 LRU 淘汰）；
/// 3. 关闭开关、切换会话、删除数据、撤销权限/隐私切换、应用进入后台 5 类事件立即清零正文缓存。
@Riverpod(keepAlive: true)
class RequestDebugStore extends _$RequestDebugStore {
  static const int maxMetadataPerConversation = 20;
  static const int maxPayloadsPerConversation = 5;
  static const int maxGlobalPayloadBytes = 2 * 1024 * 1024;

  /// 全局 LRU 索引：key = `$conversationId::$requestId`，最旧在前、最新在后。
  final LinkedHashMap<String, RedactedRequestPayloadRecord> _payloadLru =
      LinkedHashMap<String, RedactedRequestPayloadRecord>();

  /// 应用退至后台期间暂停写入内存正文缓存，恢复前台后继续按开关采集。
  bool _isAppBackgrounded = false;

  @override
  RequestDebugStoreState build() {
    ref.listen(activeConversationProvider, (prev, next) {
      if (prev?.conversationId != next.conversationId) {
        onConversationSwitched(next.conversationId);
      }
    });
    return const RequestDebugStoreState();
  }

  /// 开启或关闭单次正文调试；关闭时立即清空全部内存正文缓存。
  void setBodyCaptureEnabled(bool enabled) {
    if (!enabled) {
      _payloadLru.clear();
      state = RequestDebugStoreState(
        bodyCaptureEnabled: false,
        metadataByConversation: state.metadataByConversation,
        payloadsByConversation: const {},
        globalPayloadBytes: 0,
      );
      return;
    }
    if (state.bodyCaptureEnabled) return;
    state = RequestDebugStoreState(
      bodyCaptureEnabled: true,
      metadataByConversation: state.metadataByConversation,
      payloadsByConversation: state.payloadsByConversation,
      globalPayloadBytes: state.globalPayloadBytes,
    );
  }

  /// 在四协议发送边界记录发包元数据（及仅在前台开启正文调试时记录脱敏正文）。
  DispatchedRequestMetadataView recordDispatched({
    required String requestId,
    required String conversationId,
    required String modelId,
    required bool isTemporarySession,
    required DispatchedRequestEvent event,
    required ContextTokenBreakdown breakdown,
    Set<String> secretHeaderNames = const {},
    Iterable<String> extraSecrets = const [],
    Map<String, dynamic>? personalization,
    String? snapshotVersion,
    int? attemptNumber,
    bool isSteerRebuilt = false,
  }) {
    final modules = DispatchedRequestMetadataView.extractModuleHashes(
      event.protocol,
      event.payload,
    );
    final rawSha = contextHash(event.payload);
    final existingMeta = state.metadataFor(conversationId);
    final prefixDiff = existingMeta.isEmpty
        ? null
        : DispatchedRequestMetadataView.computePrefixDiff(
            previous: existingMeta.first,
            currentModules: modules,
          );
    final safePersonalization = personalization == null
        ? null
        : Map<String, dynamic>.unmodifiable(personalization);
    final resolvedSnapshotVersion =
        snapshotVersion ?? (safePersonalization?['snapshotVersion'] as String?);
    final meta = DispatchedRequestMetadataView(
      requestId: requestId,
      conversationId: conversationId,
      protocol: event.protocol,
      modelId: modelId,
      dispatchedAt: event.dispatchedAt,
      isTemporarySession: isTemporarySession,
      modules: modules,
      breakdown: breakdown,
      prefixDiff: prefixDiff,
      rawPayloadSha256: rawSha,
      personalization: safePersonalization,
      snapshotVersion: resolvedSnapshotVersion,
      attemptNumber: attemptNumber,
      isSteerRebuilt: isSteerRebuilt,
    );

    final nextMetaList = [meta, ...existingMeta];
    if (nextMetaList.length > maxMetadataPerConversation) {
      nextMetaList.removeRange(maxMetadataPerConversation, nextMetaList.length);
    }
    final nextMetaMap = Map<String, List<DispatchedRequestMetadataView>>.of(
      state.metadataByConversation,
    )..[conversationId] = List.unmodifiable(nextMetaList);

    if (state.bodyCaptureEnabled && !_isAppBackgrounded) {
      _insertRedactedPayload(
        requestId: requestId,
        conversationId: conversationId,
        modelId: modelId,
        event: event,
        rawPayloadSha256: rawSha,
        secretHeaderNames: secretHeaderNames,
        extraSecrets: extraSecrets,
      );
    }

    _publish(nextMetaMap);
    return meta;
  }

  /// 响应完成后回填服务端真实 [TokenUsage]（严格与本地估算分栏展示）。
  void attachServerUsage({
    required String conversationId,
    required String requestId,
    required TokenUsage usage,
  }) {
    final existing = state.metadataByConversation[conversationId];
    if (existing == null || existing.isEmpty) return;
    var found = false;
    final updated = [
      for (final item in existing)
        if (item.requestId == requestId)
          (() {
            found = true;
            return item.copyWith(usage: usage);
          })()
        else
          item,
    ];
    if (!found) return;
    final nextMetaMap = Map<String, List<DispatchedRequestMetadataView>>.of(
      state.metadataByConversation,
    )..[conversationId] = List.unmodifiable(updated);
    _publish(nextMetaMap);
  }

  /// 钩子 2：切换会话立即清除内存正文缓存。
  void onConversationSwitched(String? nextConversationId) {
    if (_payloadLru.isEmpty) return;
    clearAllPayloads();
  }

  /// 钩子 3：删除会话或消息立即清除相关元数据与内存正文。
  void onDataDeleted(String conversationId) {
    _payloadLru.removeWhere((_, rec) => rec.conversationId == conversationId);
    final nextMetaMap = Map<String, List<DispatchedRequestMetadataView>>.of(
      state.metadataByConversation,
    )..remove(conversationId);
    _publish(nextMetaMap);
  }

  /// 钩子 4：撤销记忆 / 跨会话 / MCP / 临时会话权限时立即清除内存正文（及受影响元数据）。
  void onPermissionOrPrivacyRevoked({String? conversationId}) {
    _payloadLru.clear();
    if (conversationId != null) {
      final nextMetaMap = Map<String, List<DispatchedRequestMetadataView>>.of(
        state.metadataByConversation,
      )..remove(conversationId);
      _publish(nextMetaMap);
      return;
    }
    _publish(state.metadataByConversation);
  }

  /// 钩子 5：应用进入后台（`paused` / `hidden` / `detached`）立即清零内存正文缓存并暂停后台采集；
  /// 恢复至前台（`resumed`）后重新允许按当前开关采集。
  void onAppLifecycleChanged(AppLifecycleState lifecycleState) {
    if (lifecycleState == AppLifecycleState.paused ||
        lifecycleState == AppLifecycleState.hidden ||
        lifecycleState == AppLifecycleState.detached) {
      _isAppBackgrounded = true;
      clearAllPayloads();
    } else if (lifecycleState == AppLifecycleState.resumed) {
      _isAppBackgrounded = false;
    }
  }

  /// 立即清空全部内存脱敏正文缓存（保留元数据）。
  void clearAllPayloads() {
    if (_payloadLru.isEmpty && state.globalPayloadBytes == 0) return;
    _payloadLru.clear();
    _publish(state.metadataByConversation);
  }

  /// 清空全部内存元数据与正文。
  void clearAll() {
    _payloadLru.clear();
    state = RequestDebugStoreState(
      bodyCaptureEnabled: state.bodyCaptureEnabled,
    );
  }

  void _insertRedactedPayload({
    required String requestId,
    required String conversationId,
    required String modelId,
    required DispatchedRequestEvent event,
    required String rawPayloadSha256,
    Set<String> secretHeaderNames = const {},
    Iterable<String> extraSecrets = const [],
  }) {
    final redactedHeaders = RequestRedactor.redactHeaders(
      event.headers,
      secretHeaderNames: secretHeaderNames,
      extraSecrets: extraSecrets,
    );
    final redactedUri = RequestRedactor.redactUri(
      event.uri,
      extraSecrets: extraSecrets,
    ).toString();
    var redactedPayload = RequestRedactor.redactPayload(
      event.payload,
      extraSecrets: extraSecrets,
    );
    var estimatedBytes = _estimateRecordBytes(
      redactedUri,
      redactedHeaders,
      redactedPayload,
    );

    // 单条即超 2 MiB 时做受控裁剪，保证永不突破全局 2 MiB 硬上限
    if (estimatedBytes > maxGlobalPayloadBytes) {
      redactedPayload = {
        '_truncated': true,
        '_reason': '单条请求脱敏正文超过 2 MiB 上限，已截断仅保留顶层键摘要',
        '_keys': redactedPayload.keys.toList(),
      };
      estimatedBytes = _estimateRecordBytes(
        redactedUri,
        redactedHeaders,
        redactedPayload,
      );
    }

    final key = '$conversationId::$requestId';
    _payloadLru.remove(key);
    _payloadLru[key] = RedactedRequestPayloadRecord(
      requestId: requestId,
      conversationId: conversationId,
      protocol: event.protocol,
      modelId: modelId,
      uri: redactedUri,
      dispatchedAt: event.dispatchedAt,
      redactedHeaders: redactedHeaders,
      redactedPayload: redactedPayload,
      estimatedBytes: estimatedBytes,
      rawPayloadSha256: rawPayloadSha256,
    );

    // 1. 强制单会话最多 5 条
    final convKeys = [
      for (final entry in _payloadLru.entries)
        if (entry.value.conversationId == conversationId) entry.key,
    ];
    while (convKeys.length > maxPayloadsPerConversation) {
      final oldestKey = convKeys.removeAt(0);
      _payloadLru.remove(oldestKey);
    }

    // 2. 强制全局总字节 ≤ 2 MiB（LRU 淘汰最旧条目）
    var totalBytes = _computeGlobalBytes();
    while (totalBytes > maxGlobalPayloadBytes && _payloadLru.isNotEmpty) {
      final oldestKey = _payloadLru.keys.first;
      final removed = _payloadLru.remove(oldestKey);
      if (removed != null) totalBytes -= removed.estimatedBytes;
    }
  }

  int _computeGlobalBytes() {
    var sum = 0;
    for (final rec in _payloadLru.values) {
      sum += rec.estimatedBytes;
    }
    return sum;
  }

  static int _estimateRecordBytes(
    String uri,
    Map<String, String> headers,
    Map<String, dynamic> payload,
  ) {
    return utf8.encode(uri).length +
        jsonUtf8ByteLength(headers) +
        jsonUtf8ByteLength(payload);
  }

  void _publish(
    Map<String, List<DispatchedRequestMetadataView>> metadataByConversation,
  ) {
    final grouped = <String, List<RedactedRequestPayloadRecord>>{};
    for (final rec in _payloadLru.values) {
      grouped.putIfAbsent(rec.conversationId, () => []).insert(0, rec);
    }
    state = RequestDebugStoreState(
      bodyCaptureEnabled: state.bodyCaptureEnabled,
      metadataByConversation: Map.unmodifiable(metadataByConversation),
      payloadsByConversation: {
        for (final entry in grouped.entries)
          entry.key: List.unmodifiable(entry.value),
      },
      globalPayloadBytes: _computeGlobalBytes(),
    );
  }
}
