/// 聊天内安全凭据输入项的类型。
enum McpSecretFieldKind { bearer, header, env }

/// 单条待用户输入的 MCP 凭据字段描述（不包含任何明文值）。
class McpSecretField {
  const McpSecretField({
    required this.kind,
    required this.key,
    required this.label,
    this.hint,
    this.alreadyConfigured = false,
  });

  final McpSecretFieldKind kind;
  final String key;
  final String label;
  final String? hint;
  final bool alreadyConfigured;
}

/// 挂起当前工具调用并由应用弹出安全凭据输入底板的请求。
class McpSecretInputRequest {
  const McpSecretInputRequest({
    required this.runId,
    required this.toolCallId,
    required this.serverId,
    required this.serverName,
    required this.fields,
    this.prompt,
  });

  final String runId;
  final String toolCallId;
  final String serverId;
  final String serverName;
  final List<McpSecretField> fields;
  final String? prompt;
}

/// 用户在安全凭据底板提交的结果；仅在宿主侧直接落盘安全存储，绝不回传给模型。
class McpSecretInputResult {
  const McpSecretInputResult({
    required this.submitted,
    this.bearer,
    this.headers = const {},
    this.envSecrets = const {},
  });

  const McpSecretInputResult.cancelled()
    : submitted = false,
      bearer = null,
      headers = const {},
      envSecrets = const {};

  final bool submitted;
  final String? bearer;
  final Map<String, String> headers;
  final Map<String, String> envSecrets;
}
