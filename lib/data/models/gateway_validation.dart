import 'dart:convert';

import 'provider_gateway.dart';
import 'tool_source.dart';

final _httpTokenPattern = RegExp(r"^[A-Za-z0-9!#$%&'*+\-.^_`|~]+$");

/// 校验 HTTP 请求头名称，防止换行注入与非法字符。
String? validateHeaderName(String raw) {
  final name = raw.trim();
  if (name.isEmpty) return '填写请求头名称';
  if (name.length > 128) return '请求头名称过长';
  if (!_httpTokenPattern.hasMatch(name)) {
    return '请求头名称仅支持 ASCII 字母、数字与常见符号';
  }
  return null;
}

/// 校验 HTTP 请求头值，防止 CRLF 注入。
String? validateHeaderValue(String raw, {bool allowEmpty = false}) {
  if (raw.contains('\r') || raw.contains('\n')) {
    return '请求头内容不能包含换行';
  }
  if (!allowEmpty && raw.trim().isEmpty) {
    return '填写请求头内容';
  }
  return null;
}

/// 校验代理主机与端口。
String? validateProxyEndpoint(ProxyMode mode, String host, String portText) {
  if (mode != ProxyMode.http && mode != ProxyMode.socks5) return null;
  final trimmedHost = host.trim();
  if (trimmedHost.isEmpty) return '填写代理主机地址';
  if (trimmedHost.contains(RegExp(r'\s')) ||
      trimmedHost.contains('/') ||
      trimmedHost.contains('@')) {
    return '代理主机地址格式无效';
  }
  final port = int.tryParse(portText.trim());
  if (port == null || port < 1 || port > 65535) {
    return '代理端口须在 1–65535 之间';
  }
  return null;
}

/// 解析并校验可选的服务商超时秒数；留空返回 null（沿用默认值）。
({int? value, String? error}) parseProviderTimeoutSeconds(
  String raw, {
  required String label,
  required int maxSeconds,
  int minSeconds = ProviderTimeoutConfig.minTimeoutSeconds,
}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return (value: null, error: null);
  final parsed = int.tryParse(trimmed);
  if (parsed == null || parsed < minSeconds || parsed > maxSeconds) {
    return (value: null, error: '$label须在 $minSeconds–$maxSeconds 秒之间');
  }
  return (value: parsed, error: null);
}

/// 不允许 `extra_body` 覆盖的顶层协议核心结构键，防止破坏 SSE 流解析或消息体。
const protectedExtraBodyKeys = <String>{
  'stream',
  'messages',
  'input',
  'contents',
  'tools',
  'system',
  'systemInstruction',
};

/// 解析并校验 `extra_body` JSON 文本；空文本表示未配置。
({Map<String, dynamic>? value, String? error}) parseExtraBodyJson(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return (value: null, error: null);
  final Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } on FormatException {
    return (value: null, error: '扩展参数须为合法 JSON 对象（如 {"seed": 42}）');
  }
  if (decoded is! Map<String, dynamic>) {
    return (value: null, error: '扩展参数顶层须为 JSON 对象 {...}');
  }
  final forbidden = decoded.keys.where(protectedExtraBodyKeys.contains).toList()
    ..sort();
  if (forbidden.isNotEmpty) {
    return (value: null, error: '扩展参数不能覆盖核心协议字段：${forbidden.join('、')}');
  }
  if (decoded.isEmpty) return (value: null, error: null);
  return (value: freezeJson(decoded), error: null);
}

/// 校验并解冻来自持久化的 `extra_body`；非法结构返回 null。
Map<String, dynamic>? sanitizeExtraBody(Object? raw) {
  if (raw is! Map) return null;
  final map = <String, dynamic>{};
  for (final entry in raw.entries) {
    final key = entry.key.toString();
    if (protectedExtraBodyKeys.contains(key)) continue;
    map[key] = entry.value;
  }
  if (map.isEmpty) return null;
  return freezeJson(map);
}

/// 将 [extraBody] 递归合并到协议请求体中，并跳过顶层受保护字段。
Map<String, dynamic> mergeExtraBody(
  Map<String, dynamic> payload,
  Map<String, dynamic>? extraBody,
) {
  if (extraBody == null || extraBody.isEmpty) return payload;
  final merged = _deepCloneMap(payload);
  for (final entry in extraBody.entries) {
    if (protectedExtraBodyKeys.contains(entry.key)) continue;
    final current = merged[entry.key];
    final patch = entry.value;
    if (current is Map<String, dynamic> && patch is Map) {
      merged[entry.key] = _deepMergeMap(current, patch);
    } else {
      merged[entry.key] = _deepCloneValue(patch);
    }
  }
  return merged;
}

Map<String, dynamic> _deepMergeMap(
  Map<String, dynamic> base,
  Map<dynamic, dynamic> patch,
) {
  final result = _deepCloneMap(base);
  for (final entry in patch.entries) {
    final key = entry.key.toString();
    final current = result[key];
    final next = entry.value;
    if (current is Map<String, dynamic> && next is Map) {
      result[key] = _deepMergeMap(current, next);
    } else {
      result[key] = _deepCloneValue(next);
    }
  }
  return result;
}

Map<String, dynamic> _deepCloneMap(Map<dynamic, dynamic> source) => {
  for (final entry in source.entries)
    entry.key.toString(): _deepCloneValue(entry.value),
};

Object? _deepCloneValue(Object? value) {
  if (value is Map) return _deepCloneMap(value);
  if (value is List) return [for (final item in value) _deepCloneValue(item)];
  return value;
}
