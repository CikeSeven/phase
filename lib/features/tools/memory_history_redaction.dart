/// 记忆与跨会话历史工具的纯 Dart 文本脱敏与名称归类辅助。
///
/// 职责边界：
/// - 输入：工具标题、副标题、流式预览、确认面板或复制正文中的原始字符串；
/// - 输出：剥离 URL 用户凭据、查询参数与常见令牌/密钥后的脱敏文本；
/// - 副作用：无。
library;

const memoryHistoryToolDisplayNames = {
  'read_memory',
  'write_memory',
  'update_memory',
  'delete_memory',
  'search_history',
  'read_conversation',
};

bool isMemoryHistoryToolName(String toolName) =>
    memoryHistoryToolDisplayNames.contains(toolName);

/// 统一脱敏记忆与跨会话工具的展示和复制正文：剥离 URL 用户凭据、查询参数与常见令牌/密钥。
String redactMemoryHistoryText(String raw) {
  if (raw.isEmpty) return raw;
  var out = raw.replaceAllMapped(_urlWithSecretsPattern, (match) {
    final rawUrl = match.group(0)!;
    final parsed = Uri.tryParse(rawUrl);
    if (parsed != null && parsed.hasScheme && parsed.host.isNotEmpty) {
      final clean = Uri(
        scheme: parsed.scheme,
        host: parsed.host,
        port: parsed.hasPort ? parsed.port : null,
        path: parsed.path,
      ).toString();
      return parsed.hasQuery ? '$clean?…' : clean;
    }
    return rawUrl
        .replaceAll(RegExp(r'://[^/\s@]+@'), '://')
        .replaceAll(RegExp(r'[?#]\S*'), '');
  });
  out = out
      .replaceAll(
        RegExp(
          r'(?:sk-|ghp_|gho_|AIza|xox[baprs]-)[A-Za-z0-9_\-]{10,}',
          caseSensitive: false,
        ),
        '***',
      )
      .replaceAll(
        RegExp(
          r'\b((?:Bearer|Basic)\s+)[A-Za-z0-9._~+/=-]{8,}',
          caseSensitive: false,
        ),
        r'$1***',
      )
      .replaceAll(
        RegExp(
          r'\b((?:api[_-]?key|access[_-]?token|auth[_-]?token|refresh[_-]?token|client[_-]?secret|token|password|passwd|secret)\s*[:=]\s*)[^\s,;，。；]+',
          caseSensitive: false,
        ),
        r'$1***',
      )
      .replaceAll(
        RegExp(
          r'(--(?:api[_-]?key|token|password|secret)\s+)[^\s]+',
          caseSensitive: false,
        ),
        r'$1***',
      );
  return out.trim();
}

/// 检查流式未收口文本是否可能包含尚未接收完整的 URL 或敏感凭据片段。
bool mayContainUnclosedSecret(String raw) {
  if (raw.isEmpty) return false;
  return _unclosedSecretHintPattern.hasMatch(raw);
}

final _urlWithSecretsPattern = RegExp(r'https?://[^\s<>)"\]}，。；：！？、“”‘’（）【】]+');

final _unclosedSecretHintPattern = RegExp(
  r'(?:https?://|://|@|\?|#|Bearer\b|Basic\b|sk-|ghp_|gho_|AIza|xox[baprs]-|(?:api[_-]?key|access[_-]?token|auth[_-]?token|refresh[_-]?token|client[_-]?secret|token|password|passwd|secret)\s*[:=]|--(?:api[_-]?key|token|password|secret)\b)',
  caseSensitive: false,
);
