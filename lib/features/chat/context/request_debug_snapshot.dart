import 'dart:convert';

import '../../../data/models/api_protocol.dart';
import '../../../data/models/chat_request.dart';
import '../../../data/models/token_usage.dart';
import '../../../providers/request_plan.dart';
import 'context_budget_governance.dart';

/// 请求载荷脱敏器：仅移除凭据、鉴权头、URL 敏感参数与二进制 base64 正文，严格保留结构键序。
///
/// 按字段用途精确分类：
/// 1. 数值用量/预算统计键（如 `prompt_tokens` / `max_output_tokens` / `token_count`）在值为数值时保留原值；
/// 2. 不透明游标令牌键（如 `next_page_token` / `continuation_token`）不泄露原文，仅报告是否存在（`[PRESENT]` / `''`）；
/// 3. 真实凭据/鉴权键（`authorization` / `api_key` / `access_token` / `session_token` / `secret` 等）严格脱敏为 `[REDACTED]`。
abstract final class RequestRedactor {
  static final _camelBoundary = RegExp(r'([a-z0-9])([A-Z])');

  /// 纯数值用量与预算统计键（规范化为 snake_case 后匹配）。
  static const _usageTokenMetricKeys = {
    'prompt_tokens',
    'completion_tokens',
    'total_tokens',
    'input_tokens',
    'output_tokens',
    'max_tokens',
    'max_completion_tokens',
    'max_output_tokens',
    'cached_tokens',
    'cache_read_input_tokens',
    'cache_creation_input_tokens',
    'reasoning_tokens',
    'thoughts_token_count',
    'candidates_token_count',
    'prompt_token_count',
    'total_token_count',
    'cached_content_token_count',
    'token_count',
    'budget_tokens',
    'estimated_tokens',
    'used_tokens',
    'total_budget_tokens',
    'available_remaining_tokens',
    'borrowed_tokens',
    'output_reserve_tokens',
  };

  /// 禁止归入用量统计的敏感前缀/关键词，防止如 `access_tokens` 被误判为统计量。
  static const _credentialKeyHints = [
    'access',
    'refresh',
    'auth',
    'secret',
    'session',
    'api',
    'bearer',
    'csrf',
    'oauth',
    'private',
    'credential',
    'password',
    'passwd',
    'cookie',
  ];

  /// 不透明分页/续传游标键：不批量解除脱敏，仅反馈非空存在性。
  static const _opaqueCursorTokenKeys = {
    'next_page_token',
    'page_token',
    'prev_page_token',
    'previous_page_token',
    'continuation_token',
    'sync_token',
    'resume_token',
    'cursor_token',
  };

  static const _sensitiveHeaderOrKeyTokens = [
    'authorization',
    'x_api_key',
    'x_goog_api_key',
    'api_key',
    'apikey',
    'access_token',
    'refresh_token',
    'id_token',
    'session_token',
    'bearer_token',
    'csrf_token',
    'auth_token',
    'oauth_token',
    'secret',
    'password',
    'passwd',
    'cookie',
    'set_cookie',
    'private_key',
    'credential',
    'bearer',
    'token',
  ];

  static const _sensitiveQueryParams = {
    'key',
    'api_key',
    'apikey',
    'token',
    'access_token',
    'refresh_token',
    'id_token',
    'session_token',
    'auth',
    'sig',
    'signature',
    'secret',
    'password',
  };

  static final _inlineSecretPattern = RegExp(
    r'(Bearer\s+[A-Za-z0-9._\-+/=]{8,}|sk-[A-Za-z0-9_\-]{12,}|AIza[0-9A-Za-z\-_]{16,}|gh[pousr]_[A-Za-z0-9]{16,}|xox[baprs]-[A-Za-z0-9\-]{10,})',
  );

  static Map<String, String> redactHeaders(
    Map<String, String> headers, {
    Set<String> secretHeaderNames = const {},
    Iterable<String> extraSecrets = const [],
  }) {
    final lowerSecretNames = {
      for (final name in secretHeaderNames) name.trim().toLowerCase(),
    };
    return {
      for (final entry in headers.entries)
        entry.key: _isOpaqueCursorTokenKey(entry.key)
            ? (entry.value.isEmpty ? '' : '[PRESENT]')
            : (_isSensitiveKey(entry.key) ||
                  lowerSecretNames.contains(entry.key.trim().toLowerCase()))
            ? '[REDACTED]'
            : redactString(entry.value, extraSecrets: extraSecrets),
    };
  }

