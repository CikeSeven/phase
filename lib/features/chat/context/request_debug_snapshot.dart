import 'dart:convert';

import '../../../data/models/api_protocol.dart';
import '../../../data/models/token_usage.dart';
import '../../../providers/request_plan.dart';
import 'context_budget_governance.dart';

/// 随请求发出的非图片文档附件原文标记（仅用于调试脱敏视图以占位符替换原文）。
class RedactedAttachmentText {
  const RedactedAttachmentText({required this.name, required this.content});

  final String name;
  final String content;
}

/// 请求载荷脱敏器：仅移除凭据、鉴权头、URL 敏感参数、文档附件原文与二进制 base64 正文，严格保留结构键序。
abstract final class RequestRedactor {
  static const _sensitiveHeaderOrKeyTokens = [
    'authorization',
    'x-api-key',
    'x-goog-api-key',
    'api-key',
    'api_key',
    'apikey',
    'access_token',
    'refresh_token',
    'id_token',
    'secret',
    'password',
    'passwd',
    'cookie',
    'set-cookie',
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
    'auth',
    'sig',
    'signature',
    'secret',
    'password',
  };

  static final _inlineSecretPattern = RegExp(
    r'(Bearer\s+[A-Za-z0-9._\-+/=]{8,}|sk-[A-Za-z0-9_\-]{12,}|AIza[0-9A-Za-z\-_]{16,}|gh[pousr]_[A-Za-z0-9]{16,}|xox[baprs]-[A-Za-z0-9\-]{10,})',
  );

