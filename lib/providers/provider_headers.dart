/// 大小写不敏感地合并默认协议头与用户自定义加密请求头（参考 pi `providerHeadersToRecord`）。
///
/// 后者同名头（无论大小写）覆盖前者并移除旧大小写键，避免发出重复的
/// `Authorization`、`x-api-key`、`anthropic-beta` 等请求头。
Map<String, String> mergeProviderHeaders(
  Map<String, String> base, [
  Map<String, String> overrides = const {},
]) {
  if (overrides.isEmpty) return base;
  final merged = <String, MapEntry<String, String>>{};
  for (final source in [base, overrides]) {
    for (final entry in source.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) continue;
      merged[key.toLowerCase()] = MapEntry(key, entry.value);
    }
  }
  return {for (final entry in merged.values) entry.key: entry.value};
}