  static Uri redactUri(Uri uri, {Iterable<String> extraSecrets = const []}) {
    final normalizedSecrets = _normalizeSecrets(extraSecrets);
    final hasUserInfo = uri.userInfo.isNotEmpty;
    final hasQuery = uri.queryParameters.isNotEmpty;
    if (!hasUserInfo && !hasQuery) return uri;
    Map<String, dynamic>? nextQuery;
    if (hasQuery) {
      nextQuery = <String, dynamic>{};
      for (final entry in uri.queryParametersAll.entries) {
        if (_isOpaqueCursorTokenKey(entry.key)) {
          nextQuery[entry.key] = [
            for (final v in entry.value) v.isEmpty ? '' : '[PRESENT]',
          ];
        } else if (_sensitiveQueryParams.contains(entry.key.toLowerCase()) ||
            _isSensitiveKey(entry.key)) {
          nextQuery[entry.key] = '[REDACTED]';
        } else {
          nextQuery[entry.key] = entry.value
              .map((v) => _redactStringNormalized(v, normalizedSecrets))
              .toList();
        }
      }
    }
    return uri.replace(
      userInfo: hasUserInfo ? '' : null,
      queryParameters: hasQuery ? nextQuery : null,
    );
  }

  static Map<String, dynamic> redactPayload(
    Map<String, dynamic> payload, {
    Iterable<String> extraSecrets = const [],
  }) {
    final normalizedSecrets = _normalizeSecrets(extraSecrets);
    final result = _redactValue(
      payload,
      parentKey: null,
      normalizedSecrets: normalizedSecrets,
    );
    return result is Map<String, dynamic> ? result : const {};
  }

  static Object? _redactValue(
    Object? value, {
    required String? parentKey,
    required List<String> normalizedSecrets,
  }) {
    if (value == null || value is num || value is bool) return value;
    if (value is String) {
      if (parentKey != null && _isOpaqueCursorTokenKey(parentKey)) {
        return value.isEmpty ? '' : '[PRESENT]';
      }
      if (parentKey != null && _isSensitiveKey(parentKey)) {
        return '[REDACTED]';
      }
      if (_looksLikeLargeBase64(value)) {
        return '[REDACTED_BINARY:${value.length}B]';
      }
      return _redactStringNormalized(value, normalizedSecrets);
    }
    if (value is List) {
      return [
        for (final item in value)
          _redactValue(
            item,
            parentKey: parentKey,
            normalizedSecrets: normalizedSecrets,
          ),
      ];
    }
    if (value is Map) {
      final out = <String, dynamic>{};
      for (final entry in value.entries) {
        final key = entry.key.toString();
        final raw = entry.value;
        if (_isOpaqueCursorTokenKey(key)) {
          out[key] = _redactOpaqueCursor(raw);
        } else if (_isUsageTokenMetricKey(key) && (raw is num || raw == null)) {
          out[key] = raw;
        } else if (_isSensitiveKey(key)) {
          out[key] = '[REDACTED]';
        } else if ((key == 'data' || key == 'url') &&
            raw is String &&
            _looksLikeLargeBase64(raw)) {
          out[key] = '[REDACTED_BINARY:${raw.length}B]';
        } else {
          out[key] = _redactValue(
            raw,
            parentKey: key,
            normalizedSecrets: normalizedSecrets,
          );
        }
      }
      return out;
    }
    return _redactStringNormalized(value.toString(), normalizedSecrets);
  }

  static Object? _redactOpaqueCursor(Object? raw) {
    if (raw == null) return null;
    if (raw is String) return raw.isEmpty ? '' : '[PRESENT]';
    return '[PRESENT]';
  }

  static String redactString(
    String input, {
    Iterable<String> extraSecrets = const [],
  }) => _redactStringNormalized(input, _normalizeSecrets(extraSecrets));

