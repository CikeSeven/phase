import 'dart:convert';

/// 保留工具参数原有的 JSON 排版。只有结构符号旁的空白可不同，
/// 字符串、键序、数字表示或重复键有任何差异都回退到实际执行参数。
/// 同一字段用于落库与回放，避免在 providerData 中再存一份文件正文。
String encodeToolArguments(Map<String, dynamic> arguments, String? original) {
  final encoded = jsonEncode(arguments);
  if (original == null ||
      original == encoded ||
      original.length > 65536 ||
      original.length <= encoded.length ||
      utf8.encode(original).length > 65536) {
    return encoded;
  }
  var quoted = false;
  var escaped = false;
  var cursor = 0;
  var afterSeparator = true;
  for (var i = 0; i < encoded.length; i++) {
    final c = encoded[i];
    if (cursor >= original.length) return encoded;
    if (!quoted && (afterSeparator || ',:]}'.contains(c))) {
      while (cursor < original.length && _space(original.codeUnitAt(cursor))) {
        cursor++;
      }
    }
    if (cursor >= original.length || original[cursor++] != c) {
      return encoded;
    }
    if (!escaped && c == '"') quoted = !quoted;
    escaped = quoted && !escaped && c == '\\';
    afterSeparator = !quoted && ',:[{'.contains(c);
  }
  while (cursor < original.length && _space(original.codeUnitAt(cursor))) {
    cursor++;
  }
  return cursor == original.length ? original : encoded;
}

bool _space(int c) => c == 32 || c == 9 || c == 10 || c == 13;