  static final _inlineSensitivePairPattern = RegExp(
    r'''(["']?[A-Za-z0-9_.\-]*(?:access_token|refresh_token|id_token|api[_-]?key|apikey|private_key|authorization|credential|password|passwd|secret|cookie|bearer|token)["']?\s*[:=]\s*)(?:(?:Bearer|Basic|Token|Digest)\s+)?(?:"[^"\r\n]*"|'[^'\r\n]*'|[^\s,}\]]+)''',
    caseSensitive: false,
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
        entry.key:
            (_isSensitiveKey(entry.key) ||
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
        if (_sensitiveQueryParams.contains(entry.key.toLowerCase())) {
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
    Iterable<RedactedAttachmentText> redactedAttachments = const [],
  }) {
    final normalizedSecrets = _normalizeSecrets(extraSecrets);
    final normalizedAttachments = [
      for (final item in redactedAttachments)
        if (item.content.isNotEmpty) item,
    ]..sort((a, b) => b.content.length.compareTo(a.content.length));
    final result = _redactValue(
      payload,
      parentKey: null,
      normalizedSecrets: normalizedSecrets,
      redactedAttachments: normalizedAttachments,
      inToolResult: false,
    );
    return result is Map<String, dynamic> ? result : const {};
  }

  static Object? _redactValue(
    Object? value, {
    required String? parentKey,
    required List<String> normalizedSecrets,
    required List<RedactedAttachmentText> redactedAttachments,
    required bool inToolResult,
  }) {
    if (value == null || value is num || value is bool) return value;
    if (value is String) {
      if (parentKey != null && _isSensitiveKey(parentKey)) {
        return '[REDACTED]';
      }
      if (parentKey == 'arguments') {
        return _redactJsonArgumentsString(value, normalizedSecrets);
      }
      if (_looksLikeLargeBase64(value)) {
        return '[REDACTED_BINARY:${value.length}B]';
      }
      if (inToolResult &&
          (parentKey == 'content' ||
              parentKey == 'output' ||
              parentKey == 'text' ||
              parentKey == 'result')) {
        return _redactToolResultString(value, normalizedSecrets);
      }
      var text = value;
      if (redactedAttachments.isNotEmpty &&
          (parentKey == 'text' || parentKey == 'content')) {
        text = _redactAttachmentTexts(
          text,
          redactedAttachments,
          normalizedSecrets,
        );
      }
      return _redactStringNormalized(text, normalizedSecrets);
    }
    if (value is List) {
      return [
        for (final item in value)
          _redactValue(
            item,
            parentKey: parentKey,
            normalizedSecrets: normalizedSecrets,
            redactedAttachments: redactedAttachments,
            inToolResult: inToolResult,
          ),
      ];
    }
    if (value is Map) {
      final isToolResultNode =
          inToolResult ||
          parentKey == 'functionResponse' ||
          value['role'] == 'tool' ||
          value['type'] == 'tool_result' ||
          value['type'] == 'function_call_output';
      final out = <String, dynamic>{};
      for (final entry in value.entries) {
        final key = entry.key.toString();
        if (_isSensitiveKey(key)) {
          out[key] = '[REDACTED]';
        } else if ((key == 'data' || key == 'url') &&
            entry.value is String &&
            _looksLikeLargeBase64(entry.value as String)) {
          out[key] = '[REDACTED_BINARY:${(entry.value as String).length}B]';
        } else {
          out[key] = _redactValue(
            entry.value,
            parentKey: key,
            normalizedSecrets: normalizedSecrets,
            redactedAttachments: redactedAttachments,
            inToolResult: isToolResultNode,
          );
        }
      }
      return out;
    }
    return _redactStringNormalized(value.toString(), normalizedSecrets);
  }

  static String _redactAttachmentTexts(
    String input,
    List<RedactedAttachmentText> attachments,
    List<String> normalizedSecrets,
  ) {
    var out = input;
    for (final item in attachments) {
      if (!out.contains(item.content)) continue;
      final safeName = _redactStringNormalized(item.name, normalizedSecrets);
      final bytes = utf8.encode(item.content).length;
      final placeholder = '[REDACTED_ATTACHMENT_TEXT:$safeName:${bytes}B]';
      out = out == item.content
          ? placeholder
          : out.replaceAll(item.content, placeholder);
    }
    return out;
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

  /// OpenAI Completions / Responses 的 `function.arguments` 为 JSON 字符串：
  /// 先递归按敏感键与已知凭据脱敏再重新编码；若为截断/非合法 JSON 且疑似含敏感字段则整体遮蔽。
  static String _redactJsonArgumentsString(
    String raw,
    List<String> normalizedSecrets,
  ) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return raw;
    if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
        (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
      try {
        final decoded = jsonDecode(trimmed);
        final redacted = _redactValue(
          decoded,
          parentKey: null,
          normalizedSecrets: normalizedSecrets,
          redactedAttachments: const [],
          inToolResult: false,
        );
        return jsonEncode(redacted);
      } on FormatException {
        // 无法安全解析 JSON 时，若包含敏感键词或已知凭据则整体遮蔽，避免半截凭据泄漏。
      }
    }
    final lower = trimmed.toLowerCase();
    for (final token in _sensitiveHeaderOrKeyTokens) {
      if (lower.contains(token)) return '[REDACTED_ARGUMENTS]';
    }
    for (final secret in normalizedSecrets) {
      if (trimmed.contains(secret)) return '[REDACTED_ARGUMENTS]';
    }
    return _redactStringNormalized(raw, normalizedSecrets);
  }

  /// 对各协议序列化后的工具回执文本执行结构化脱敏：
  /// 1. 合法 JSON 对象/数组先解析并递归脱敏全部敏感键与嵌套 JSON；
  /// 2. 非法/截断 JSON 若含敏感键则整体遮蔽，普通文本按敏感键值对正则遮蔽。
  static String _redactToolResultString(
    String raw,
    List<String> normalizedSecrets,
  ) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return raw;
    if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
        (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
      try {
        final decoded = jsonDecode(trimmed);
        final redacted = _redactValue(
          decoded,
          parentKey: null,
          normalizedSecrets: normalizedSecrets,
          redactedAttachments: const [],
          inToolResult: true,
        );
        return jsonEncode(redacted);
      } on FormatException {
        // 截断或非法 JSON 回落至下方的安全遮蔽路径。
      }
    }
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      final lower = trimmed.toLowerCase();
      for (final token in _sensitiveHeaderOrKeyTokens) {
        if (lower.contains(token)) return '[REDACTED_TOOL_OUTPUT]';
      }
      for (final secret in normalizedSecrets) {
        if (trimmed.contains(secret)) return '[REDACTED_TOOL_OUTPUT]';
      }
    }
    // 先执行内联凭据（Bearer / sk- / URL / 已知密钥）脱敏，再遮蔽通用敏感键值对，避免先拆碎 Bearer 前缀漏出后续令牌。
    var out = _redactStringNormalized(raw, normalizedSecrets);
    out = out.replaceAllMapped(
      _inlineSensitivePairPattern,
      (m) => '${m.group(1)}"[REDACTED]"',
    );
    return out;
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

  static bool _isSensitiveKey(String key) {
    final lower = key.trim().toLowerCase();
    for (final token in _sensitiveHeaderOrKeyTokens) {
      if (lower == token ||
          lower.endsWith('_$token') ||
          lower.endsWith('-$token')) {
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

  /// 服务端缓存命中率；未返回缓存或输入 Token 时严格返回 null（UI 展示为「未知」）。
  double? get cacheHitRate => usage?.cacheHitRate;

  DispatchedRequestMetadataView copyWith({
    TokenUsage? usage,
    PrefixDiffSummary? prefixDiff,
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
  };

  static DispatchedRequestMetadataView? fromPersistedJson(
    Map<String, dynamic> json, {
    required String conversationId,
    TokenUsage? usage,
  }) {
    final rawModules = json['modules'];
    final rawBreakdown = json['breakdown'];
    if (rawModules is! List || rawBreakdown is! Map) return null;
    final protoName = json['protocol'] as String? ?? '';
    final protocol = ApiProtocol.values.firstWhere(
      (p) => p.name == protoName,
      orElse: () => ApiProtocol.openaiCompletions,
    );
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
}