  static List<String> _normalizeSecrets(Iterable<String> extraSecrets) {
    final unique = <String>{};
    for (final raw in extraSecrets) {
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty) {
        unique.add(raw);
        if (trimmed != raw) unique.add(trimmed);
      }
    }
    final sorted = unique.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    return sorted;
  }

  static String _redactStringNormalized(
    String input,
    List<String> normalizedSecrets,
  ) {
    var out = input;
    for (final secret in normalizedSecrets) {
      if (out.contains(secret)) {
        out = out.replaceAll(secret, '[REDACTED]');
      }
    }
    out = out.replaceAll(_inlineSecretPattern, '[REDACTED]');
    if (out.contains('http://') || out.contains('https://')) {
      out = out.replaceAllMapped(RegExp(r'https?://[^\s"\x27<>]+'), (m) {
        final raw = m.group(0)!;
        final uri = Uri.tryParse(raw);
        if (uri == null ||
            (uri.userInfo.isEmpty && uri.queryParameters.isEmpty)) {
          return raw;
        }
        return redactUri(uri, extraSecrets: normalizedSecrets).toString();
      });
    }
    return out;
  }

  static String _canonicalKey(String key) => key
      .trim()
      .replaceAllMapped(_camelBoundary, (m) => '${m.group(1)}_${m.group(2)}')
      .toLowerCase()
      .replaceAll('-', '_');

  static bool _isOpaqueCursorTokenKey(String key) =>
      _opaqueCursorTokenKeys.contains(_canonicalKey(key));

  static bool _isUsageTokenMetricKey(String key) {
    final canonical = _canonicalKey(key);
    if (_usageTokenMetricKeys.contains(canonical)) return true;
    if (canonical.endsWith('_tokens') || canonical.endsWith('_token_count')) {
      for (final hint in _credentialKeyHints) {
        if (canonical.contains(hint)) return false;
      }
      return true;
    }
    return false;
  }

  static bool _isSensitiveKey(String key) {
    final canonical = _canonicalKey(key);
    if (_opaqueCursorTokenKeys.contains(canonical)) return false;
    for (final token in _sensitiveHeaderOrKeyTokens) {
      if (canonical == token || canonical.endsWith('_$token')) {
        return true;
      }
    }
    return false;
  }

  static bool _looksLikeLargeBase64(String s) {
    if (s.startsWith('data:image/') && s.contains(';base64,')) return true;
    return s.length > 512 &&
        !s.contains(' ') &&
        !s.contains('\n') &&
        RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(s.substring(0, 128));
  }
}

/// 单个发送模块的顺序与前缀 SHA-256 指纹。
class RequestModuleHash {
  const RequestModuleHash({
    required this.name,
    required this.role,
    required this.sha256,
    required this.estimatedTokens,
  });

  final String name;
  final String role;
  final String sha256;
  final int estimatedTokens;

  Map<String, dynamic> toJson() => {
    'name': name,
    'role': role,
    'sha256': sha256,
    'estimatedTokens': estimatedTokens,
  };

  factory RequestModuleHash.fromJson(Map<String, dynamic> json) =>
      RequestModuleHash(
        name: (json['name'] as String?) ?? '',
        role: (json['role'] as String?) ?? '',
        sha256: (json['sha256'] as String?) ?? '',
        estimatedTokens: (json['estimatedTokens'] as num?)?.toInt() ?? 0,
      );
}

/// 相邻两次请求的前缀变化定位摘要。
class PrefixDiffSummary {
  const PrefixDiffSummary({
    required this.comparedToRequestId,
    required this.unchangedPrefixCount,
    required this.firstChangedIndex,
    this.firstChangedModuleName,
    required this.summary,
  });

  final String comparedToRequestId;
  final int unchangedPrefixCount;

  /// 为 null 表示前序全部模块完全一致（纯尾部新增，命中最佳前缀缓存形态）。
  final int? firstChangedIndex;
  final String? firstChangedModuleName;
  final String summary;

  bool get isPrefixStable => firstChangedIndex == null;

  Map<String, dynamic> toJson() => {
    'comparedToRequestId': comparedToRequestId,
    'unchangedPrefixCount': unchangedPrefixCount,
    if (firstChangedIndex != null) 'firstChangedIndex': firstChangedIndex,
    if (firstChangedModuleName != null)
      'firstChangedModuleName': firstChangedModuleName,
    'summary': summary,
  };

  factory PrefixDiffSummary.fromJson(Map<String, dynamic> json) =>
      PrefixDiffSummary(
        comparedToRequestId: (json['comparedToRequestId'] as String?) ?? '',
        unchangedPrefixCount:
            (json['unchangedPrefixCount'] as num?)?.toInt() ?? 0,
        firstChangedIndex: (json['firstChangedIndex'] as num?)?.toInt(),
        firstChangedModuleName: json['firstChangedModuleName'] as String?,
        summary: (json['summary'] as String?) ?? '',
      );
}

/// 默认开启的纯元数据视图（不含敏感正文，普通会话可落 `model_requests.context_json`，临时会话绝不落盘）。
class DispatchedRequestMetadataView {
  const DispatchedRequestMetadataView({
    required this.requestId,
    required this.conversationId,
    required this.protocol,
    required this.modelId,
    required this.dispatchedAt,
    required this.isTemporarySession,
    required this.modules,
    required this.breakdown,
    this.prefixDiff,
    this.usage,
    this.rawPayloadSha256,
    this.personalization,
    this.snapshotVersion,
    this.attemptNumber,
    this.isSteerRebuilt = false,
  });

  final String requestId;
  final String conversationId;
  final ApiProtocol protocol;
  final String modelId;
  final DateTime dispatchedAt;
  final bool isTemporarySession;
  final List<RequestModuleHash> modules;
  final ContextTokenBreakdown breakdown;
  final PrefixDiffSummary? prefixDiff;

  /// 服务端实际返回的使用量（与本地 [breakdown] 严格分离；缺失一律呈现为「未知」）。
  final TokenUsage? usage;

  /// 原始发包体规范化 SHA-256（仅摘要，不含原文），用于端到端载荷一致性校验。
  final String? rawPayloadSha256;

  /// 本次实际发送对应的脱敏个性化诊断（`ContextAssemblyDiagnostics.toSafeMetadataJson()`）。
  /// 历史请求未记录时为 `null`，UI 明确展示「未记录」。
  final Map<String, dynamic>? personalization;

  /// 本次发包使用的动态上下文快照版本。
  final String? snapshotVersion;

  /// 同一模型轮内的尝试序号（1 = 首次，>= 2 = 重试）。
  final int? attemptNumber;

  /// 是否为 Steer 插话触发话题切换重检后的请求。
  final bool isSteerRebuilt;

  /// 生效的快照版本（优先显式字段，兼容回退到 [personalization] 内的 `snapshotVersion`）。
  String? get effectiveSnapshotVersion =>
      snapshotVersion ?? (personalization?['snapshotVersion'] as String?);

  /// 服务端缓存命中率；未返回缓存或输入 Token 时严格返回 null（UI 展示为「未知」）。
  double? get cacheHitRate => usage?.cacheHitRate;

  DispatchedRequestMetadataView copyWith({
    TokenUsage? usage,
    PrefixDiffSummary? prefixDiff,
    Map<String, dynamic>? personalization,
    String? snapshotVersion,
    int? attemptNumber,
    bool? isSteerRebuilt,
  }) => DispatchedRequestMetadataView(
    requestId: requestId,
    conversationId: conversationId,
    protocol: protocol,
    modelId: modelId,
    dispatchedAt: dispatchedAt,
    isTemporarySession: isTemporarySession,
    modules: modules,
    breakdown: breakdown,
    prefixDiff: prefixDiff ?? this.prefixDiff,
    usage: usage ?? this.usage,
    rawPayloadSha256: rawPayloadSha256,
    personalization: personalization ?? this.personalization,
    snapshotVersion: snapshotVersion ?? this.snapshotVersion,
    attemptNumber: attemptNumber ?? this.attemptNumber,
    isSteerRebuilt: isSteerRebuilt ?? this.isSteerRebuilt,
  );

  Map<String, dynamic> toPersistedJson() => {
    'requestId': requestId,
    'protocol': protocol.name,
    'modelId': modelId,
    'dispatchedAt': dispatchedAt.toIso8601String(),
    'modules': [for (final m in modules) m.toJson()],
    'breakdown': breakdown.toJson(),
    if (prefixDiff != null) 'prefixDiff': prefixDiff!.toJson(),
    if (rawPayloadSha256 != null) 'rawPayloadSha256': rawPayloadSha256,
    if (effectiveSnapshotVersion != null)
      'snapshotVersion': effectiveSnapshotVersion,
    if (attemptNumber != null) 'attemptNumber': attemptNumber,
    if (isSteerRebuilt) 'isSteerRebuilt': true,
    if (personalization != null) 'personalization': personalization,
  };

  static DispatchedRequestMetadataView? fromPersistedJson(
    Map<String, dynamic> json, {
    required String conversationId,
    TokenUsage? usage,
    Map<String, dynamic>? personalizationFallback,
    int? attemptNumberFallback,
  }) {
    final rawModules = json['modules'];
    final rawBreakdown = json['breakdown'];
    if (rawModules is! List || rawBreakdown is! Map) return null;
    final protoName = json['protocol'] as String? ?? '';
    final protocol = ApiProtocol.values.firstWhere(
      (p) => p.name == protoName,
      orElse: () => ApiProtocol.openaiCompletions,
    );
    final rawPersonalization = json['personalization'];
    final resolvedPersonalization = rawPersonalization is Map
        ? Map<String, dynamic>.from(rawPersonalization)
        : (personalizationFallback == null
              ? null
              : Map<String, dynamic>.from(personalizationFallback));
    final resolvedSnapshotVersion =
        (json['snapshotVersion'] as String?) ??
        (resolvedPersonalization?['snapshotVersion'] as String?);
    final resolvedAttempt =
        (json['attemptNumber'] as num?)?.toInt() ?? attemptNumberFallback;
    return DispatchedRequestMetadataView(
      requestId: (json['requestId'] as String?) ?? '',
      conversationId: conversationId,
      protocol: protocol,
      modelId: (json['modelId'] as String?) ?? '',
      dispatchedAt:
          DateTime.tryParse((json['dispatchedAt'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      isTemporarySession: false,
      modules: [
        for (final item in rawModules)
          if (item is Map)
            RequestModuleHash.fromJson(Map<String, dynamic>.from(item)),
      ],
      breakdown: ContextTokenBreakdown.fromJson(
        Map<String, dynamic>.from(rawBreakdown),
      ),
      prefixDiff: json['prefixDiff'] is Map
          ? PrefixDiffSummary.fromJson(
              Map<String, dynamic>.from(json['prefixDiff'] as Map),
            )
          : null,
      usage: usage,
      rawPayloadSha256: json['rawPayloadSha256'] as String?,
      personalization: resolvedPersonalization,
      snapshotVersion: resolvedSnapshotVersion,
      attemptNumber: resolvedAttempt,
      isSteerRebuilt: json['isSteerRebuilt'] == true,
    );
  }

  /// 从最终网络体抽取模块顺序与每段 SHA-256 指纹（跨四协议统一口径）。
  static List<RequestModuleHash> extractModuleHashes(
    ApiProtocol protocol,
    Map<String, dynamic> payload,
  ) {
    final modules = <RequestModuleHash>[];
    if (payload.containsKey('system')) {
      modules.add(
        RequestModuleHash(
          name: 'system',
          role: 'system',
          sha256: contextHash(payload['system']),
          estimatedTokens: ContextBudgetGovernance.estimateJsonTokens(
            payload['system'],
          ),
        ),
      );
    }
    if (payload.containsKey('systemInstruction')) {
      modules.add(
        RequestModuleHash(
          name: 'systemInstruction',
          role: 'system',
          sha256: contextHash(payload['systemInstruction']),
          estimatedTokens: ContextBudgetGovernance.estimateJsonTokens(
            payload['systemInstruction'],
          ),
        ),
      );
    }
    if (payload.containsKey('tools')) {
      final tools = payload['tools'];
      final count = tools is List ? tools.length : 0;
      modules.add(
        RequestModuleHash(
          name: 'tools ($count)',
          role: 'tools',
          sha256: contextHash(tools),
          estimatedTokens: ContextBudgetGovernance.estimateJsonTokens(tools),
        ),
      );
    }
    for (final listKey in const ['messages', 'input', 'contents']) {
      final rawList = payload[listKey];
      if (rawList is! List) continue;
      for (var i = 0; i < rawList.length; i++) {
        final item = rawList[i];
        final role = item is Map
            ? (item['role'] ?? item['type'] ?? 'item').toString()
            : 'item';
        modules.add(
          RequestModuleHash(
            name: '$listKey[$i] ($role)',
            role: role,
            sha256: contextHash(item),
            estimatedTokens: ContextBudgetGovernance.estimateJsonTokens(item),
          ),
        );
      }
    }
    return modules;
  }

  /// 计算当前请求与上一请求的前缀首个变化模块。
  static PrefixDiffSummary computePrefixDiff({
    required DispatchedRequestMetadataView previous,
    required List<RequestModuleHash> currentModules,
  }) {
    final minLen = previous.modules.length < currentModules.length
        ? previous.modules.length
        : currentModules.length;
    for (var i = 0; i < minLen; i++) {
      if (previous.modules[i].sha256 != currentModules[i].sha256) {
        return PrefixDiffSummary(
          comparedToRequestId: previous.requestId,
          unchangedPrefixCount: i,
          firstChangedIndex: i,
          firstChangedModuleName: currentModules[i].name,
          summary: '第 ${i + 1} 段变化（${currentModules[i].name}）',
        );
      }
    }
    return PrefixDiffSummary(
      comparedToRequestId: previous.requestId,
      unchangedPrefixCount: minLen,
      firstChangedIndex: null,
      summary: '前 $minLen 段完全稳定（仅尾部追加）',
    );
  }
}

/// 仅在用户显式开启「单次正文调试」后，纯内存临时缓存的脱敏请求正文。
class RedactedRequestPayloadRecord {
  const RedactedRequestPayloadRecord({
    required this.requestId,
    required this.conversationId,
    required this.protocol,
    required this.modelId,
    required this.uri,
    required this.dispatchedAt,
    required this.redactedHeaders,
    required this.redactedPayload,
    required this.estimatedBytes,
    required this.rawPayloadSha256,
  });

  final String requestId;
  final String conversationId;
  final ApiProtocol protocol;
  final String modelId;
  final String uri;
  final DateTime dispatchedAt;
  final Map<String, String> redactedHeaders;
  final Map<String, dynamic> redactedPayload;
  final int estimatedBytes;
  final String rawPayloadSha256;

  String prettyJson() => const JsonEncoder.withIndent('  ').convert({
    'protocol': protocol.name,
    'uri': uri,
    'headers': redactedHeaders,
    'payload': redactedPayload,
  });

  /// 生成脱敏请求正文的 JSON 导出文件名（`context-<protocol>-<model>-<timestamp>.json`）。
  String exportFileName() {
    final local = dispatchedAt.toLocal();
    final stamp =
        '${local.year}${_twoDigits(local.month)}${_twoDigits(local.day)}-'
        '${_twoDigits(local.hour)}${_twoDigits(local.minute)}${_twoDigits(local.second)}';
    final safeModel = _sanitizeFileSegment(modelId);
    if (safeModel.isEmpty) {
      return 'context-${protocol.name}-$stamp.json';
    }
    return 'context-${protocol.name}-$safeModel-$stamp.json';
  }

  static String _twoDigits(int value) => value.toString().padLeft(2, '0');

  static String _sanitizeFileSegment(String raw) {
    var cleaned = raw
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f\s]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^[._]+|[._]+$'), '');
    final runes = cleaned.runes.toList();
    if (runes.length > 40) {
      cleaned = String.fromCharCodes(runes.take(40))
          .replaceAll(RegExp(r'[._]+$'), '');
    }
    return cleaned;
  }
}

/// 从已解析请求消息中抽取记忆/历史工具回读的脱敏统计（绝不含回执正文、查询词、向量或密钥）。
List<Map<String, dynamic>> extractRecallToolReadbacks(
  List<ResolvedMessage> messages,
) {
  const recallTools = {
    'read_memory',
    'search_history',
    'read_conversation',
    'read_history',
  };
  final callById = <String, ResolvedToolCall>{};
  for (final msg in messages) {
    for (final part in msg.parts) {
      if (part is ResolvedToolCall && recallTools.contains(part.toolName)) {
        callById[part.callId] = part;
      }
    }
  }
  if (callById.isEmpty) return const [];
  final results = <Map<String, dynamic>>[];
  for (final msg in messages) {
    for (final part in msg.parts) {
      if (part is! ResolvedToolResult) continue;
      final call = callById[part.callId];
      if (call == null) continue;
      String? sourceRef;
      if (call.toolName == 'read_conversation') {
        final rawRef = call.arguments['sourceRef'];
        final rawConvId = call.arguments['conversationId'];
        if (rawRef is String && rawRef.trim().isNotEmpty) {
          sourceRef = rawRef.trim();
        } else if (rawConvId is String && rawConvId.trim().isNotEmpty) {
          sourceRef = 'conversation:${rawConvId.trim()}';
        }
      }
      results.add({
        'toolName': call.toolName,
        'estimatedTokens': ContextBudgetGovernance.estimateTextTokens(
          part.content,
        ),
        'isError': part.isError,
        'sourceRef': ?sourceRef,
      });
    }
  }
  return results;
}
